#!/usr/bin/env bash
# E2E test for ui-visual-check — exercises Layer 1 against defective fixture
# Layer 2/3 (CDP) tested as bonus if available
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
FIXTURE_DIR="${SCRIPT_DIR}/fixtures/defective-page"
CSS_FILE="${FIXTURE_DIR}/styles.css"

PASS=0
FAIL=0
TOTAL=0

assert_contains() {
  local label="$1" output="$2" pattern="$3"
  TOTAL=$((TOTAL + 1))
  if echo "$output" | grep -qi "$pattern"; then
    echo "  ✅ PASS: $label"
    PASS=$((PASS + 1))
  else
    echo "  ❌ FAIL: $label (expected pattern: $pattern)"
    FAIL=$((FAIL + 1))
  fi
}

assert_exit_nonzero() {
  local label="$1" code="$2"
  TOTAL=$((TOTAL + 1))
  if [[ "$code" -ne 0 ]]; then
    echo "  ✅ PASS: $label (exit=$code)"
    PASS=$((PASS + 1))
  else
    echo "  ❌ FAIL: $label (expected non-zero exit, got 0)"
    FAIL=$((FAIL + 1))
  fi
}

echo "=== E2E Test: ui-visual-check ==="
echo ""

# --- Layer 1 Only (no server needed) ---
echo "--- Layer 1: Static lint against defective CSS ---"
L1_OUTPUT=$(bash "$PROJECT_DIR/scripts/layer1-static.sh" --files "$CSS_FILE" 2>/dev/null || true)

assert_contains "Detects hardcoded colors" "$L1_OUTPUT" "Hardcoded color"
assert_contains "Detects !important" "$L1_OUTPUT" "!important"
assert_contains "Detects hardcoded spacing" "$L1_OUTPUT" "Hardcoded spacing"
assert_contains "Detects z-index > 100" "$L1_OUTPUT" "z-index"

echo ""
echo "--- Full orchestrator (Layer 1 only, --files) ---"
ORCH_OUTPUT=$(bash "$PROJECT_DIR/ui-visual-check.sh" --files "$CSS_FILE" 2>/dev/null)
ORCH_EXIT=$?

assert_exit_nonzero "Orchestrator exits non-zero on violations" "$ORCH_EXIT"
assert_contains "Report shows Layer 1 findings" "$ORCH_OUTPUT" "1-Static"
assert_contains "Report shows total findings > 0" "$ORCH_OUTPUT" "Total findings"

# --- Layer 2/3: CDP bonus (if available) ---
echo ""
if curl -s --max-time 2 http://localhost:9222/json/version >/dev/null 2>&1; then
  echo "--- Layer 2/3: CDP available — running full check ---"

  # Start HTTP server
  PORT=18923
  python3 -m http.server "$PORT" --directory "$PROJECT_DIR" >/dev/null 2>&1 &
  SERVER_PID=$!
  sleep 1

  FULL_OUTPUT=$(bash "$PROJECT_DIR/ui-visual-check.sh" \
    --files "$CSS_FILE" \
    --url "http://localhost:${PORT}/tests/fixtures/defective-page/index.html" 2>/dev/null)

  assert_contains "Layer 2 ran" "$FULL_OUTPUT" "2-VLM"
  assert_contains "Layer 3 ran" "$FULL_OUTPUT" "3-Heuristic"

  kill "$SERVER_PID" 2>/dev/null || true
  wait "$SERVER_PID" 2>/dev/null || true
else
  echo "--- Layer 2/3: CDP not available — skipping (Layer 1 sufficient) ---"
fi

# --- Summary ---
echo ""
echo "=== Results: ${PASS}/${TOTAL} passed, ${FAIL} failed ==="

if [[ $FAIL -gt 0 ]]; then
  exit 1
fi
exit 0
