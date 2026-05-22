#!/usr/bin/env bash
# Layer 2: CDP screenshot + VLM critique
# Usage: layer2-vlm.sh --url <page-url> --viewports 375,768,1280 [--design DESIGN.md] [--output /tmp/vlm-findings.json]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
URL=""
VIEWPORTS="375,768,1280"
DESIGN=""
OUTPUT=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --url) URL="$2"; shift 2 ;;
        --viewports) VIEWPORTS="$2"; shift 2 ;;
        --design) DESIGN="$2"; shift 2 ;;
        --output) OUTPUT="$2"; shift 2 ;;
        *) echo "Unknown arg: $1" >&2; exit 1 ;;
    esac
done

if [[ -z "$URL" ]]; then
    echo "ERROR: --url is required" >&2
    exit 1
fi

# Build args for Python helper
ARGS=(--url "$URL" --viewports "$VIEWPORTS")
[[ -n "$DESIGN" ]] && ARGS+=(--design "$DESIGN")
[[ -n "$OUTPUT" ]] && ARGS+=(--output "$OUTPUT")

exec python3 "$SCRIPT_DIR/layer2-vlm.py" "${ARGS[@]}"
