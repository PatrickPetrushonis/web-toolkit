#!/usr/bin/env bash
# layout_review.sh SITE gather|verify [ORIGINAL_REF]
#
# gather  One read-only data round for a site's differences from its original
#         build. Writes logs/layout_review/SITE_gather.txt.
#         Needs a prior `bash site_migrate.sh SITE verify` (its log and
#         layout report are the input). Changes nothing.
# verify  Runs the site_migrate.sh verify gate, then prints what is left and, per residual
#         group, a DIAGNOSIS: the box change in words, the markup and the rules behind it.
#         Writes logs/layout_review/SITE_verify.txt.
#
#         LAYOUT_AUDIT_TOLERANCE=0 bash layout_review.sh SITE verify  shows the differences of up to
#         2px that the audit ignores by default (layout_audit.py reads the variable).
#         LAYOUT_AUDIT_PROBE='sel;sel' adds computed width, padding and margin of the first match of
#         each selector, in both builds, under PROBES (layout_audit.py reads the variable).
#
# accept  Writes the layout differences that remain at the default tolerance into the profile's
#         `## 0.18 Layout audit exceptions` table, one row per item and property with its width range
#         and the given reason, then runs the gate again. Only box and scrollHeight differences are
#         accepted (type differences and MISSING elements are refused unless a 5th argument `force`).
#         bash layout_review.sh SITE accept "REASON" [force]. This is the only mode that writes.
#
# grep    Every scss declaration (original and current) whose selector path or property
#         matches REGEX, and every tsx line that matches it. Writes
#         logs/layout_review/SITE_grep.txt and prints it.
#
# diff    The original ref against the working tree for the given paths
#         (git diff -U0), uncapped. Writes logs/layout_review/SITE_diff.txt and prints it.
#
# ORIGINAL_REF defaults to the `original ref:` line in logs/migrate/SITE_verify.log.

# No -e: runs every check and reports each; see summary.
set -uo pipefail

if (( BASH_VERSINFO[0] < 4 )); then
  echo "ERROR: bash 4.0+ required (current: $BASH_VERSION)" >&2
  exit 1
fi
if [[ $EUID -eq 0 ]]; then
  echo "ERROR: do not run this with sudo, it creates files a normal user needs to own." >&2
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

SITE="${1:-}"
MODE="${2:-}"
REGEX=""
REF_ARG="${3:-}"
REASON=""
FORCE=""
if [ "$MODE" = accept ]; then
  REASON="${3:-}"
  FORCE="${4:-}"
  REF_ARG=""
fi
if [ "$MODE" = grep ]; then
  REGEX="${3:-}"
  REF_ARG="${4:-}"
fi
if [ "$MODE" = diff ]; then
  REF_ARG=""
fi

if [ -z "$SITE" ] || { [ "$MODE" != gather ] && [ "$MODE" != verify ] && [ "$MODE" != grep ] && [ "$MODE" != diff ] && [ "$MODE" != accept ]; } \
   || { [ "$MODE" = grep ] && [ -z "$REGEX" ]; } || { [ "$MODE" = diff ] && [ -z "${3:-}" ]; } \
   || { [ "$MODE" = accept ] && [ -z "$REASON" ]; }; then
  echo "usage: bash layout_review.sh SITE gather|verify [ORIGINAL_REF]"
  echo "       bash layout_review.sh SITE grep REGEX [ORIGINAL_REF]"
  echo "       bash layout_review.sh SITE diff PATH [PATH...]"
  echo "       bash layout_review.sh SITE accept \"REASON\" [force]"
  exit 2
fi

ROOT="${SITES_ROOT:-$HOME/Documents/Scripts}"
REPO="$ROOT/$SITE"
TOOLKIT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
AUDIT="$TOOLKIT_ROOT/logs/color_audit/$SITE"
LOG="$TOOLKIT_ROOT/logs/migrate/${SITE}_verify.log"
REPORT="$AUDIT/layout_report.txt"
OUT="$TOOLKIT_ROOT/logs/layout_review/${SITE}_${MODE}.txt"
mkdir -p -- "$TOOLKIT_ROOT/logs/layout_review" || exit 1

if [ ! -d "$REPO/.git" ]; then
  echo "no git repo at $REPO"
  exit 2
fi

REF="$REF_ARG"
if [ -z "$REF" ] && [ -f "$LOG" ]; then
  REF="$(grep -m1 '^original ref:' "$LOG" | sed 's/^original ref: *//' || true)"
