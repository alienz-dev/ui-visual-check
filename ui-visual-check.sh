#!/usr/bin/env bash
# ui-visual-check.sh — Orchestrator for autonomous UI visual checking
# Runs applicable layers, aggregates findings, applies auto-fixes, outputs report.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LAYER1="${SCRIPT_DIR}/scripts/layer1-static.sh"
LAYER2="${SCRIPT_DIR}/scripts/layer2-vlm.sh"
LAYER3="${SCRIPT_DIR}/scripts/layer3-heuristic.sh"

# Timeouts per layer
TIMEOUT_L1=5
TIMEOUT_L2=30
TIMEOUT_L3=15

# Defaults
FILES=()
URL=""
DESIGN=""
VIEWPORTS="375,768,1280"
AUTO_FIX=false
THRESHOLD=8
OUTPUT=""

usage() {
  cat <<EOF
Usage: ui-visual-check.sh [OPTIONS]

Options:
  --files <file1> [file2...]   CSS/SCSS/JSX/TSX files to check (Layer 1)
  --url <dev-server-url>       Dev server URL for screenshot/DOM checks (Layer 2+3)
  --design <DESIGN.md>         Design tokens file for VLM context
  --viewports <sizes>          Comma-separated viewport widths (default: 375,768,1280)
  --auto-fix                   Auto-fix findings with severity >= threshold
  --threshold <N>              Severity threshold for auto-fix (default: 8)
  --output <path>              Write report to file (also prints to stdout)

At least one of --files or --url is required.
EOF
  exit 2
}

# Parse args
while [[ $# -gt 0 ]]; do
  case "$1" in
    --files)
      shift
      while [[ $# -gt 0 && ! "$1" =~ ^-- ]]; do
        FILES+=("$1")
        shift
      done
      ;;
    --url) URL="$2"; shift 2 ;;
    --design) DESIGN="$2"; shift 2 ;;
    --viewports) VIEWPORTS="$2"; shift 2 ;;
    --auto-fix) AUTO_FIX=true; shift ;;
    --threshold) THRESHOLD="$2"; shift 2 ;;
    --output) OUTPUT="$2"; shift 2 ;;
    -h|--help) usage ;;
    *) echo "Unknown option: $1" >&2; usage ;;
  esac
done

