#!/usr/bin/env bash
# Moves a site-specific value into a library token, so the profile file is
# identical in every site that carries it and the site keeps its own value
# through one line of configuration.
#
# Candidate grid-wide-screen:
#   base/_grid.scss gets $wide-screen, default $medium-screen (the value every
#   site but one uses). A site that starts .flex__wide--N at another width
#   passes it where its main.scss loads the grid.
#
# Usage: shared_apply.sh [--apply] [--sass PATH]
#   (no flag)    dry run: prints the planned edits, compiles every themed
#                site's stylesheet before and after, writes only the log.
#   --apply      writes the edits when every site compiles to identical CSS and
#                every target file is committed and unmodified.
#   --sass PATH  the sass executable for every site; the default is each
#                site's node_modules/.bin/sass.
# Exit status: 0 when the run succeeds or the change is already in place;
# 1 on a refusal or error.
set -euo pipefail

if (( BASH_VERSINFO[0] < 4 )); then
    echo "ERROR: bash 4.0+ required (current: ${BASH_VERSION})" >&2
    exit 1
fi

die() { echo "ERROR: $*" >&2; exit 1; }
require() { command -v "$1" &>/dev/null || die "'$1' not found on PATH"; }
for tool in git python3 flock sha256sum mktemp cp mv mkdir cmp diff tee cut dirname basename grep; do
    require "$tool"
done
[[ $EUID -ne 0 ]] || die "do not run this with sudo, it writes files a normal user must own"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# config.sh expects SCRIPTS_DIR and defines TOOLKIT_ROOT, MASTER_CONFIG,
# PROJECTS_DIR, PROJECTS and PROJECT_PROFILE.
SCRIPTS_DIR="$SCRIPT_DIR"
# shellcheck source=config.sh
source "${SCRIPT_DIR}/config.sh"

LOG_DIR="${TOOLKIT_ROOT}/logs/shared"
LOG_FILE="${LOG_DIR}/shared_apply.log"
PROFILE_NAME="vite-react-themed"
GRID_REL="src/styles/base/_grid.scss"
MAIN_REL="src/styles/main.scss"
PROFILE_GRID="${MASTER_CONFIG}/profiles/${PROFILE_NAME}/${GRID_REL}"

# Sites that start .flex__wide--N above $medium-screen, each with the breakpoint
# variable (from its own utilities) that the grid takes.
declare -A WIDE_SCREEN_OVERRIDE=(
    [pat.wil.pet]='$large-screen'
)

DRY_RUN=1
SASS_BIN=""
SCRATCH=""
COMPILE_ERR=""
EDIT_BAD_ANCHOR=""
SITES_EQUAL=0
SITES_DIFFER=0
SITES_NO_SASS=0
SITES_COMPILE_FAILED=0
SITES_SKIPPED=0
EDIT_FAILURES=0
UNCOMMITTED_TARGETS=0

usage() { sed -n '/^# Usage:/,/^# 1 on a refusal/s/^# \{0,1\}//p' "${BASH_SOURCE[0]}"; }

