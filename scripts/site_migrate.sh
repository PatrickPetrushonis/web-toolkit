#!/usr/bin/env bash
# Usage: site_migrate.sh SITE PHASE
#   apply   site.sh update --apply --allow-dirty, then npm install
#   deps    remove dependencies.sass (kept in devDependencies by the profile), then npm install
#   clean   git rm -f the pre-migration files listed for SITE, modified or not (stages the deletions only)
#   fixaudit  npm audit fix (lockfile only, no --force), then npm audit and the diff stat
#   audit   color audit: the colors of the build at the pre-migration commit against the current build
#   layout  layout and type audit (layout_audit.py) of the builds the audit phase leaves in logs/color_audit/SITE
#   verify  stale references, style checker, lint, npm audit (high and up), build, built-CSS scan, color audit, layout audit
# Output goes to the terminal and to logs/migrate/SITE_PHASE.log under the toolkit root. No commits, no pushes.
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

# The sibling scripts (color_audit.sh, color_audit.py, layout_audit.py) are found next to this file.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Python with the playwright package and its Chromium (layout phase); created once, outside every repository.
LAYOUT_PY="${LAYOUT_PY:-$HOME/.venvs/layout_audit/bin/python}"

SITE="${1:-}"
PHASE="${2:-}"
ROOT="$HOME/Documents/Scripts"
TOOLKIT="$ROOT/web-toolkit"
DIR="$ROOT/$SITE"
LOG="$TOOLKIT/logs/migrate/${SITE}_${PHASE}.log"

# Prints the usage line to standard error and exits with status 2.
usage() {
  echo "Usage: $0 SITE {apply|deps|clean|fixaudit|audit|layout|verify}" >&2
  exit 2
}

[ -n "$SITE" ] || usage
case "$PHASE" in apply | deps | clean | fixaudit | audit | layout | verify) ;; *) usage ;; esac
[ -d "$DIR/.git" ] || { echo "ABORT: $DIR is not a git repo" >&2; exit 1; }

# Updates the site from its profile with site.sh update --apply, then runs npm install.
phase_apply() {
  "$TOOLKIT/scripts/site.sh" update "$SITE" --apply --allow-dirty || return 1
  (cd "$DIR" && npm install) || return 1
}

# Removes dependencies.sass from package.json (devDependencies.sass must exist), then runs npm
# install.
phase_deps() {
  cd "$DIR" || return 1
  node -e '
const fs = require("fs");
const p = JSON.parse(fs.readFileSync("package.json", "utf8"));
const dev = p.devDependencies || {};
const dep = p.dependencies || {};
if (!dev.sass) { console.error("ABORT: devDependencies.sass missing"); process.exit(1); }
if (!dep.sass) { console.log("dependencies.sass already absent"); process.exit(0); }
delete dep.sass;
fs.writeFileSync("package.json", JSON.stringify(p, null, 2) + "\n");
console.log("removed dependencies.sass");
' || return 1
  npm install || return 1
  git diff --stat -- package.json package-lock.json
}

# Cleans the legacy paths listed for SITE; aborts when src/main.tsx is missing.
phase_clean() {
  cd "$DIR" || return 1
  [ -f src/main.tsx ] || { echo "ABORT: src/main.tsx missing"; return 1; }
  local paths=()
  case "$SITE" in
    eidetus | petlia)
      paths=(
        src/components/Layout
        src/styles/components/_layout.scss
        src/styles/components/_main.scss
        src/styles/pages
        src/index.tsx
        src/index.css
        src/utils/layout.ts
      )
      ;;
    alumni)
      paths=(src/styles/globals/_main.scss)
      ;;
    nine-lives-ikigai)
      paths=(
        src/index.tsx
        src/index.css
        src/utils/layout.ts
      )
      ;;
    play-eidetus)
      paths=(
        src/hooks/useHeaderScroll.ts
        src/styles/globals
        src/styles/overrides
        src/styles/pages
        src/styles/utilities/_animations.scss
        src/styles/utilities/_settings.scss
        src/styles/components/_banners.scss
        src/styles/components/_grid.scss
        src/styles/components/_lists.scss
      )
      ;;
    expletive-studios)
      # The gulp + nunjucks sources and the committed static output. index.html and
      # package.json are not listed: the React tree replaced them in place.
      paths=(
        dev
        data.json
        gulpfile.js
        readme.md
        app/css
        app/js
        contact
        404.html
      )
      ;;
    *)
      echo "ABORT: no removal list for $SITE"
      return 1
      ;;
  esac
  local p
  for p in "${paths[@]}"; do
    if git ls-files --error-unmatch -- "$p" > /dev/null 2>&1; then
      git rm -r -q -f -- "$p" && echo "removed $p"
    else
      echo "skip (not tracked): $p"
    fi
  done
  git status --short
}

# Runs npm audit fix, then npm audit; returns the audit's status.
phase_fixaudit() {
  cd "$DIR" || return 1
  npm audit fix || return 1
  local rc=0
  npm audit || rc=$?
  git diff --stat -- package.json package-lock.json
  return "$rc"
}