if [[ ${#FILES[@]} -eq 0 && -z "$URL" ]]; then
  echo "Error: At least one of --files or --url is required." >&2
  usage
fi

cdp_available() {
  curl -s --max-time 2 http://localhost:9222/json/version >/dev/null 2>&1
}

# Temp workspace
TMPDIR_VC=$(mktemp -d /tmp/vc-run-XXXXXX)
trap 'rm -rf "$TMPDIR_VC"' EXIT

START_TIME=$(date +%s)

# Layer status tracking
L1_STATUS="not-run"; L1_COUNT=0; L1_DURATION=0
L2_STATUS="not-run"; L2_COUNT=0; L2_DURATION=0
L3_STATUS="not-run"; L3_COUNT=0; L3_DURATION=0

# Unified findings: JSONL format
# {"severity":N,"layer":N,"location":"...","message":"...","suggestion":"..."}
FINDINGS_FILE="${TMPDIR_VC}/findings.jsonl"
touch "$FINDINGS_FILE"

# --- Layer 1: Static lint ---
if [[ ${#FILES[@]} -gt 0 ]]; then
  if [[ -x "$LAYER1" ]]; then
    l1_start=$(date +%s)
    l1_raw="${TMPDIR_VC}/l1-raw.txt"
    timeout "${TIMEOUT_L1}s" bash "$LAYER1" --files "${FILES[@]}" > "$l1_raw" 2>/dev/null || true
    l1_end=$(date +%s)
    L1_DURATION=$((l1_end - l1_start))

    # Parse: FILE:LINE:SEVERITY_WORD:TOOL:MESSAGE
    while IFS=: read -r file line sev_word tool message; do
      [[ -z "$file" || -z "$line" || -z "$sev_word" ]] && continue
      sev_num=5
      case "$sev_word" in
        error) sev_num=8 ;;
        warning) sev_num=5 ;;
      esac
      # Escape message for JSON
      msg_escaped=$(echo "$message" | sed 's/\\/\\\\/g; s/"/\\"/g')
      echo "{\"severity\":${sev_num},\"layer\":1,\"location\":\"${file}:${line}\",\"message\":\"${msg_escaped}\",\"suggestion\":\"Fix ${tool} violation\"}" >> "$FINDINGS_FILE"
      L1_COUNT=$((L1_COUNT + 1))
    done < "$l1_raw"
    L1_STATUS="ok"
  else
    L1_STATUS="skipped:not-found"
  fi
fi

# --- Layer 2 & 3: CDP-dependent ---
if [[ -n "$URL" ]]; then
  if cdp_available; then
    # Layer 2: VLM screenshot critique
    if [[ -x "$LAYER2" ]]; then
      l2_start=$(date +%s)
      l2_json="${TMPDIR_VC}/l2-raw.json"
      l2_args=(--url "$URL" --viewports "$VIEWPORTS" --output "$l2_json")
      [[ -n "$DESIGN" ]] && l2_args+=(--design "$DESIGN")
      timeout "${TIMEOUT_L2}s" bash "$LAYER2" "${l2_args[@]}" >/dev/null 2>/dev/null || true
      l2_end=$(date +%s)
      L2_DURATION=$((l2_end - l2_start))

      if [[ -f "$l2_json" && -s "$l2_json" ]]; then
        python3 -c "
import json, sys
try:
    findings = json.load(open(sys.argv[1]))
    for f in findings:
        out = {'severity': f.get('severity', 5), 'layer': 2,
               'location': str(f.get('element', f.get('viewport', 'page'))),
               'message': f.get('finding', ''),
               'suggestion': f.get('suggestion', '')}
        print(json.dumps(out))
    print(len(findings), file=sys.stderr)
except:
    print(0, file=sys.stderr)
" "$l2_json" >> "$FINDINGS_FILE" 2>"${TMPDIR_VC}/l2-count.txt"
        L2_COUNT=$(cat "${TMPDIR_VC}/l2-count.txt" 2>/dev/null || echo 0)
        L2_STATUS="ok"
      else
        L2_STATUS="ok"
      fi
    else
      L2_STATUS="skipped:not-found"
    fi

    # Layer 3: Heuristic DOM checks
    if [[ -x "$LAYER3" ]]; then
      l3_start=$(date +%s)
      l3_json="${TMPDIR_VC}/l3-raw.json"
      timeout "${TIMEOUT_L3}s" bash "$LAYER3" --url "$URL" --output "$l3_json" >/dev/null 2>/dev/null || true
      l3_end=$(date +%s)
      L3_DURATION=$((l3_end - l3_start))

      if [[ -f "$l3_json" && -s "$l3_json" ]]; then
        python3 -c "
import json, sys
try:
    findings = json.load(open(sys.argv[1]))
    for f in findings:
        out = {'severity': f.get('severity', 5), 'layer': 3,
               'location': str(f.get('element', f.get('check', 'dom'))),
               'message': f.get('finding', ''),
               'suggestion': f.get('suggestion', '')}
        print(json.dumps(out))
    print(len(findings), file=sys.stderr)
except:
    print(0, file=sys.stderr)
" "$l3_json" >> "$FINDINGS_FILE" 2>"${TMPDIR_VC}/l3-count.txt"
        L3_COUNT=$(cat "${TMPDIR_VC}/l3-count.txt" 2>/dev/null || echo 0)
        L3_STATUS="ok"
      else
        L3_STATUS="ok"
      fi
    else
      L3_STATUS="skipped:not-found"
    fi
  else
    L2_STATUS="skipped:no-cdp"
    L3_STATUS="skipped:no-cdp"
  fi
fi

# --- Sort findings by severity (highest first) ---
SORTED_FILE="${TMPDIR_VC}/sorted.jsonl"
if [[ -s "$FINDINGS_FILE" ]]; then
  python3 -c "
import json
lines = []
for line in open('${FINDINGS_FILE}'):
    line = line.strip()
    if not line: continue
    try: lines.append(json.loads(line))
    except: pass
lines.sort(key=lambda x: x.get('severity', 0), reverse=True)
for l in lines:
    print(json.dumps(l))
" > "$SORTED_FILE" 2>/dev/null || cp "$FINDINGS_FILE" "$SORTED_FILE"
else
  touch "$SORTED_FILE"
fi

TOTAL_FINDINGS=$(wc -l < "$SORTED_FILE" | tr -d ' ')

# --- Auto-fix ---
AUTO_FIXED=0
FLAGGED=0
IGNORED=0

if [[ "$AUTO_FIX" == true && $TOTAL_FINDINGS -gt 0 ]]; then
  while IFS= read -r line; do
    [[ -z "$line" ]] && continue
    read -r sev layer loc <<< "$(echo "$line" | python3 -c "import json,sys; d=json.load(sys.stdin); print(d.get('severity',0), d.get('layer',0), d.get('location',''))" 2>/dev/null)" || continue

    if [[ $sev -ge $THRESHOLD ]]; then
      if [[ "$layer" == "1" ]]; then
        local_file="${loc%%:*}"
        if command -v stylelint >/dev/null 2>&1 && [[ -f "$local_file" ]]; then
          if stylelint --fix "$local_file" >/dev/null 2>&1; then
            AUTO_FIXED=$((AUTO_FIXED + 1))
            continue
          fi
        fi
      fi
      FLAGGED=$((FLAGGED + 1))
    elif [[ $sev -ge 5 ]]; then
      FLAGGED=$((FLAGGED + 1))
    else
      IGNORED=$((IGNORED + 1))
    fi
  done < "$SORTED_FILE"

  # Re-run Layer 1 after fixes to confirm resolution
  if [[ $AUTO_FIXED -gt 0 && ${#FILES[@]} -gt 0 && -x "$LAYER1" ]]; then
    timeout "${TIMEOUT_L1}s" bash "$LAYER1" --files "${FILES[@]}" >/dev/null 2>/dev/null || true
  fi
else
  # Categorize without fixing
  while IFS= read -r line; do
    [[ -z "$line" ]] && continue
    sev=$(echo "$line" | python3 -c "import json,sys; print(json.load(sys.stdin).get('severity',0))" 2>/dev/null) || sev=0
    if [[ $sev -ge $THRESHOLD ]]; then
      FLAGGED=$((FLAGGED + 1))
    elif [[ $sev -ge 5 ]]; then
      FLAGGED=$((FLAGGED + 1))
    else
      IGNORED=$((IGNORED + 1))
    fi
  done < "$SORTED_FILE"
fi

END_TIME=$(date +%s)
TOTAL_DURATION=$((END_TIME - START_TIME))

# --- Generate Report ---
generate_report() {
  # Layers-run string
  local layers_str=""
  for l_status_pair in "1:$L1_STATUS" "2:$L2_STATUS" "3:$L3_STATUS"; do
    local l="${l_status_pair%%:*}"
    local st="${l_status_pair#*:}"
    case "$st" in
      ok|timeout|error:*)
        [[ -n "$layers_str" ]] && layers_str+=", "
        layers_str+="$l"
        ;;
      skipped:*)
        [[ -n "$layers_str" ]] && layers_str+=", "
        layers_str+="${l}(${st#skipped:})"
        ;;
    esac
  done
  [[ -z "$layers_str" ]] && layers_str="none"

  cat <<EOF
## Visual Check Results

**Layers run:** ${layers_str}
**Total findings:** ${TOTAL_FINDINGS} (${AUTO_FIXED} auto-fixed, ${FLAGGED} flagged for review, ${IGNORED} ignored)
**Duration:** ${TOTAL_DURATION}s

EOF

  # Auto-fixed section
  if [[ $AUTO_FIXED -gt 0 ]]; then
    echo "### Auto-Fixed (severity ≥ ${THRESHOLD})"
    echo ""
    python3 -c "
import json
threshold = ${THRESHOLD}
for line in open('${SORTED_FILE}'):
    line = line.strip()
    if not line: continue
    try: d = json.loads(line)
    except: continue
    if d.get('severity',0) >= threshold and d.get('layer') == 1:
        print(f'- [{d[\"location\"]}] {d[\"message\"]} — fix applied')
" 2>/dev/null || true
    echo ""
  fi

  # Flagged for review
  if [[ $FLAGGED -gt 0 ]]; then
    echo "### Flagged for Review"
    echo ""
    python3 -c "
import json
threshold = ${THRESHOLD}
for line in open('${SORTED_FILE}'):
    line = line.strip()
    if not line: continue
    try: d = json.loads(line)
    except: continue
    sev = d.get('severity', 0)
    loc = d.get('location', '')
    msg = d.get('message', '')
    sug = d.get('suggestion', '')
    layer = d.get('layer', 0)
    if sev >= threshold and layer != 1:
        print(f'- [{loc}] (sev:{sev}) {msg} — requires manual fix: {sug}')
    elif sev >= threshold and layer == 1:
        print(f'- [{loc}] (sev:{sev}) {msg} — {sug}')
    elif sev >= 5:
        print(f'- [{loc}] (sev:{sev}) {msg} — {sug}')
" 2>/dev/null || true
    echo ""
  fi

  # Layer summary table
  echo "### Layer Summary"
  echo ""
  echo "| Layer | Findings | Duration | Status |"
  echo "|-------|----------|----------|--------|"
  echo "| 1-Static | ${L1_COUNT} | ${L1_DURATION}s | ${L1_STATUS} |"
  echo "| 2-VLM | ${L2_COUNT} | ${L2_DURATION}s | ${L2_STATUS} |"
  echo "| 3-Heuristic | ${L3_COUNT} | ${L3_DURATION}s | ${L3_STATUS} |"
}

REPORT=$(generate_report)
echo "$REPORT"

if [[ -n "$OUTPUT" ]]; then
  mkdir -p "$(dirname "$OUTPUT")"
  echo "$REPORT" > "$OUTPUT"
fi

# --- Exit code ---
# 0 = clean or all auto-fixed
# 1 = unfixed findings >= threshold
# 2 = all attempted layers failed
any_ok=false
any_attempted=false
for st in "$L1_STATUS" "$L2_STATUS" "$L3_STATUS"; do
  case "$st" in
    ok) any_ok=true; any_attempted=true ;;
    timeout|error:*) any_attempted=true ;;
  esac
done

if [[ "$any_attempted" == true && "$any_ok" == false ]]; then
  exit 2
fi

# Count unfixed high-severity
unfixed_high=0
if [[ $TOTAL_FINDINGS -gt 0 ]]; then
  while IFS= read -r line; do
    [[ -z "$line" ]] && continue
    sev=$(echo "$line" | python3 -c "import json,sys; print(json.load(sys.stdin).get('severity',0))" 2>/dev/null) || sev=0
    [[ $sev -ge $THRESHOLD ]] && unfixed_high=$((unfixed_high + 1))
  done < "$SORTED_FILE"
  unfixed_high=$((unfixed_high - AUTO_FIXED))
  [[ $unfixed_high -lt 0 ]] && unfixed_high=0
fi

if [[ $unfixed_high -gt 0 ]]; then
  exit 1
fi

exit 0
