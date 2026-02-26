# Translation Feedback — nf-core/raredisease → VSW3

**Workflow:** nf-core/raredisease v2.6.0 (Nextflow) → nf-core Rare Disease (VSW3)
**Date:** 2026-02-22

Lessons learned during implementation and debugging. Each item describes a class of failure
encountered at runtime and the pattern that prevents it.

---

## 1. Container Tool Availability — bgzip, tabix, bcftools

**Problem:** Bioinformatics containers rarely bundle htslib command-line tools (bgzip, tabix,
bcftools). Affected containers in this workflow: `hmtnote`, `genmod`, `manta`, `picard`, and
others. Calling `bgzip`, `tabix`, or `bcftools` in these containers fails with
`command not found` at step exit code 127.

**Pattern:**
- Never assume a bioinformatics container has bgzip, tabix, or bcftools unless it is the
  primary tool of the container OR you have verified via the Bioconda recipe that htslib is
  listed as a runtime dependency.
- Containers that **reliably include htslib tools** (bgzip/tabix): `vcfanno`, `ensembl-vep`,
  `glnexus`, `expansionhunter`, `mulled-v2-e5d375990341c5aef3c9aff74f96f66f65375ef6`
  (bwa-mem2+samtools).
- Containers that **reliably include bcftools**: `glnexus`.
- Pure Python containers (`hmtnote`, `genmod`, `stranger`) do **not** have htslib CLI tools
  even if they depend on `cyvcf2` (which embeds htslib as a C extension but does not install
  the CLI binaries).

**Fix — VCF counting:** Replace `bcftools view -H file.vcf.gz | wc -l` with:
```bash
zcat file.vcf.gz | grep -vc '^#' || true
```

**Fix — decompression:** Replace `bgzip -d file.vcf.gz` with:
```bash
zcat file.vcf.gz > file.vcf
```

**Fix — compression + indexing:** Split into two steps. Run the annotation tool in its
container and save uncompressed output as a temp file. In a second step, use the mulled
container to bgzip + tabix:
```yaml
# Step N: annotation tool saves uncompressed output as temp
cp ./output.vcf "${output_folder}/${sample_name}._tmp_output.vcf"

# Step N+1: mulled container compresses and indexes
- name: compress_output
  docker:
    image: quay.io/biocontainers/mulled-v2-e5d375990341c5aef3c9aff74f96f66f65375ef6:2d15960ccea84e249a150b7f5d4db3a42fc2d6c3-0
  args:
    - |- # shell
      bgzip ./${sample_name}.output.vcf
      tabix -p vcf ./${sample_name}.output.vcf.gz
      cp ... "${output_folder}/..."
      rm -f "${output_folder}/${sample_name}._tmp_output.vcf"
```

**Affected steps fixed:** `hmtnote_annotate`, `genmod_rank`, `genmod_rank_mt`,
`manta_sv_calling` (WES mode target BED), `call_and_postprocess_mt_snvs` (bcftools norm).

---

## 2. GATK/Picard Tools Refuse to Overwrite Existing Output Files

**Problem:** GATK and Picard tools throw a hard exception if the output file already exists:
```
picard.PicardException: file:///w/.../mt.dict already exists
```
Tasks may be retried after partial failure, leaving output files from the previous run.

**Fix:** Add `rm -f` for all expected GATK/Picard outputs at the **start** of any step that
uses these tools (after `mkdir -p`, before running tools):
```bash
rm -f "${output_dir}/output.dict" "${output_dir}/output.fasta"
gatk CreateSequenceDictionary -R input.fasta -O "${output_dir}/output.dict"
```

**Tools requiring this:** `CreateSequenceDictionary`, `ShiftFasta`, `FilterMutectCalls`,
`MarkDuplicates`, `LiftoverVcf`, `MergeVcfs`, and most other Picard tools.

---

## 3. Picard Container — Use `--CREATE_INDEX true`, Not `samtools index`

**Problem:** `quay.io/biocontainers/picard:*` containers do not include samtools. Running
`samtools index` after Picard tools fails with `command not found`.

