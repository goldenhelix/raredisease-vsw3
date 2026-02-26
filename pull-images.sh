#!/bin/bash
# Pull all Docker images for the nf-core Rare Disease workflow in parallel.
# Usage: bash pull-images.sh [parallelism]
#   parallelism: number of concurrent pulls (default: 4)

set -euo pipefail

PARALLEL="${1:-4}"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
MANIFEST="$SCRIPT_DIR/docker-images.txt"

echo "Pulling images from: $MANIFEST"
echo "Parallelism: $PARALLEL"
echo ""

# Strip blank lines and comment lines, then pull in parallel
# Note: use POSIX [[:space:]] not \s (not portable in all grep implementations)
grep -v '^[[:space:]]*#' "$MANIFEST" | grep -v '^[[:space:]]*$' | \
    xargs -P "$PARALLEL" -I{} sh -c 'echo "Pulling: {}" && docker pull "{}" && echo "Done: {}"'

echo ""
echo "All images pulled successfully."
