#!/usr/bin/env bash
# Layer 3: Heuristic DOM checks via CDP
# Runs deterministic DOM checks for common UX issues
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
URL=""
VIEWPORT=1280
OUTPUT="/tmp/heuristic-findings.json"

usage() {
    echo "Usage: $0 --url <page-url> [--viewport 375|768|1280] [--output /path/to/output.json]"
    exit 1
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --url) URL="$2"; shift 2 ;;
        --viewport) VIEWPORT="$2"; shift 2 ;;
        --output) OUTPUT="$2"; shift 2 ;;
        *) usage ;;
    esac
done

[[ -z "$URL" ]] && usage

# Check CDP availability
WS_URL=""
if command -v curl &>/dev/null; then
    WS_URL=$(curl -s --max-time 5 http://localhost:9222/json/version 2>/dev/null | python3 -c "import sys,json; print(json.load(sys.stdin)['webSocketDebuggerUrl'])" 2>/dev/null || true)
fi

if [[ -z "$WS_URL" ]]; then
    echo "WARNING: CDP not available at localhost:9222" >&2
    echo "[]" > "$OUTPUT"
    echo "[]"
    exit 0
fi

# Run Python helper with timeout
timeout 15 python3 "$SCRIPT_DIR/layer3-heuristic.py" \
    --url "$URL" \
    --viewport "$VIEWPORT" \
    --output "$OUTPUT" \
    --ws-url "$WS_URL"

exit 0