# The theme each site rendered before the migration; the color audit resolves
# the new stylesheet for it (guide 3.6.5). A site missing here is Unknown.
original_theme() {
  case "$SITE" in
    play-eidetus | nine-lives-ikigai | eidetus | expletive-studios) echo dark ;;
    petlia | alumni | pat.wil.pet) echo light ;;
    *) echo "" ;;
  esac
}

# The commit that holds the original, or auto (the parent of the commit that added
# _themes.scss). A site whose _themes.scss existed from its first commit names it.
original_ref() {
  case "$SITE" in
    pat.wil.pet) echo 7cac6d9 ;;
    *) echo auto ;;
  esac
}

# Runs the color audit against the site's original ref and theme; fails when the theme is unknown.
phase_audit() {
  local theme ref
  theme="$(original_theme)"
  ref="$(original_ref)"
  if [ -z "$theme" ]; then
    echo "Unknown: the original theme of $SITE; add it to original_theme() in site_migrate.sh"
    return 1
  fi
  if [ ! -f "$SCRIPT_DIR/color_audit.sh" ] || [ ! -f "$SCRIPT_DIR/color_audit.py" ]; then
    echo "ABORT: color_audit.sh or color_audit.py missing from $SCRIPT_DIR"
    return 1
  fi
  [ "$ref" = auto ] || echo "original ref: $ref"
  bash "$SCRIPT_DIR/color_audit.sh" "$SITE" "$ref" "$theme"
}

# Layout and type audit of the original and current builds that phase_audit left in logs/color_audit/SITE.
# Returns layout_audit.py's status: 0 no unlisted difference, 1 a difference or a missing precondition.
phase_layout() {
  local work="$TOOLKIT/logs/color_audit/$SITE" prof="$DIR/docs/style_profile_${SITE//[-.]/_}.md"
  if [ ! -f "$work/old/dist/index.html" ] || [ ! -f "$work/new/dist/index.html" ]; then
    echo "ABORT: $work holds no builds; run the audit phase first"
    return 1
  fi
  [ -f "$SCRIPT_DIR/layout_audit.py" ] || { echo "ABORT: layout_audit.py missing from $SCRIPT_DIR"; return 1; }
  [ -x "$LAYOUT_PY" ] || {
    echo "ABORT: $LAYOUT_PY missing; create it with: python3 -m venv ~/.venvs/layout_audit && ~/.venvs/layout_audit/bin/pip install playwright && ~/.venvs/layout_audit/bin/playwright install chromium"
    return 1
  }
  "$LAYOUT_PY" -I "$SCRIPT_DIR/layout_audit.py" "$work/old" "$work/new" "$prof"
}

# Runs the verification gate, starting with the stale-reference scan; returns 1 when any step fails.
phase_verify() {
  cd "$DIR" || return 1
  local fail=0 prof

  echo "== stale references"
  local stale='pageRef|useFooterPadding|smoothScrollTo|useHashNavigation|useSlimHeader|useScrollVisibility|index\.css|index\.tsx'
  # nine-lives-ikigai keeps its own scroll utilities
  [ "$SITE" = nine-lives-ikigai ] && stale='pageRef|useFooterPadding|useLayoutStyles|index\.css|index\.tsx'
  # play-eidetus never had the other sites' scroll hooks
  [ "$SITE" = play-eidetus ] && stale='useHeaderScroll|viewportWidth|MOBILE_BREAKPOINT|index\.css|index\.tsx'
  # expletive-studios: the sources it came from
  [ "$SITE" = expletive-studios ] && stale='jQuery|gulp|nunjucks|index\.css|index\.tsx'
  if grep -rnE "$stale" src index.html; then
    echo "FOUND (review)"
    fail=1
  else
    echo "none"
  fi

  echo "== style checker"
  prof="docs/style_profile_${SITE//[-.]/_}.md"
  if [ -f "$prof" ]; then
    python3 -I scripts/check_styles.py --profile "$prof" || fail=1
  else
    echo "SKIP: $prof missing"
    fail=1
  fi

  echo "== lint"
  npm run lint || fail=1

  echo "== audit (high and up)"
  npm audit --audit-level=high || fail=1

  echo "== build"
  npm run build || fail=1

  echo "== built CSS scan"
  if ls dist/assets/*.css > /dev/null 2>&1; then
    if grep -nE 'color\(|theme\(|grid-basis\(' dist/assets/*.css; then
      echo "FOUND uncompiled helper calls"
      fail=1
    else
      echo "none"
    fi
  else
    echo "no built CSS"
    fail=1
  fi

  echo "== color audit"
  phase_audit || fail=1

  echo "== layout audit"
  phase_layout || fail=1

  echo "== result: $([ "$fail" -eq 0 ] && echo PASS || echo FAIL)"
  return "$fail"
}

mkdir -p -- "$TOOLKIT/logs/migrate" || exit 1
{ "phase_$PHASE"; } 2>&1 | tee "$LOG"
rc=${PIPESTATUS[0]}
echo "log: $LOG (rc=$rc)"
exit "$rc"