**Fix:** Pass `--CREATE_INDEX true` to MarkDuplicates (and other Picard tools that support it).
Note: Picard writes the BAM index as `<basename>.bai`, not `.bam.bai`:
```bash
picard MarkDuplicates \
    --INPUT ./input.bam \
    --OUTPUT ./markdup.bam \
    --METRICS_FILE ./metrics.txt \
    --CREATE_INDEX true \
    ...

# Picard writes markdup.bai (not markdup.bam.bai)
cp ./markdup.bai "${output_folder}/${sample_name}_dedup.bam.bai"
```

---

## 4. Docker Registry — Always Use `quay.io/biocontainers/`, Not `docker.io/biocontainers/`

**Problem:** `docker.io/biocontainers/` is an incomplete mirror. Many images are unavailable
or return access denied. This causes container pull failures at task start.

**Rule:** For all Bioconda tools, always use `quay.io/biocontainers/<tool>:<version>--<hash>`.
Pin to exact build tags (no `:latest` for Bioconda).

**Example:**
```
quay.io/biocontainers/picard:3.3.0--hdfd78af_0       # correct
docker.io/biocontainers/picard:3.3.0--hdfd78af_0     # may fail
```

**For non-Bioconda images:** use the project's official registry with a version tag:
```
docker.io/google/deepvariant:1.8.0
docker.io/broadinstitute/gatk:4.6.0.0
```

---

## 5. Bioconda Build Hash Verification

**Problem:** Bioconda build hashes are package-specific and must be exact. Wrong hash causes
`image not known` at pull time. Hashes do not follow a common pattern across packages.

**Example failure:**
```
quay.io/biocontainers/stranger:0.8.1--pyhdfd78af_0   # wrong hash → image not known
quay.io/biocontainers/stranger:0.8.1--pyh5e36f6f_0   # correct
```

**Fix:** Verify the exact tag on `https://quay.io/repository/biocontainers/<tool>?tab=tags`
before using. Do not guess or extrapolate hashes from other packages.

---

## 6. Resource Utilization — Use All Available Cores and Memory

**Problem:** A common mistake is accidentally throttling parallelism, causing bioinformatic
tools that normally run in hours to run for days. In this workflow, DeepVariant was set to
`--num_shards=1` as a workaround for an unrelated error. This limited it to 1 CPU and ~2 GB
RAM on a 16-core / 64 GB machine, causing a >27-hour runtime for a task that should complete
in 2-4 hours.

**Rules:**
- Always pass `$AGENT_CPU_CORES` to tools that support parallelism (DeepVariant `--num_shards`,
  GLnexus `--threads`, VEP `--fork`, Manta `-j`, samtools `-@`, etc.).
- Always pass memory proportional to `$AGENT_MEMORY_GB`, leaving a headroom (e.g.,
  `$(( AGENT_MEMORY_GB - 4 ))`).
- Never use `--num_shards=1`, `--threads=1`, or hard-coded small values unless required by
  the tool's correctness constraints.
- Workarounds for errors should never sacrifice parallelism. Find the root cause instead.

**Specific tools and their parallelism flags:**
| Tool | Flag | Value |
|------|------|-------|
| DeepVariant `run_deepvariant` | `--num_shards` | `$AGENT_CPU_CORES` |
| GLnexus | `--threads` | `$AGENT_CPU_CORES` |
| VEP | `--fork` | `$AGENT_CPU_CORES` |
| Manta | `-j` | `$AGENT_CPU_CORES` |
| samtools sort/view | `-@` | `$AGENT_CPU_CORES` |
| mosdepth | `--threads` | `$AGENT_CPU_CORES` |
| vcfanno | `-p` | `$AGENT_CPU_CORES` |
| GATK | `-Xmx${gatk_mem}M` | `(AGENT_MEMORY_GB - 4) * 1024` |

**Idiomatic memory calculation:**
```bash
gatk_mem="$(( (AGENT_MEMORY_GB - 4) * 1024 ))"   # in MB, 4 GB headroom
glnexus_mem="$((AGENT_MEMORY_GB - 4))"            # in GB, 4 GB headroom
picard_mem="${AGENT_MEMORY_GB}g"                   # full allocation (Picard manages its own)
```

---

## 7. DeepVariant — Use Absolute Paths for `--intermediate_results_dir`