fi
if [ -z "$REF" ]; then
  echo "original ref not found in $LOG; pass it as the third argument"
  exit 2
fi
if ! git -C "$REPO" rev-parse --verify -q "${REF}^{commit}" >/dev/null; then
  echo "ref $REF is not a commit in $REPO"
  exit 2
fi

PYF="${SCRIPT_DIR}/layout_review_helper.py"
[ -f "$PYF" ] || { echo "ERROR: $PYF is missing"; exit 1; }

# Runs the embedded Python helper with the arguments given.
py() { python3 -I "$PYF" "$@"; }
# Prints $1 as a section heading.
sec() { printf '\n===== %s =====\n' "$1"; }
# Runs git in the site repository.
g() { git -C "$REPO" "$@"; }

WIDTHS=""
[ -f "$LOG" ] && WIDTHS="$(grep -m1 '^widths:' "$LOG" | sed 's/^widths: *//' || true)"

PROFILE="$(ls "$REPO"/docs/style_profile_*.md 2>/dev/null | head -1)"

# Prints the review gather: git state, gate result, layout digest, diagnosis, missing and added
# elements, rules, source diff and file trees.
gather() {
  sec "META"
  echo "site: $SITE"
  echo "repo: $REPO"
  echo "original ref: $REF"
  echo "audit widths: ${WIDTHS:-unknown (no widths line in $LOG)}"
  echo "profile: ${PROFILE:-none}"
  echo "-- git log"
  g log --oneline -5
  echo "-- git status --short"
  g status --short
  [ -f "$LOG" ] || echo "WARNING: $LOG missing; run: bash $SCRIPT_DIR/site_migrate.sh $SITE verify"
  [ -f "$REPORT" ] || echo "WARNING: $REPORT missing; the layout digest below is empty"

  sec "GATE RESULT (from $LOG)"
  [ -f "$LOG" ] && grep -E '^(== result|[0-9]+ error|WARN|ERROR|CHANGED|MISSING|[0-9]+ changed|changed [0-9]+)' "$LOG" | grep -vE '^(CHANGED|MISSING) +/@' | head -40

  sec "LAYOUT DIGEST (groups of the same change across items and widths)"
  py digest "$REPORT" 400

  sec "DIAGNOSIS (per residual group: what changed, the markup, the rules behind it)"
  py diagnose "$REPO" "$REF" "$REPORT"

  sec "MISSING AND ADDED ELEMENTS: where their text is in the original and the current source"
  py texts "$REPO" "$REF" "$REPORT"

  sec "BREAKPOINTS, TOKENS AND RULES (original and current)"
  py rules "$REPO" "$REF" "$REPORT" "$WIDTHS"

  sec "POSITIONED AND HEADER RULES (behind #fixed-top, #header and #wrap)"
  py positioned "$REPO" "$REF" "$WIDTHS"

  sec "MARKUP AND SCRIPT DIFF (original ref against the working tree, src/*.tsx and src/*.ts)"
  g diff --stat "$REF" -- 'src/*.tsx' 'src/*.ts' | tail -n 60
  for f in $(g diff --name-only "$REF" -- 'src/*.tsx' 'src/*.ts'); do
    echo "--- $f"
    g diff --no-color -U0 "$REF" -- "$f" | head -n 120
  done

  sec "FILE TREES"
  echo "-- original src"
  g ls-tree -r --name-only "$REF" -- src
  echo "-- current src"
  (cd "$REPO" && find src -type f | sort)

  sec "PROFILE HEADINGS"
  if [ -n "$PROFILE" ]; then
    grep -n '^## ' "$PROFILE"
    echo "-- layout sections in this profile"
    awk '/^## 0\.18 Layout audit/{p=1; print; next} /^## /{p=0} p' "$PROFILE"
  fi
  REFPROFILE="$(grep -l '^## 0.18 Layout audit exceptions' "$ROOT"/*/docs/style_profile_*.md 2>/dev/null | grep -v "/$SITE/" | head -1 || true)"
  if [ -n "$REFPROFILE" ]; then
    echo "-- format reference: $REFPROFILE"
    awk '/^## 0\.18 Layout audit/{p=1; print; next} /^## /{p=0} p' "$REFPROFILE"
  fi

  sec "SCREEN TOKENS ACROSS THE SITES"
  grep -rnE '^\$[a-z-]*screen:' "$ROOT"/*/src/styles/utilities/_variables.scss 2>/dev/null

  sec "TOOLS"
  sha256sum "$SCRIPT_DIR/layout_audit.py" "$SCRIPT_DIR/site_migrate.sh" "$SCRIPT_DIR/layout_review.sh" 2>/dev/null
  echo "-- extra widths in site_migrate.sh"
  grep -nE 'extra-widths|EXTRA_WIDTHS' "$SCRIPT_DIR/site_migrate.sh" 2>/dev/null
}

# Runs site_migrate.sh SITE verify and prints the gate result and what is left in the layout report.
verify() {
  VOUT="$TOOLKIT_ROOT/logs/layout_review/${SITE}_verify.out"
  bash "$SCRIPT_DIR/site_migrate.sh" "$SITE" verify > "$VOUT" 2>&1
  RC=$?
  sec "GATE"
  echo "site_migrate.sh exit code: $RC"
  grep -E '^(== result|[0-9]+ error|WARN|ERROR|[0-9]+ changed|changed [0-9]+|log:)' "$VOUT" | head -40
  sec "WHAT IS LEFT IN THE LAYOUT REPORT"
  py digest "$REPORT" 80
  if grep -q '^PROBE' "$REPORT" 2>/dev/null; then
    sec "PROBES (values that differ, old build -> new build; set LAYOUT_AUDIT_PROBE='selector;selector')"
    py probes "$REPORT"
  fi
  sec "DIAGNOSIS (per residual group: what changed, the markup, the rules behind it)"
  py diagnose "$REPO" "$REF" "$REPORT"
  sec "MISSING AND ADDED ELEMENTS"
  py texts "$REPO" "$REF" "$REPORT"
  if grep -qE '^(CHANGED|MISSING) +[^ ]+ +#(fixed-top|header|wrap)' "$REPORT" 2>/dev/null; then
    sec "POSITIONED AND HEADER RULES (a #fixed-top, #header or #wrap row is left)"
    py positioned "$REPO" "$REF" "$WIDTHS"
  fi
  sec "WORKING TREE"
  g status --short
  g diff --stat
}

# Runs the gate, records the remaining differences in the style profile with REASON, runs the gate
# again and prints both results; returns the accept step's status when it fails.
accept() {
  [ -n "$PROFILE" ] || { echo "no docs/style_profile_*.md in $REPO"; return 2; }
  VOUT="$TOOLKIT_ROOT/logs/layout_review/${SITE}_accept.out"
  env -u LAYOUT_AUDIT_TOLERANCE -u LAYOUT_AUDIT_PROBE bash "$SCRIPT_DIR/site_migrate.sh" "$SITE" verify > "$VOUT" 2>&1
  sec "BEFORE (default tolerance)"
  grep -E '^(== result|[0-9]+ error|ERROR|[0-9]+ changed|changed [0-9]+)' "$VOUT" | head -20
  sec "ACCEPT"
  py accept "$REPO" "$PROFILE" "$REPORT" "$REASON" $FORCE
  ACC=$?
  [ "$ACC" -eq 0 ] || return "$ACC"
  env -u LAYOUT_AUDIT_TOLERANCE -u LAYOUT_AUDIT_PROBE bash "$SCRIPT_DIR/site_migrate.sh" "$SITE" verify > "$VOUT" 2>&1
  RC=$?
  sec "AFTER"
  echo "site_migrate.sh exit code: $RC"
  grep -E '^(== result|[0-9]+ error|WARN|ERROR|[0-9]+ changed|changed [0-9]+|log:)' "$VOUT" | head -40
  sec "WORKING TREE"
  g status --short
}

if [ "$MODE" = diff ]; then
  { sec "DIFF original ref $REF against the working tree: ${*:3}"; g diff --no-color -U0 "$REF" -- "${@:3}"; } 2>&1 | tee "$OUT"
  echo
  echo "wrote $OUT"
elif [ "$MODE" = accept ]; then
  accept 2>&1 | tee "$OUT"
  echo
  echo "wrote $OUT"
elif [ "$MODE" = grep ]; then
  { sec "GREP /$REGEX/ (original ref $REF)"; py grep "$REPO" "$REF" "$REGEX"; } 2>&1 | tee "$OUT"
  echo
  echo "wrote $OUT"
elif [ "$MODE" = gather ]; then
  gather > "$OUT" 2>&1
  echo "wrote $OUT ($(wc -l < "$OUT") lines)"
else
  verify 2>&1 | tee "$OUT"
  echo
  echo "wrote $OUT"
fi
