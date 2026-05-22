#!/usr/bin/env bash
# Layer 1 Static Lint Runner
# Usage: layer1-static.sh --files src/App.tsx src/styles.css [--design DESIGN.md]
# Output: FILE:LINE:SEVERITY:TOOL:MESSAGE (one per line)
# Exit: 0 if no errors (warnings OK), 1 if errors found

set -euo pipefail

FILES=()
DESIGN_FILE=""
ERRORS_FOUND=0

# Parse arguments
while [[ $# -gt 0 ]]; do
  case "$1" in
    --files)
      shift
      while [[ $# -gt 0 && ! "$1" =~ ^-- ]]; do
        FILES+=("$1")
        shift
      done
      ;;
    --design)
      shift
      DESIGN_FILE="${1:-}"
      shift
      ;;
    *)
      shift
      ;;
  esac
done

if [[ ${#FILES[@]} -eq 0 ]]; then
  echo "ERROR: No files provided. Usage: layer1-static.sh --files <file1> [file2...]" >&2
  exit 1
fi

# Separate files by type
CSS_FILES=()
JSX_FILES=()
for f in "${FILES[@]}"; do
  case "$f" in
    *.css|*.scss|*.sass|*.less) CSS_FILES+=("$f") ;;
    *.jsx|*.tsx) JSX_FILES+=("$f") ;;
  esac
done

# --- Stylelint checks on CSS/SCSS files ---
run_stylelint() {
  if [[ ${#CSS_FILES[@]} -eq 0 ]]; then
    return
  fi

  for f in "${CSS_FILES[@]}"; do
    [[ -f "$f" ]] || continue

    local line_num=0
    while IFS= read -r line; do
      line_num=$((line_num + 1))

      # Hardcoded colors (hex)
      if [[ "$line" =~ \#[0-9a-fA-F]{3,8} ]]; then
        echo "${f}:${line_num}:error:stylelint:Hardcoded color value — use a CSS variable/design token"
        ERRORS_FOUND=1
      fi

      # Hardcoded spacing (px values not using var())
      if [[ "$line" =~ :[[:space:]]*[0-9]+px ]] && [[ ! "$line" =~ var\( ]]; then
        echo "${f}:${line_num}:warning:stylelint:Hardcoded spacing value — use a design token"
      fi

      # !important
      if [[ "$line" =~ \!important ]]; then
        echo "${f}:${line_num}:error:stylelint:Avoid !important — refactor specificity instead"
        ERRORS_FOUND=1
      fi

      # z-index > 100 without comment
      if [[ "$line" =~ z-index:[[:space:]]*[0-9] ]] && [[ ! "$line" =~ /[/*] ]]; then
        local zval
        zval=$(echo "$line" | sed -n 's/.*z-index:[[:space:]]*\([0-9]*\).*/\1/p')
        if [[ -n "$zval" && "$zval" -gt 100 ]]; then
          echo "${f}:${line_num}:warning:stylelint:z-index > 100 without explanatory comment"
        fi
      fi
    done < "$f"
  done
}

# --- Accessibility checks on JSX/TSX files ---
run_axe_lint() {
  if [[ ${#JSX_FILES[@]} -eq 0 ]]; then
    return
  fi

  for f in "${JSX_FILES[@]}"; do
    [[ -f "$f" ]] || continue

    local line_num=0
    while IFS= read -r line; do
      line_num=$((line_num + 1))

      # Missing alt on img
      if [[ "$line" =~ \<img[[:space:]] ]] && [[ ! "$line" =~ alt[[:space:]]*= ]]; then
        echo "${f}:${line_num}:error:axe:img element missing alt attribute"
        ERRORS_FOUND=1
      fi

      # Self-closing interactive elements without aria-label
      if [[ "$line" =~ \<(button|a)[[:space:]][^\>]*/\> ]]; then
        if [[ ! "$line" =~ (aria-label|aria-labelledby|title)[[:space:]]*= ]]; then
          echo "${f}:${line_num}:warning:axe:Self-closing interactive element missing aria-label"
        fi
      fi

      # Empty ARIA attribute values
      if [[ "$line" =~ aria-[a-z]+=\"\" ]]; then
        echo "${f}:${line_num}:error:axe:Empty ARIA attribute value"
        ERRORS_FOUND=1
      fi
    done < "$f"
  done
}

# --- Token validation from DESIGN.md ---
run_token_lint() {
  if [[ -z "$DESIGN_FILE" || ! -f "$DESIGN_FILE" ]]; then
    return
  fi

  # Extract color tokens from YAML frontmatter
  local in_frontmatter=0
  local tokens=()
  while IFS= read -r line; do
    if [[ "$line" == "---" ]]; then
      if [[ $in_frontmatter -eq 1 ]]; then
        break
      fi
      in_frontmatter=1
      continue
    fi
    if [[ $in_frontmatter -eq 1 ]] && [[ "$line" =~ \#[0-9a-fA-F]{3,8} ]]; then
      local color="${BASH_REMATCH[0]}"
      tokens+=("$color")
    fi
  done < "$DESIGN_FILE"

  [[ ${#tokens[@]} -gt 0 ]] || return

  # Check CSS files for colors not in token list
  for f in "${CSS_FILES[@]}"; do
    [[ -f "$f" ]] || continue
    local line_num=0
    while IFS= read -r line; do
      line_num=$((line_num + 1))
      # Extract all hex colors from line
      local remaining="$line"
      while [[ "$remaining" =~ \#([0-9a-fA-F]{3,8}) ]]; do
        local color="#${BASH_REMATCH[1]}"
        local is_token=0
        for token in "${tokens[@]}"; do
          if [[ "${color,,}" == "${token,,}" ]]; then
            is_token=1
            break
          fi
        done
        if [[ $is_token -eq 0 ]]; then
          echo "${f}:${line_num}:error:token-lint:Color ${color} not in design tokens"
          ERRORS_FOUND=1
        fi
        # Remove matched portion to find next color
        remaining="${remaining#*"${BASH_REMATCH[0]}"}"
      done
    done < "$f"
  done
}

# Execute all checks
run_stylelint
run_axe_lint
run_token_lint

exit $ERRORS_FOUND