**Problem:** DeepVariant's `run_deepvariant` wrapper spawns three subprocesses (`make_examples`,
`call_variants`, `postprocess_variants`). If `--intermediate_results_dir` is a relative path
(e.g., `./tmp`), the CWD may differ in subprocesses, causing shard files to be written to
unexpected locations and `postprocess_variants` to see inconsistent file patterns, producing:
```
ValueError: Found multiple file patterns in input filename space: ./tmp/call_variants_output.tfrecord.gz
```

**Fix:** Always use the absolute path for `--intermediate_results_dir` and all other file
arguments when running `run_deepvariant`:
```bash
workdir="/scratch/${sample_name}_deepvar_${RANDOM}"
mkdir -p "${workdir}/tmp"

/opt/deepvariant/bin/run_deepvariant \
    --ref="${workdir}/ref.fasta" \
    --reads="${workdir}/input.bam" \
    --output_vcf="${workdir}/${sample_name}.deepvariant.vcf.gz" \
    --output_gvcf="${workdir}/${sample_name}.deepvariant.g.vcf.gz" \
    --intermediate_results_dir="${workdir}/tmp" \
    --num_shards="$AGENT_CPU_CORES" \
    ...
```

---

## 8. MergeBamAlignment Read Group Mismatch

**Problem:** GATK `MergeBamAlignment` can produce reads with no RG tag when the uBAM and
aligned BAM have different read group IDs. FastqToSam defaults to RGID="A" while bwa-mem2
uses the sample name as RGID. MarkDuplicates then fails:
```
NullPointerException: Cannot invoke "getReadGroupId()" because getReadGroup() is null
```

**Fix:** Run `gatk AddOrReplaceReadGroups` with `--VALIDATION_STRINGENCY SILENT` before
MarkDuplicates to normalize all RG tags:
```bash
gatk AddOrReplaceReadGroups \
    -I ./merged.bam \
    -O ./merged_rg.bam \
    --RGID "${sample_name}" \
    --RGLB "${sample_name}" \
    --RGPL ILLUMINA \
    --RGPU "${sample_name}" \
    --RGSM "${sample_name}" \
    --SORT_ORDER coordinate \
    --VALIDATION_STRINGENCY SILENT \   # required: BAM may have inconsistent existing RGs
    --TMP_DIR .
```

---

## 9. mosdepth — Correct Flags and Prefix

**Problem:** `mosdepth` does not support a `--no-abbrev` flag (causes argument parse error).
Using `"${sample_name}.mosdepth"` as prefix causes doubled extensions in output filenames
(e.g., `sample.mosdepth.mosdepth.summary.txt`).

**Fix:**
```bash
mosdepth \
    --threads "$AGENT_CPU_CORES" \
    --quantize 0:1:5:25:50:150:500: \
    "${sample_name}" \          # prefix only — mosdepth adds .mosdepth.* itself
    ./input.bam
```

---

## 10. ExpansionHunter — Bundle the Variant Catalog in the Repository

**Problem:** ExpansionHunter requires a variant catalog JSON. If not provided as a parameter,
the task fails immediately. Users may not know where to obtain one.

**Fix:** Bundle the catalog JSONs in the workflow repository under `.resources/` and
auto-select by assembly using `$TASK_DIR`:
```bash
if [ -z "${variant_catalog:-}" ] || [ ! -f "${variant_catalog:-}" ]; then
    case "${GH_WORKSPACE_ASSEMBLY:-}" in
        GRCh_37*|GRCh37*) assembly_dir="grch37" ;;
        *) assembly_dir="grch38" ;;
    esac
    variant_catalog="${TASK_DIR}/../.resources/eh_variant_catalog_${assembly_dir}.json"
fi
```

---

## 11. GATK Container — bcftools Not Available

**Problem:** `docker.io/broadinstitute/gatk:4.6.0.0` does not include bcftools. Any
`bcftools norm`, `bcftools view`, or `bcftools index` calls in a GATK step will fail.

**Fix:** Split bcftools post-processing into a separate step. Use `type: cmd` with no
`docker: image:` to run in the base agent image, which includes bcftools (see item 14):
```yaml
- name: normalize_vcf
  type: cmd
  # no docker: image: — base agent image has bcftools, bgzip, tabix, samtools
```

---

