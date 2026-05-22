# UI Visual Check — Walkthrough

## How It Works End-to-End

The visual check pipeline integrates into the coder→reviewer→sprint-manager workflow. It catches UI quality issues before code review, reducing visual regressions and accessibility violations.

## Pipeline Flow

### 1. Planner writes briefing

When the planner creates a coder briefing for a UI task, it injects visual-check metadata:

```yaml
visual-check: true
dev-server-url: http://localhost:3000/dashboard
design-md: ./DESIGN.md
```

This tells the coder agent to run the visual check after implementation.

### 2. Coder implements + runs visual check (§7b)

After implementation passes tests, the coder runs:

```bash
bash ~/work-enhancement/ui-visual-check/ui-visual-check.sh \
  --files src/Dashboard.tsx src/Dashboard.css \
  --url http://localhost:3000/dashboard \
  --design ./DESIGN.md \
  --auto-fix --threshold 8
```

**What each layer does:**

| Layer | Input | Checks | Requires |
|-------|-------|--------|----------|
| 1 — Static | CSS/SCSS/JSX files | Hardcoded colors, !important, missing alt, spacing tokens | Files only |
| 2 — VLM | Screenshot via CDP | Visual alignment, spacing consistency, design token adherence | CDP + LLM |
| 3 — Heuristic | DOM via CDP | Touch targets, empty containers, overflow, contrast, focus styles | CDP |

### 3. Example output

```
## Visual Check Results

**Layers run:** 1, 2, 3
**Total findings:** 6 (2 auto-fixed, 3 flagged for review, 1 ignored)
**Duration:** 8s

### Auto-Fixed (severity ≥ 8)
- [src/Dashboard.css:14] Hardcoded color value — use a CSS variable/design token — fix applied
- [src/Dashboard.css:28] Avoid !important — refactor specificity instead — fix applied

### Flagged for Review
- [button("Submit")] (sev:8) Interactive element is 32x32px (minimum 44x44px) — Increase padding or min-width/min-height to at least 44px
- [div.list-container] (sev:7) Container has no visible content — Add empty state messaging
- [p("Loading...")] (sev:7) Contrast ratio 2.84:1 (needs 4.5:1) — Increase contrast

### Layer Summary

| Layer | Findings | Duration | Status |
|-------|----------|----------|--------|
| 1-Static | 3 | 0s | ok |
| 2-VLM | 1 | 5s | ok |
| 3-Heuristic | 2 | 2s | ok |
```

### 4. Coder handles findings

The coder follows this decision tree:

- **Severity ≥ 8 + auto-fixed:** Verify fix didn't break tests, note in result file
- **Severity 5–7 (flagged):** Include in `## Visual Check Results` section of result file for reviewer
- **Severity < 5 (ignored):** No action needed

Example result file section:

```markdown
## Visual Check Results
Ran: Layer 1 (static), Layer 3 (heuristic). Layer 2 skipped (no LLM key).
- 2 auto-fixed (hardcoded colors replaced with CSS vars)
- 3 flagged: small touch target on submit button, empty list container, low contrast on subtitle
- Tests still green after auto-fix
```

### 5. Reviewer checks visual quality (🎨)

The reviewer sees `## Visual Check Results` in the result file and checks:

- **Was visual-check run?** If not on a UI change → 🔴 Critical (send back)
- **Are medium-severity findings reasonable to leave?** Context-dependent judgment
- **Did auto-fixes introduce issues?** Spot-check the diff

Example reviewer comment:
```
🎨 Visual: Check ran, 2 auto-fixes look correct. The 32x32 submit button is acceptable
   (icon-only button with adequate padding area). Empty state for list-container should
   be addressed — filing follow-up ticket.
```

### 6. Sprint-manager gates

The GREEN gate for UI-flagged tasks requires:
- Visual check was run (present in result file)
- No unaddressed severity ≥ 8 findings
- Reviewer acknowledged flagged items

## Running Without CDP

Layer 1 works standalone — no browser needed:

```bash
bash ~/work-enhancement/ui-visual-check/ui-visual-check.sh \
  --files src/styles.css src/App.tsx
```

This catches: hardcoded colors, !important abuse, missing alt attributes, hardcoded spacing, high z-index values. Sufficient for CSS-only changes.

## Running the E2E Test

```bash
bash ~/work-enhancement/ui-visual-check/tests/e2e-test.sh
```

Exercises Layer 1 against a fixture page with intentional defects. Verifies the pipeline detects expected violations.
