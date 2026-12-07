#!/usr/bin/env bash
# astro_css_check.sh
#
# Records the content hashes of the CSS files an astro-static project builds,
# and compares a later build with the record. A change that must not alter the
# page (swapping the Sass package, adopting a shared SCSS partial) passes when
# the build emits the same CSS files byte for byte.
#
# Usage: astro_css_check.sh record|compare [PROJECT]
#   record   builds the project (npm run build) and stores the sorted sha256 of
#            every dist/**/*.css file in logs/shared/astro/<project>_css.sha.
#   compare  builds again and compares with the record: prints the number of
#            CSS files, and every hash present in only one of the two.
#   PROJECT  a name in config.sh whose profile is astro-static. With none, the
#            one project of that profile is used; zero or several is a refusal.
# Exit status: 0 for record, and for compare when the sets are identical;
# 1 for a refusal, a failed build, or a difference.
#
# The build writes dist/ and .astro/ inside the project (both gitignored by the
# astro-static profile's .gitignore) and nothing else. Hashes are of file
# contents, so a content-hashed file name does not matter.
# Limits: only dist/**/*.css is compared; markup and scripts are not.
set -euo pipefail

if (( BASH_VERSINFO[0] < 4 )); then
    echo "ERROR: bash 4.0+ required (current: $BASH_VERSION)" >&2
    exit 1
fi

die() { echo "ERROR: $*" >&2; exit 1; }
require() { command -v "$1" &>/dev/null || die "'$1' not found on PATH"; }
for tool in git npm flock tee mkdir find xargs wc mktemp sha256sum sort cut comm; do
    require "$tool"
done
[[ $EUID -ne 0 ]] || die "do not run this with sudo, it writes files a normal user must own"

CC_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CC_SELF="$CC_SCRIPT_DIR/astro_css_check.sh"
CC_PROFILE="astro-static"

[[ -f "$CC_SCRIPT_DIR/config.sh" ]] || die "missing config: $CC_SCRIPT_DIR/config.sh"
# See astro_sass_patch.sh for how config.sh is sourced.
SCRIPTS_DIR="$CC_SCRIPT_DIR"
set +u
# shellcheck source=/dev/null
source "$CC_SCRIPT_DIR/config.sh"
set -u
declare -p PROJECTS &>/dev/null || die "config.sh defines no PROJECTS array"
[[ "$(declare -p PROJECT_PROFILE 2>/dev/null)" == "declare -A"* ]] || die "PROJECT_PROFILE is not an associative array"
[[ -n "${PROJECTS_DIR:-}" && -n "${TOOLKIT_ROOT:-}" ]] || die "config.sh does not define PROJECTS_DIR and TOOLKIT_ROOT"

CC_LOG_DIR="$TOOLKIT_ROOT/logs/shared"
CC_OUT_DIR="$CC_LOG_DIR/astro"
CC_LOG_FILE="$CC_LOG_DIR/astro_css_check.log"
CC_MODE=""
CC_PROJECT=""
CC_NOW=""   # temporary file of the current build's hashes

# Prints the usage text.
usage() {
    sed -n '2,/^set -euo pipefail/p' "$CC_SELF" | sed -e '/^set -euo pipefail/d' -e 's/^# \{0,1\}//'
}

# Sets CC_PROJECT to the argument $1 when given, else to the one project whose
# profile is astro-static; refuses anything else.
choose_project() {
    local given="$1" name
    local -a candidates=()
    CC_PROJECT=""
    if [[ -n "$given" ]]; then
        [[ -n "${PROJECT_PROFILE[$given]:-}" ]] || die "$given is not in PROJECT_PROFILE"
        [[ "${PROJECT_PROFILE[$given]}" == "$CC_PROFILE" ]] || die "$given has profile ${PROJECT_PROFILE[$given]}, not $CC_PROFILE"
        CC_PROJECT="$given"
        return
    fi
    for name in "${PROJECTS[@]}"; do
        [[ "${PROJECT_PROFILE[$name]:-}" == "$CC_PROFILE" ]] && candidates+=("$name")
    done
    (( ${#candidates[@]} == 1 )) || die "${#candidates[@]} projects have profile $CC_PROFILE; name one"
    CC_PROJECT="${candidates[0]}"
}

# Builds project directory $1 and prints the sorted sha256 of its dist CSS files
# to file $2. Refuses when the build fails or emits no CSS file.
build_hashes() {
    local dir="$1" out="$2"
    [[ -x "$dir/node_modules/.bin/astro" ]] || die "$dir has no node_modules/.bin/astro; run npm install there first"
    echo "building $CC_PROJECT"
    (cd "$dir" && npm run build) || die "the build failed"
    [[ -d "$dir/dist" ]] || die "the build wrote no dist directory"
    find "$dir/dist" -type f -name '*.css' -print0 | sort -z | xargs -0 -r sha256sum | cut -d' ' -f1 | sort > "$out"
    [[ -s "$out" ]] || die "the build emitted no CSS file"
}

run_check() {
    local dir="$PROJECTS_DIR/$CC_PROJECT" record="$CC_OUT_DIR/${CC_PROJECT}_css.sha" only_old only_new
    [[ -d "$dir" ]] || die "project directory not found: $dir"
    mkdir -p -- "$CC_OUT_DIR"
    if [[ "$CC_MODE" == "record" ]]; then
        build_hashes "$dir" "$record"
        echo "recorded $(wc -l < "$record") CSS files in $record"
        return
    fi
    [[ -f "$record" ]] || die "no record: run 'astro_css_check.sh record' before the change"
    CC_NOW="$(mktemp)"
    # Registered immediately after the temporary file exists; the trap reads a
    # global because a local is out of scope when the shell exits.
    trap 'rm -f -- "$CC_NOW"' EXIT
    build_hashes "$dir" "$CC_NOW"
    echo "CSS files: $(wc -l < "$CC_NOW") now, $(wc -l < "$record") recorded"
    only_old="$(comm -23 "$record" "$CC_NOW")"
    only_new="$(comm -13 "$record" "$CC_NOW")"
    if [[ -z "$only_old" && -z "$only_new" ]]; then
        echo "IDENTICAL: every CSS file matches the record"
        return
    fi
    echo "DIFFERENT"
    echo "in the record only:"; echo "${only_old:-(none)}"
    echo "in this build only:"; echo "${only_new:-(none)}"
    return 1
}

case "${1:-}" in
    record|compare) CC_MODE="$1"; shift ;;
    -h|--help) usage; exit 0 ;;
    *) usage; exit 1 ;;
esac
(( $# <= 1 )) || { usage; exit 1; }

choose_project "${1:-}"
mkdir -p -- "$CC_LOG_DIR"
exec 9> "$CC_LOG_DIR/.astro_css_check.lock"
flock -n 9 || die "another astro_css_check run is active"

{
    echo "== $(date '+%Y-%m-%d %H:%M:%S') astro_css_check.sh $CC_MODE $CC_PROJECT"
    run_check
} 2>&1 | tee -a "$CC_LOG_FILE"