## 12. Default Assumption: bgzip/tabix Absent in All Pure Annotation Containers

**Problem:** The pattern of `bgzip: command not found` appeared in six separate containers
across this workflow: `hmtnote`, `genmod` (×2), `manta`, `stranger`, and (within the GATK
container) any bcftools call. Each was discovered reactively at runtime.

**Root Cause:** The assumption "this container probably has bgzip" is almost always wrong for
annotation tools. The htslib C library may be present as a compiled dependency of Python
bindings (cyvcf2, pysam), but this does **not** install the `bgzip` and `tabix` executables.

**Refined Rule:**
> Assume bgzip and tabix are **absent** in any container whose primary purpose is annotation,
> scoring, or statistical analysis — regardless of whether it reads VCF files. The only
> containers that reliably provide bgzip/tabix as executables are those whose primary purpose
> is BAM/VCF manipulation: samtools, bwa/bwa-mem2, htslib, bcftools, deepvariant,
> expansionhunter, vcfanno, vep.

**Containers confirmed to lack bgzip/tabix:**
- `quay.io/biocontainers/hmtnote:*` (Python annotation tool)
- `quay.io/biocontainers/genmod:*` (Python scoring tool)
- `quay.io/biocontainers/stranger:*` (Python annotation tool)
- `quay.io/biocontainers/manta:*` (C++ SV caller — ships its own Python but no htslib CLI)
- `docker.io/broadinstitute/gatk:*` (Java — no bcftools)

**Containers confirmed to include bgzip/tabix:**
- `quay.io/biocontainers/mulled-v2-e5d375990341c5aef3c9aff74f96f66f65375ef6:*` (bwa-mem2+samtools)
- `quay.io/biocontainers/expansionhunter:*` (htslib dep)
- `quay.io/biocontainers/vcfanno:*` (htslib dep)
- `quay.io/biocontainers/ensembl-vep:*` (htslib dep)

**Containers confirmed to include bcftools:**
- `quay.io/biocontainers/bcftools:1.17--h3cc50cf_1` — the dedicated bcftools container; use this

**Containers that appear to have bcftools but do NOT:**
- `quay.io/biocontainers/glnexus:*` — glnexus lists bcftools as a Bioconda dep, but the binary
  is not on PATH at runtime. Confirmed broken at line 48. Use the bcftools container instead.

**Proactive approach:** When writing a step for any annotation/scoring tool, immediately
plan a companion compress step using the mulled container. When bcftools normalization is
needed, use `quay.io/biocontainers/bcftools:1.17--h3cc50cf_1` as a separate step.

---

## 13. genmod compound Must Not Be Used for MT Variants

**Problem:** `genmod compound` ran for 2.5+ hours on a 90-variant MT VCF before being
cancelled. The process never terminated.

**Root Cause:** `genmod compound` detects compound heterozygous variants — pairs of
heterozygous variants in the same gene in an affected individual, not present together in
either parent. This concept applies only to autosomal recessive inheritance. MT variants
are maternally inherited and haploid; compound het detection is biologically inapplicable
and causes genmod to hang indefinitely on MT VCFs.

**Fix:** Skip `genmod compound` in MT annotation pipelines entirely. Use the output of
`genmod score` (or `genmod models` if no score config) as the final ranked VCF:
```bash
# genmod compound intentionally omitted for MT:
# - MT variants are haploid/maternally inherited, no compound hets possible
# - genmod compound hangs indefinitely on MT VCFs
cp ./scored.vcf ./ranked.vcf
```

**Note:** `genmod compound` remains appropriate for nuclear SNV annotation.

---

## 14. Base Agent Image Has All Standard BFx Tools

**Discovery:** When a step uses `type: cmd` without specifying `docker: image:`, the step runs
in the base VSW3 agent image, which includes a full suite of standard bioinformatics CLI tools:
`bcftools`, `bgzip`, `tabix`, `samtools`, and others.

**Implication:** A dedicated `bcftools` container is not needed. Any step that only requires
bcftools, bgzip, or tabix can simply omit the `docker:` block:

```yaml
- name: normalize_vcf
  type: cmd
  # no docker: image: block — base image has bcftools, bgzip, tabix, samtools
  args:
    - |- # shell
      bcftools norm ...
      bgzip ...
      tabix ...
```