while (( $# > 0 )); do
    case "$1" in
        --apply) DRY_RUN=0; shift ;;
        --sass)
            (( $# >= 2 )) || die "--sass needs a path"
            SASS_BIN="$2"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; die "unknown argument: $1" ;;
    esac
done

# Prints file $1 with the one occurrence of text $2 replaced by $3. Returns 1
# when $2 does not occur exactly once. The output goes through a redirect, never
# a command substitution, which would drop the final newline.
replaced_content() {
    python3 -I -c '
import sys
path, old, new = sys.argv[1:4]
text = open(path, encoding="utf-8").read()
if text.count(old) != 1:
    sys.exit(1)
sys.stdout.write(text.replace(old, new))
' "$1" "$2" "$3"
}

# Copies file $1 to $2, then replaces each old text with its new text, the pairs
# being the remaining arguments. Returns 1 and sets EDIT_BAD_ANCHOR to the first
# old text that does not occur exactly once in the file.
apply_edits() {
    local src="$1" dest="$2" old new
    shift 2
    EDIT_BAD_ANCHOR=""
    cp -- "$src" "$dest"
    while (( $# >= 2 )); do
        old="$1"; new="$2"
        shift 2
        if ! replaced_content "$dest" "$old" "$new" > "${dest}.next"; then
            EDIT_BAD_ANCHOR="$old"
            return 1
        fi
        mv -- "${dest}.next" "$dest"
    done
}

# Returns 0 when file $1 is tracked by git and has no uncommitted change.
committed_clean() {
    local dir name
    dir="$(dirname -- "$1")"
    name="$(basename -- "$1")"
    git -C "$dir" ls-files --error-unmatch -- "$name" &>/dev/null || return 1
    [[ -z "$(git -C "$dir" status --porcelain -- "$name")" ]]
}

# Compiles stylesheet $3 into $4 with executable $1, adding load path $2 when
# that directory exists. Sets COMPILE_ERR to the compiler's output and returns
# the compiler's status.
compile_css() {
    local bin="$1" load_path="$2" entry="$3" out="$4" rc=0
    local args=(--no-source-map --quiet)
    if [[ -d "$load_path" ]]; then
        args+=("--load-path=${load_path}")
    fi
    COMPILE_ERR=""
    COMPILE_ERR="$("$bin" "${args[@]}" "$entry" "$out" 2>&1)" || rc=$?
    return "$rc"
}

# Lists the sites that carry the profile, in config order.
themed_sites() {
    local site
    for site in "${PROJECTS[@]}"; do
        [[ "${PROJECT_PROFILE[$site]:-}" == "$PROFILE_NAME" ]] && echo "$site"
    done
    return 0
}

# Builds the new profile grid and each override site's new main.scss under
# SCRATCH. Counts an anchor that does not occur exactly once as an edit failure.
build_edits() {
    local site var
    local grid_old_use="@use '../utilities' as *;"
    local grid_new_use="${grid_old_use}

// The width from which .flex__wide--N columns start. A site that starts them
// elsewhere passes its own width where it loads this file:
// @use 'base/grid' with (\$wide-screen: util.\$large-screen);
\$wide-screen: \$medium-screen !default;"
    if ! apply_edits "$PROFILE_GRID" "${SCRATCH}/profile_grid.scss" \
        "$grid_old_use" "$grid_new_use" \
        '// Columns from $medium-screen up. Emitted after the large set so a' \
        '// Columns from $wide-screen up. Emitted after the large set so a' \
        '    @include breakpoint($medium-screen) {' \
        '    @include breakpoint($wide-screen) {'; then
        echo "FAIL  ${PROFILE_GRID}: anchor not found exactly once: ${EDIT_BAD_ANCHOR}"
        EDIT_FAILURES=$(( EDIT_FAILURES + 1 ))
    fi
    while IFS= read -r site; do
        var="${WIDE_SCREEN_OVERRIDE[$site]:-}"
        [[ -n "$var" && -f "${PROJECTS_DIR}/${site}/${MAIN_REL}" ]] || continue
        if ! apply_edits "${PROJECTS_DIR}/${site}/${MAIN_REL}" "${SCRATCH}/main.${site}.scss" \
            "@use 'utilities/themes';" \
            "@use 'utilities' as util;
@use 'utilities/themes';" \
            "@use 'base/grid';" \
            "@use 'base/grid' with (\$wide-screen: util.${var});"; then
            echo "FAIL  ${site}/${MAIN_REL}: anchor not found exactly once: ${EDIT_BAD_ANCHOR}"
            EDIT_FAILURES=$(( EDIT_FAILURES + 1 ))
        fi
    done < <(themed_sites)
}

# Compiles the stylesheet of site $1 as it is and with the planned edits, and
# counts the result: equal, different, no sass, compile failed or skipped.
check_site() {
    local site="$1" dir bin before after rc=0
    dir="${PROJECTS_DIR}/${site}"
    if [[ ! -f "${dir}/${MAIN_REL}" || ! -f "${dir}/${GRID_REL}" ]]; then
        echo "SKIP  ${site}: no ${MAIN_REL} or ${GRID_REL}"
        SITES_SKIPPED=$(( SITES_SKIPPED + 1 ))
        return 0
    fi
    bin="${SASS_BIN:-${dir}/node_modules/.bin/sass}"
    if [[ ! -x "$bin" ]]; then
        echo "FAIL  ${site}: sass not executable: ${bin}"
        SITES_NO_SASS=$(( SITES_NO_SASS + 1 ))
        return 0
    fi
    before="${SCRATCH}/before/${site}"
    after="${SCRATCH}/after/${site}"
    mkdir -p -- "$before" "$after"
    cp -a -- "${dir}/src/styles/." "${before}/"
    cp -a -- "${dir}/src/styles/." "${after}/"
    cp -- "${SCRATCH}/profile_grid.scss" "${after}/base/_grid.scss"
    if [[ -f "${SCRATCH}/main.${site}.scss" ]]; then
        cp -- "${SCRATCH}/main.${site}.scss" "${after}/main.scss"
    fi
    compile_css "$bin" "${dir}/node_modules" "${before}/main.scss" "${SCRATCH}/${site}.before.css" || rc=$?
    if (( rc != 0 )); then
        echo "FAIL  ${site}: current stylesheet does not compile: ${COMPILE_ERR}"
        SITES_COMPILE_FAILED=$(( SITES_COMPILE_FAILED + 1 ))
        return 0
    fi
    compile_css "$bin" "${dir}/node_modules" "${after}/main.scss" "${SCRATCH}/${site}.after.css" || rc=$?
    if (( rc != 0 )); then
        echo "FAIL  ${site}: stylesheet with the edits does not compile: ${COMPILE_ERR}"
        SITES_COMPILE_FAILED=$(( SITES_COMPILE_FAILED + 1 ))
        return 0
    fi
    if cmp -s -- "${SCRATCH}/${site}.before.css" "${SCRATCH}/${site}.after.css"; then
        echo "SAME  ${site}: compiled CSS identical"
        SITES_EQUAL=$(( SITES_EQUAL + 1 ))
    else
        echo "DIFF  ${site}: compiled CSS differs"
        diff -u -- "${SCRATCH}/${site}.before.css" "${SCRATCH}/${site}.after.css" | head -n 40 || true
        SITES_DIFFER=$(( SITES_DIFFER + 1 ))
    fi
}

# Counts target file $1 as uncommitted when it is untracked or modified.
check_target_committed() {
    if ! committed_clean "$1"; then
        echo "FAIL  not tracked or has uncommitted changes: $1"
        UNCOMMITTED_TARGETS=$(( UNCOMMITTED_TARGETS + 1 ))
    fi
}

# Prints the planned edits as diffs against the current files.
show_edits() {
    local site
    diff -u --label "$PROFILE_GRID" --label "$PROFILE_GRID (planned)" -- "$PROFILE_GRID" "${SCRATCH}/profile_grid.scss" || true
    while IFS= read -r site; do
        [[ -f "${SCRATCH}/main.${site}.scss" ]] || continue
        diff -u --label "${site}/${MAIN_REL}" --label "${site}/${MAIN_REL} (planned)" -- \
            "${PROJECTS_DIR}/${site}/${MAIN_REL}" "${SCRATCH}/main.${site}.scss" || true
    done < <(themed_sites)
}

# Returns 0 when the change is already in place, 1 when it is not, and exits the
# run with an error when only part of it is.
change_state() {
    local site var present=0 total=1
    grep -qF -- 'wide-screen: $medium-screen !default;' "$PROFILE_GRID" && present=1
    while IFS= read -r site; do
        var="${WIDE_SCREEN_OVERRIDE[$site]:-}"
        [[ -n "$var" && -f "${PROJECTS_DIR}/${site}/${MAIN_REL}" ]] || continue
        total=$(( total + 1 ))
        if grep -qF -- 'with ($wide-screen:' "${PROJECTS_DIR}/${site}/${MAIN_REL}"; then
            present=$(( present + 1 ))
        fi
    done < <(themed_sites)
    if (( present == total )); then
        return 0
    elif (( present == 0 )); then
        return 1
    fi
    die "the change is partly in place (${present} of ${total} files); finish or undo it with git before running this"
}

# Runs the candidate: edits, per-site compile comparison, and the write.
run() {
    local site
    echo "== $(date '+%Y-%m-%d %H:%M:%S') shared_apply.sh grid-wide-screen ($( (( DRY_RUN )) && echo dry run || echo apply ))"
    [[ -f "$PROFILE_GRID" ]] || die "profile grid not found: ${PROFILE_GRID}"
    if change_state; then
        echo "already in place: nothing to do"
        return 0
    fi
    build_edits
    if (( EDIT_FAILURES > 0 )); then
        echo "refusing: ${EDIT_FAILURES} edit anchor(s) missing"
        return 1
    fi
    show_edits
    while IFS= read -r site; do
        check_site "$site"
    done < <(themed_sites)
    check_target_committed "$PROFILE_GRID"
    for site in "${!WIDE_SCREEN_OVERRIDE[@]}"; do
        [[ -f "${SCRATCH}/main.${site}.scss" ]] && check_target_committed "${PROJECTS_DIR}/${site}/${MAIN_REL}"
    done
    echo
    echo "--- summary"
    echo "sites with identical CSS:    ${SITES_EQUAL}"
    echo "sites with different CSS:    ${SITES_DIFFER}"
    echo "sites without sass:          ${SITES_NO_SASS}"
    echo "sites that did not compile:  ${SITES_COMPILE_FAILED}"
    echo "sites skipped:               ${SITES_SKIPPED}"
    echo "uncommitted target files:    ${UNCOMMITTED_TARGETS}"
    if (( SITES_DIFFER + SITES_NO_SASS + SITES_COMPILE_FAILED + UNCOMMITTED_TARGETS > 0 )); then
        echo "refusing: resolve the lines above first"
        return 1
    fi
    if (( SITES_EQUAL == 0 )); then
        echo "refusing: no site was compared"
        return 1
    fi
    if (( DRY_RUN )); then
        echo "[DRY RUN] would write ${PROFILE_GRID} and each override site's ${MAIN_REL}; re-run with --apply"
        return 0
    fi
    cp -- "${SCRATCH}/profile_grid.scss" "$PROFILE_GRID"
    echo "wrote ${PROFILE_GRID}"
    for site in "${!WIDE_SCREEN_OVERRIDE[@]}"; do
        [[ -f "${SCRATCH}/main.${site}.scss" ]] || continue
        cp -- "${SCRATCH}/main.${site}.scss" "${PROJECTS_DIR}/${site}/${MAIN_REL}"
        echo "wrote ${PROJECTS_DIR}/${site}/${MAIN_REL}"
    done
    echo "next: bash ${SCRIPT_DIR}/web.sh update <site> --apply for each site named above, then bash ${SCRIPT_DIR}/web.sh verify"
}

mkdir -p -- "$LOG_DIR"
LOCK_HASH="$(printf '%s' "$(cd "$TOOLKIT_ROOT" && pwd -P)" | sha256sum | cut -d' ' -f1)"
exec 9>"${LOG_DIR}/apply.${LOCK_HASH}.lock"
flock -n 9 || die "another shared_apply.sh run is active against ${TOOLKIT_ROOT}"
SCRATCH="$(mktemp -d)"
trap 'rm -rf -- "$SCRATCH"' EXIT

{ run; } 2>&1 | tee -a "$LOG_FILE"
