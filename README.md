# nf-core Rare Disease (WGS)

Whole-genome sequencing analysis pipeline for rare Mendelian disease diagnosis.

## What This Workflow Does

Starting from FASTQ files, this pipeline:

1. Aligns reads to the reference genome (BWA-MEM2)
2. Checks alignment quality (coverage, duplication rate, insert size)
3. Calls nuclear SNVs and small indels (DeepVariant + GLnexus)
4. Calls structural variants — large deletions, inversions, translocations (Manta)
5. Detects repeat expansion disorders like Huntington's and Fragile X (ExpansionHunter)
6. Calls mitochondrial variants using a specialized dual-alignment strategy (GATK Mutect2)
7. Annotates and ranks all variants by clinical relevance (VEP + genmod)

**Multiple samples are processed in parallel.** Place all FASTQ files in one folder and run once.

---

## Before You Start

### FASTQ File Naming

Files must follow this naming convention:

```
{SampleName}_{suffix}_R1.fastq.gz
{SampleName}_{suffix}_R2.fastq.gz
```

The **sample name** is everything before the **first underscore**. The `{suffix}` is any additional text between the sample name and `_R1` (e.g., lane, index, or run ID from the sequencer).

Examples:
- `Patient01_S1_R1.fastq.gz` / `Patient01_S1_R2.fastq.gz` → sample name `Patient01`
- `NA12878_S1_L001_R1.fastq.gz` / `NA12878_S1_L001_R2.fastq.gz` → sample name `NA12878`

Sample names **cannot contain underscores** (use letters, digits, and hyphens only — e.g., `Patient-01`, not `Patient_01`).

### Required Files

| File | Notes |
|------|-------|
| FASTQ folder | Contains all `*_R1.fastq.gz` / `*_R2.fastq.gz` pairs |
| Reference genome FASTA | GRCh38 or GRCh37; must have a `.fai` index in the same folder |

### Optional but Recommended

| File | Purpose |
|------|---------|
| ExpansionHunter Variant Catalog | Required for the Repeat Expansions stage. Download from [Illumina/ExpansionHunter](https://github.com/Illumina/ExpansionHunter/tree/master/variant_catalog) |
| Pre-built BWA-MEM2 index | Skips a ~30-minute index-building step. |

---

## How to Run

### Step 1 — Prepare Directories
Set the **Input Folder** (containing your FASTQ files), an **Output Folder**, and the **Reference Genome**. Leave the genome build and MT contig name at their defaults unless you are using GRCh37.

### Step 2 — Align Reads
This stage runs automatically for each sample found in the input folder. Set the **BWA-MEM2 Index Directory** if you have a pre-built index.

### Step 3 — Remaining Stages
All downstream stages (variant calling, annotation) run automatically, one job per sample. For the **Annotate** stages, provide your VEP cache and optional config files if you want full annotation.

### Optional Stages
- **BAM QC** — Enabled by default. Produces coverage and alignment quality reports.
- **Call SVs** — Enabled by default. Calls structural variants with Manta.
- **Call Repeat Expansions** — Disabled by default. Enable and provide the variant catalog JSON to detect STR expansions.

---

## Output Files

All results are written to a single output folder. Files are prefixed with the sample name.

```
{output_folder}/
├── {sample}_dedup.bam                    # Aligned, duplicate-marked BAM
├── {sample}_dedup.bam.bai                # BAM index
├── {sample}.markdup.metrics.txt          # Duplication rate
├── {sample}.mosdepth.summary.txt         # Coverage summary
├── {sample}.qualimap/                    # Full QC report
├── {sample}.snvs.vcf.gz                  # Nuclear SNVs (DeepVariant + GLnexus)
├── {sample}.snvs.ranked.vcf.gz           # Annotated + clinically ranked nuclear SNVs
├── {sample}.deepvariant.g.vcf.gz         # gVCF (for future joint genotyping)
├── {sample}.svs.vcf.gz                   # Structural variants (PASS only)
├── {sample}.repeats.annotated.vcf.gz     # Repeat expansions (if stage enabled)
├── {sample}.mt_snvs.vcf.gz              # Mitochondrial SNVs
├── {sample}.mt_snvs.ranked.vcf.gz       # Annotated + ranked MT SNVs
├── {sample}.mt.haplogroup.txt           # MT haplogroup (Haplogrep3)
└── {sample}.ped                          # Pedigree file (auto-generated if not provided)
```

---

## Standalone Mitochondrial Analysis

Use the **Mitochondrial Variation Analysis** workflow (`mito_variation.workflow.yaml`) to run MT-only analysis on an existing genome-aligned BAM. This is useful to augment results from a previous pipeline.

Required inputs: genome-aligned BAM, reference genome FASTA, sample name, output folder.

---

## Common Questions

**How do I handle multiple samples with different sexes?**
Set **Sample Sex** to `unknown` (the default) for mixed batches. This is conservative — it disables haploid calling on chrX/Y but avoids incorrect calls. Run samples with known sex separately if haploid calling is important.

**BWA-MEM2 is slow on the first run.**
It builds the genome index (~30 min for GRCh38). On subsequent runs, provide the **BWA-MEM2 Index Directory** to skip this step.

**VEP annotation is not running.**
Provide the **VEP Cache Directory**. Download it with:
```
vep_install -a cfp -s homo_sapiens -y GRCh38 --CACHEDIR /path/to/cache
```
Make sure **VEP Cache Version** matches the downloaded version (default: 112).

**genmod ranking is skipped.**
Provide a **Genmod Score Config** file. Without it, variants have inheritance models annotated but no rank score.

**Mutect2 MT calling is very slow.**
Reduce **MT Subsampling Target Depth** (e.g., to 100x). Very high MT coverage (>500x) significantly slows Mutect2.

**The Repeat Expansions stage is skipped.**
Enable the stage and provide an **ExpansionHunter Variant Catalog** JSON file. Download for GRCh38:
```
ExpansionHunter/variant_catalog/grch38/variant_catalog.json
```

---

## References

- BWA-MEM2: https://github.com/bwa-mem2/bwa-mem2
- DeepVariant: https://github.com/google/deepvariant
- GLnexus: https://github.com/dnanexus-rnd/GLnexus
- GATK4: https://gatk.broadinstitute.org/
- Manta: https://github.com/Illumina/manta
- ExpansionHunter: https://github.com/Illumina/ExpansionHunter
- VEP: https://www.ensembl.org/info/docs/tools/vep/
- HmtNote: https://github.com/robertopreste/HmtNote
- Haplogrep3: https://haplogrep.i-med.ac.at/
- genmod: https://github.com/Clinical-Genomics/genmod
- vcfanno: https://github.com/brentp/vcfanno
- nf-core/raredisease: https://github.com/nf-core/raredisease