**Contrast with annotation-specific containers (item 12):** Annotation tool containers
(hmtnote, genmod, stranger, etc.) are pulled as separate isolated images and do NOT have these
tools. The base agent image is only the default execution context when no docker image is
specified.

**Rule:**
- For steps that only need bcftools/bgzip/tabix/samtools: omit `docker: image:` entirely.
- For steps using a specific tool container: assume bgzip/tabix/bcftools absent (item 12) and
  split those operations into a companion step without a docker image (or use the mulled image).

**Affected steps updated:** `normalize_snvs` (call_snvs.task.yaml),
`normalize_mt_snvs` (call_mito_snvs.task.yaml) — changed from
`quay.io/biocontainers/bcftools:1.17--h3cc50cf_1` to base agent image (no docker image).

---

## 15. Do Not Port Annotation Steps — Exclude Them Entirely

**Decision:** Annotation steps (VEP, vcfanno, genmod, HmtNote, Haplogrep3) were the source of
repeated, cascading failures during this port: missing bgzip/tabix (items 1, 12), genmod
compound hanging indefinitely on MT variants (item 13), and SNV annotation failing too. After
debugging several of these, the conclusion is that annotation pipelines are not worth porting
into VSW3 task workflows.

**Reason:** The platform already provides built-in, managed variant annotation tools that are
better integrated, maintained, and require no container management. Porting annotation
from nf-core adds significant complexity — large VEP cache prerequisites, genmod TOML
configuration, vcfanno TOML + resource files — for capabilities the platform already covers.

**Rule: When porting a Nextflow workflow to VSW3, exclude all annotation and clinical ranking
stages.** Stop at variant calling. The output VCFs are consumed by the platform's annotation
tools downstream.

**What "annotation" means in this context:**
- Functional consequence annotation: VEP, ANNOVAR, SnpEff
- Population frequency annotation: vcfanno, vcftools
- Disease/MT-specific annotation: HmtNote, ClinVar lookups
- Clinical scoring and inheritance ranking: genmod, exomiser
- Haplogroup classification: Haplogrep3
- STR pathogenicity tagging: Stranger (note: Stranger *within* a calling task like
  ExpansionHunter is fine since it's bundled and lightweight; it's the heavyweight multi-tool
  annotation pipelines that should be excluded)

**What to keep:**
- All alignment, QC, and variant calling steps
- Basic post-processing normalization (bcftools norm, dedup) — this is part of calling, not annotation
- Tool-specific filtering of calls (FilterMutectCalls, manta filter) — part of calling

**Files removed:**
- `tasks/annotate_snvs.task.yaml`
- `tasks/mito/annotate_mito_snvs.task.yaml`
- Stages 10 & 11 from `raredisease.workflow.yaml`
- Stage 4 from `mito_variation.workflow.yaml`
- Annotation images from `docker-images.txt` (vcfanno, ensembl-vep, genmod, hmtnote, haplogrep3)

---

## 16. Filename-Derived Sample Names — Copy BAM with Correct Filename

**Problem:** Some bioinformatics tools derive the sample name for VCF output from the
**reads filename**, not from the BAM `@RG SM` tag. When inputs are copied to scratch as
`./input.bam` (a common pattern for cloud-storage compatibility), these tools embed `input`
as the sample name in all VCF/BCF output headers.

**Confirmed offenders:**
- **ExpansionHunter v5.0.0** — uses the reads filename stem as the VCF sample column by default.
  With `--reads ./input.bam`, the VCF #CHROM line shows `input`.

**Tools that correctly use the BAM `@RG SM` tag (no action needed):**
- DeepVariant — reads SM tag from BAM header
- GATK Mutect2 — reads SM tag from BAM header
- Manta — reads SM tag from BAM header

**Fix:** Copy the BAM to scratch using `${sample_name}.bam` as the filename (not `input.bam`):
```bash
cp "$input_bam" ./${sample_name}.bam
cp "${input_bam}.bai" ./${sample_name}.bam.bai
ExpansionHunter \
    --reads ./${sample_name}.bam \
    ...
```

