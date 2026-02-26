#!/bin/bash
# Shared utility functions for nf-core Rare Disease workflow tasks

# ============================================================
# FILE DISCOVERY
# ============================================================

# Find a required file by name in a directory. Exit with error if not found.
# Usage: find_file "pattern" "description" "search_dir"
find_file() {
    local pattern="$1"
    local description="$2"
    local search_dir="$3"

    mapfile -t matches < <(find "$search_dir" -maxdepth 1 -name "$pattern" -type f)

    if [ "${#matches[@]}" -eq 0 ]; then
        echo "ERROR: No $description found matching: $pattern" >&2
        echo "  Searched in: $search_dir" >&2
        exit 1
    fi

    echo "${matches[0]}"
}

# Find a file optionally (returns empty string if not found, no error)
find_file_optional() {
    local pattern="$1"
    local search_dir="$2"

    mapfile -t matches < <(find "$search_dir" -maxdepth 1 -name "$pattern" -type f)

    if [ "${#matches[@]}" -eq 0 ]; then
        echo ""
    else
        echo "${matches[0]}"
    fi
}

# ============================================================
# MT REFERENCE PREPARATION
# Builds MT + shifted MT FASTA indices in ${output_folder}/mt_refs/
# Requires: gatk, bwa-mem2, samtools (must be in PATH or called from within container)
# Usage: prepare_mt_refs <ref_fasta> <mito_name> <output_folder>
# ============================================================
prepare_mt_refs() {
    local ref_fasta="$1"
    local mito_name="$2"
    local output_folder="$3"

    local mt_refs_dir="${output_folder}/mt_refs"
    mkdir -p "$mt_refs_dir"

    echo "=== Preparing MT reference files ===" >&2
    echo "  Reference: $ref_fasta" >&2
    echo "  MT contig: $mito_name" >&2
    echo "  Output: $mt_refs_dir" >&2

    # Extract MT FASTA from genome
    echo "Extracting $mito_name from reference genome..." >&2
    samtools faidx "$ref_fasta" "$mito_name" > "${mt_refs_dir}/mt.fasta"
    samtools faidx "${mt_refs_dir}/mt.fasta"

    # Create sequence dictionary for MT
    gatk CreateSequenceDictionary \
        -R "${mt_refs_dir}/mt.fasta" \
        -O "${mt_refs_dir}/mt.dict"

    # Build BWA-MEM2 index for standard MT
    echo "Building BWA-MEM2 index for standard MT..." >&2
    bwa-mem2 index "${mt_refs_dir}/mt.fasta"

    # Create shifted MT FASTA using GATK ShiftFasta
    echo "Creating shifted MT FASTA with GATK ShiftFasta..." >&2
    gatk ShiftFasta \
        -R "${mt_refs_dir}/mt.fasta" \
        -O "${mt_refs_dir}/mt_shift.fasta" \
        --shift-back-output "${mt_refs_dir}/mt_shift.chain"

    # Index shifted FASTA
    samtools faidx "${mt_refs_dir}/mt_shift.fasta"

    # Create sequence dictionary for shifted MT
    gatk CreateSequenceDictionary \
        -R "${mt_refs_dir}/mt_shift.fasta" \
        -O "${mt_refs_dir}/mt_shift.dict"

    # Build BWA-MEM2 index for shifted MT
    echo "Building BWA-MEM2 index for shifted MT..." >&2
    bwa-mem2 index "${mt_refs_dir}/mt_shift.fasta"

    echo "=== MT reference preparation complete ===" >&2
    ls -lh "$mt_refs_dir" >&2
}

# ============================================================
# RESOURCE HELPERS
# ============================================================

# Calculate picard memory allocation (GB - 4 for headroom)
picard_memory() {
    echo "$((AGENT_MEMORY_GB - 4))g"
}

# Calculate GATK memory allocation (in MB, leaving headroom)
gatk_memory_mb() {
    echo "$(( (AGENT_MEMORY_GB - 4) * 1024 ))"
}
