#!/usr/bin/env bash
# Compares the colors a site renders at a git ref (before the migration) with
# the colors of its current build. Builds the old ref in a temporary directory
# (git archive, not a worktree: the repository is not touched), then runs
# color_audit.py on the two stylesheets.
#   usage: color_audit.sh SITE REF THEME      REF is a commit or auto; THEME is light or dark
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
SITE_NAME="${1:-}"
REF="${2:-}"
THEME="${3:-}"
if [ -z "$SITE_NAME" ] || [ -z "$REF" ] || [ -z "$THEME" ]; then
  echo "usage: color_audit.sh SITE REF THEME"
  exit 2
fi
SITE="$HOME/Documents/Scripts/$SITE_NAME"
TOOLKIT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
WORK="$TOOLKIT_ROOT/logs/color_audit/$SITE_NAME"

[ -d "$SITE/.git" ] || { echo "ABORT: $SITE is not a git repo"; exit 1; }
[ -d "$SITE/node_modules" ] || { echo "ABORT: $SITE has no node_modules"; exit 1; }
cd "$SITE" || exit 1
if [ "$REF" = "auto" ]; then
  # The commit that added _themes.scss is the migration; its parent is the
  # original. A migration that is not committed yet leaves HEAD as the original.
  ADDED="$(git log --diff-filter=A --format=%H -- src/styles/utilities/_themes.scss | tail -n 1)"
  if [ -n "$ADDED" ]; then REF="${ADDED}^"; else REF="HEAD"; fi
  echo "original ref: $REF"
fi
git rev-parse --verify --quiet "$REF^{commit}" > /dev/null || { echo "ABORT: $REF is not a commit"; exit 1; }

# The sites' build plugins (404 fallback, route pages) read dist/ relative to
# the project, so each tree is built in its own directory with the default
# output folder.
case "$WORK" in "$TOOLKIT_ROOT"/logs/color_audit/?*) rm -rf -- "$WORK" ;; *) echo "ABORT: unexpected work dir $WORK"; exit 1 ;; esac
mkdir -p -- "$WORK/old" "$WORK/new"
git archive "$REF" | tar -x -C "$WORK/old"
tar -C "$SITE" --exclude=./node_modules --exclude=./dist --exclude=./.git -cf - . | tar -x -C "$WORK/new"
ln -sfn "$SITE/node_modules" "$WORK/old/node_modules"
ln -sfn "$SITE/node_modules" "$WORK/new/node_modules"

# An original that is committed static output (no vite.config, a compiled app/css/main.css)
# is served as it is: its files are copied to old/dist, where the layout audit looks.
STATIC_OLD=0
if ! ls "$WORK"/old/vite.config.* > /dev/null 2>&1 && [ -f "$WORK/old/app/css/main.css" ] && [ -f "$WORK/old/index.html" ]; then
  STATIC_OLD=1
fi
if [ "$STATIC_OLD" = 1 ]; then
  echo "== original ($REF) is committed static output; copying it to old/dist"
  mkdir -p -- "$WORK/old/dist"
  for item in index.html 404.html contact app favicon.ico CNAME; do
    [ -e "$WORK/old/$item" ] && cp -R "$WORK/old/$item" "$WORK/old/dist/$item"
  done
else
echo "== build the original ($REF)"
(cd "$WORK/old" && npx vite build > "$WORK/old_build.log" 2>&1) \
  || { echo "ABORT: the original did not build; last lines of $WORK/old_build.log:"; tail -n 15 "$WORK/old_build.log"; exit 1; }
fi

echo "== build the current site"
(cd "$WORK/new" && npx vite build > "$WORK/new_build.log" 2>&1) \
  || { echo "ABORT: the current site did not build; last lines of $WORK/new_build.log:"; tail -n 15 "$WORK/new_build.log"; exit 1; }

if [ "$STATIC_OLD" = 1 ]; then
  # Rules of the owl carousel (its vendor stylesheet and the site's overrides of it) are
  # left out: the new site does not carry the carousel.
  python3 -I - "$WORK/old/app/css/main.css" "$WORK/old.css" <<'PYEOF'
import sys
src = open(sys.argv[1], encoding="utf-8").read()
blocks, depth, start = [], 0, 0
for i, ch in enumerate(src):
    if ch == "{":
        depth += 1
    elif ch == "}":
        depth -= 1
        if depth == 0:
            blocks.append(src[start:i + 1])
            start = i + 1
kept = [b for b in blocks if ".owl-" not in b.split("{", 1)[0] and not b.split("{", 1)[0].strip().endswith("keyframes fadeOut")]
print(f"old css: {len(blocks)} rules, {len(blocks) - len(kept)} owl rules left out", file=sys.stderr)
open(sys.argv[2], "w", encoding="utf-8").write("".join(kept))
PYEOF
else
  cat "$WORK"/old/dist/assets/*.css > "$WORK/old.css"
fi
cat "$WORK"/new/dist/assets/*.css > "$WORK/new.css"

echo "== color audit ($SITE_NAME, default theme $THEME)"
python3 -I "$SCRIPT_DIR/color_audit.py" "$WORK/old.css" "$WORK/new.css" "$THEME" \
  "$SITE/docs/style_profile_${SITE_NAME//[-.]/_}.md" "$WORK/old" | tee "$WORK/report.txt"
rc=${PIPESTATUS[0]}
echo "report: $WORK/report.txt"
exit "$rc"