**Note:** `--sample-id` does NOT exist in ExpansionHunter v5.0.0. Passing it causes an
immediate SIGABRT crash (exit code 134). The reads filename is the only way to control
the sample name in this version.

**General rule:** When a tool writes a VCF with a sample column, check whether it uses
the BAM header or the filename for the sample name. If it uses the filename and the file
is copied to scratch as `input.bam`, the sample name will be wrong. Always test by
inspecting the `#CHROM` header line:
```bash
zcat output.vcf.gz | grep -m1 "^#CHROM" | cut -f10-
```

---

---

## 17. VSPipeline Integration Pattern

**Purpose:** To feed output VCFs into VarSeq for downstream tertiary analysis, each calling
task registers its output with a per-sample JSON file. A final optional workflow stage
collects those JSON files and runs VSPipeline to create VarSeq projects.

### Part A — Per-Task JSON Registration

At the end of each calling task's final step, add:

```bash
# Register output with VSPipeline
python3 "${TASK_DIR}/vspipeline-resources/vspipeline_utilities.py" update-vspipeline-json \
    --input_dir "$output_folder" \
    --sample "$sample_name" \
    --file "${output_folder}/${sample_name}.snvs.vcf.gz" \
    --file_type multiverse \
    --task_name snvs \
    --scratch_dir "$workdir" || \
    { echo "Warning: Failed to update vspipeline_inputs.json, continuing..."; }
```

**File type mapping:**
- `multiverse` — standard SNV/indel VCF (nuclear SNVs, mitochondrial SNVs)
- `bnd` — structural/breakend variants (SVs, repeat expansions)
- `cnv` — copy number variants
- `region` — region-based files

**task_name** determines the output JSON filename: `${sample_name}_${task_name}_vspipeline_inputs.json`.
Use a short, descriptive name matching the calling task (e.g., `snvs`, `svs`, `repeats`, `mt_snvs`).

**Path to `vspipeline_utilities.py`** depends on where the task file lives:
- Tasks in `tasks/` → `${TASK_DIR}/vspipeline-resources/vspipeline_utilities.py`
- Tasks in `tasks/mito/` → `${TASK_DIR}/../vspipeline-resources/vspipeline_utilities.py`

**CRITICAL — VSPipeline registration MUST run in a base-agent step (no docker):**
Bioconda `quay.io/biocontainers/mulled-v2-*` containers do NOT include python3. A
`if command -v python3` guard silently skips registration — producing no JSON file and
causing all affected variant types to be absent from the VarSeq project.

**Rule:** Always put the `update-vspipeline-json` call in a dedicated `type: cmd` step
with no `docker: image:` entry, added after the final docker step. Do NOT embed it inside
a docker step, even with a graceful fallback. The base agent always has python3.

```yaml
  - name: register_vspipeline
    description: Register <type> VCF with VSPipeline
    type: cmd
    args:
      - |- # shell
        set -euo pipefail
        python3 "${TASK_DIR}/vspipeline-resources/vspipeline_utilities.py" update-vspipeline-json \
            --input_dir "$output_folder" \
            --sample "$sample_name" \
            --file "${output_folder}/${sample_name}.<output>.vcf.gz" \
            --file_type <multiverse|bnd|cnv> \
            --task_name <name> \
            --scratch_dir "/scratch" || \
            { echo "Warning: Failed to update vspipeline_inputs.json, continuing..."; }
```

**ALL variant output types must be registered** — the VarSeq project will silently be
missing variant tables if any are omitted. Typical required registrations per workflow:
- Nuclear SNVs → `multiverse`
- Mitochondrial SNVs → `multiverse`
- Structural variants (SVs) → `bnd`
- Repeat expansions → `bnd`
- Copy number variants (CNVs) → `cnv`

When porting a Nextflow workflow, audit every variant-producing task and ensure each one
has a `register_vspipeline` step.

**Path to `vspipeline_utilities.py`** depends on where the task file lives:
- Tasks in `tasks/` → `${TASK_DIR}/vspipeline-resources/vspipeline_utilities.py`
- Tasks in `tasks/mito/` → `${TASK_DIR}/../vspipeline-resources/vspipeline_utilities.py`

### Part B — Workflow Stages

Add two optional stages at the end of the workflow:

```yaml
- name: Generate VSBatch File for VSPipeline
  task_path: tasks/vspipeline-resources/generate_vsbatch.task.yaml
  run_step: optional_default_skip
  depends_on:
    - <all calling stages>
  task_parameters:
    - name: input_folder      # same output_folder used by calling stages
    - name: vsproject_template
      path: AppData/VarSeq/User Data/ProjectTemplates/
      value: "AppData/VarSeq/User Data/ProjectTemplates/<Template Name>.vsproject-template"
      persist_key: "<workflow>.vsproject_template"
    - name: overwrite_project   # boolean, default "true"
    - name: cohort              # boolean, default "false"

- name: Create VarSeq Project with VSPipeline
  task_path: tasks/vspipeline-resources/vspipeline.task.yaml
  run_step: optional_default_skip
  depends_on:
    - Generate VSBatch File for VSPipeline
  glob_parameter:
    path:
      type: stage
      stage: Generate VSBatch File for VSPipeline
      parameter: input_folder
    glob_ex: '**/*.vsbatch'
    output_parameters:
      - task_parameter_name: vsbatch_file
        expression: '${0}'
```

### Part C — Repository Setup

**Submodule:**
```
[submodule "tasks/vspipeline-resources"]
    path = tasks/vspipeline-resources
    url = https://github.com/goldenhelix/vspipeline-resources.git
```

Add with `git submodule add https://github.com/goldenhelix/vspipeline-resources.git tasks/vspipeline-resources`.
In air-gapped environments, copy files from an existing clone and set up git metadata manually
(see nf-core Rare Disease setup as a reference).

**Project templates:**
- Place `.vsproject-template` files in `.project_templates/` at the repo root.
- Create `install.sh` to copy them to `${WORKSPACE_DIR}/AppData/VarSeq/User Data/ProjectTemplates/`.
- Users run `install.sh` once before using the VSPipeline stages.
- Copy an existing template from the Sentieon Secondary Analysis repo and rename it.
- **Important:** The template must have the correct assembly in its `"genome"` field — the
  `generate_vsbatch.task.yaml` task validates this against `$GH_WORKSPACE_ASSEMBLY`.

**Note on `pipeline/` subdirectory:** The Sentieon Secondary Analysis workflow.yaml files
reference paths like `tasks/vspipeline-resources/pipeline/generate_vsbatch.task.yaml`. In
the actual submodule, there is NO `pipeline/` subdirectory — the files are flat in
`tasks/vspipeline-resources/`. Use the flat paths.

---

## Summary Table

| # | Category | Root Cause | Impact |
|---|----------|-----------|--------|
| 1 | Container tools | bgzip/tabix/bcftools not in many containers | exit 127 |
| 2 | Idempotency | GATK/Picard refuse to overwrite existing outputs | exit 1 on retry |
| 3 | Picard indexing | No samtools in Picard container | exit 127 |
| 4 | Docker registry | docker.io/biocontainers is incomplete mirror | image pull failure |
| 5 | Bioconda tags | Wrong build hash | image not known |
| 6 | **Resource utilization** | Accidentally throttled parallelism | 10-30x slower runtime |
| 7 | DeepVariant paths | Relative intermediate dir with subprocesses | multi-pattern error |
| 8 | Read groups | RG ID mismatch after MergeBamAlignment | NullPointerException |
| 9 | mosdepth CLI | Invalid flag, wrong prefix | argument parse error |
| 10 | EH catalog | Missing required input | immediate task failure |
| 11 | GATK container | No bcftools in GATK image | exit 127 |
| 12 | **Default assumption** | Annotation tools never have bgzip/tabix | exit 127 (repeated) |
| 13 | genmod MT hang | compound het inapplicable to MT, hangs indefinitely | infinite loop |
| 14 | **Base agent image** | Base (no docker) image has bcftools/bgzip/tabix/samtools | unnecessary container pull |
| 15 | **Exclude annotation** | Annotation stages cause cascading failures; platform has built-in tools | wasted porting effort |
| 16 | **Filename sample name** | Some tools (EH) use reads filename, not BAM @RG SM tag | `input` in VCF sample column |
| 17 | **VSPipeline integration** | Mulled containers lack python3; registration must be a base-agent step | missing variant tables in VarSeq project |
