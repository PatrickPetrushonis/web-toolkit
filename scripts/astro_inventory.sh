#!/usr/bin/env bash
# astro_inventory.sh
#
# Read-only, full inventory of one Astro (astro-static) project: git state,
# every tracked file with size, line count and hash, package.json and the
# lockfile versions, the configuration files, the source style (semicolons,
# indent, import quotes, formatter and lint configuration), each .astro file's
# imports, components, client directives, script and style blocks, each module's
# imports and exports, each stylesheet's loads, variables, mixins and classes,
# the import graph (importers, files nothing imports, unresolved specifiers),
# the profile manifest checked against the project (always_copy, hand_authored,
# structural_markers, required_lines), every profile directory's files compared
# with the project's files at the same path, every pack file of every profile
# against the project, and the rendering stack (framework packages and
# integrations).
#
# Usage: astro_inventory.sh [PROJECT]
#   PROJECT  a name in config.sh whose profile is astro-static. With no
#            argument the one project of that profile is used; zero or several
#            is a refusal.
#
# Files come from the project's committed HEAD, archived to a scratch directory
# outside every project and read in memory; an uncommitted change never enters
# the report. Profile directories are read from the toolkit's working tree.
# Nothing is written under a project and the script runs no fetch.
#
# Output: web-toolkit/logs/shared/astro/ (gitignored)
#   <project>_inventory.md   the report
#   <project>_files.tsv      path, bytes, lines, kind, sha256 per tracked file
# The report holds no timestamp, so a second run over the same commit is
# byte-identical; the log carries the times.
#
# Limits:
#   - The measurement rules (statement lines, indent unit, classes defined,
#     import resolution) are stated in astro_inventory_report.py.
#   - The report is a list of measured facts; it runs no build and no type check.
#   - This script does not source lib/common.sh: its functions are not read yet.
set -euo pipefail

if (( BASH_VERSINFO[0] < 4 )); then
    echo "ERROR: bash 4.0+ required (current: $BASH_VERSION)" >&2
    exit 1
fi

die() { echo "ERROR: $*" >&2; exit 1; }
require() { command -v "$1" &>/dev/null || die "'$1' not found on PATH"; }
for tool in git python3 flock tee mktemp wc; do
    require "$tool"
done

# The logs stay user-owned, so a run under sudo is refused.
if [[ $EUID -eq 0 ]]; then
    die "do not run this with sudo; it writes logs a normal user needs to own."
fi

AI_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
AI_HELPER="$AI_SCRIPT_DIR/astro_inventory_report.py"
AI_SELF="$AI_SCRIPT_DIR/astro_inventory.sh"
AI_PROFILE_WANTED="astro-static"

[[ -f "$AI_HELPER" ]] || die "missing helper: $AI_HELPER"
[[ -f "$AI_SCRIPT_DIR/config.sh" ]] || die "missing config: $AI_SCRIPT_DIR/config.sh"

# config.sh expects SCRIPTS_DIR and defines TOOLKIT_ROOT, MASTER_CONFIG,
# PROJECTS_DIR, PROJECTS and PROJECT_PROFILE (shared_apply.sh sources it the
# same way). It is sourced at top level so its associative array stays global,
# with -u off because its variables are not known to this script.
SCRIPTS_DIR="$AI_SCRIPT_DIR"
set +u
# shellcheck source=/dev/null
source "$AI_SCRIPT_DIR/config.sh"
set -u
declare -p PROJECTS &>/dev/null || die "config.sh defines no PROJECTS array"
declare -p PROJECT_PROFILE &>/dev/null || die "config.sh defines no PROJECT_PROFILE array"
[[ "$(declare -p PROJECT_PROFILE)" == "declare -A"* ]] || die "PROJECT_PROFILE is not an associative array"
[[ -n "${MASTER_CONFIG:-}" && -n "${PROJECTS_DIR:-}" && -n "${TOOLKIT_ROOT:-}" ]] \
    || die "config.sh does not define MASTER_CONFIG, PROJECTS_DIR and TOOLKIT_ROOT"

AI_SHARED_DIR="$TOOLKIT_ROOT/logs/shared"
AI_OUT_DIR="$AI_SHARED_DIR/astro"
AI_LOG_FILE="$AI_SHARED_DIR/astro_inventory.log"
AI_PROFILES_ROOT="$MASTER_CONFIG/profiles"

# Prints the usage text.
usage() {
    sed -n '2,/^set -euo pipefail/p' "$AI_SELF" | sed -e '/^set -euo pipefail/d' -e 's/^# \{0,1\}//'
}

# Sets AI_PROJECT to the project to inventory: the argument when given, else the
# one project whose profile is astro-static. Refuses an unknown project, a
# project of another profile, and zero or several candidates.
# Argument: the project name, or empty.
choose_project() {
    local given="$1" name
    local -a candidates=()
    AI_PROJECT=""
    if [[ -n "$given" ]]; then
        [[ -n "${PROJECT_PROFILE[$given]:-}" ]] || die "$given is not in PROJECT_PROFILE"
        [[ "${PROJECT_PROFILE[$given]}" == "$AI_PROFILE_WANTED" ]] \
            || die "$given has profile ${PROJECT_PROFILE[$given]}, not $AI_PROFILE_WANTED"
        AI_PROJECT="$given"
        return
    fi
    for name in "${PROJECTS[@]}"; do
        [[ "${PROJECT_PROFILE[$name]:-}" == "$AI_PROFILE_WANTED" ]] && candidates+=("$name")
    done
    (( ${#candidates[@]} == 1 )) || die "${#candidates[@]} projects have profile $AI_PROFILE_WANTED; name one"
    AI_PROJECT="${candidates[0]}"
}

# Writes the git facts of directory $1 to file $2 as key<TAB>value lines. Only
# local refs are read; origin/main is the copy from the last fetch.
gather_git() {
    local dir="$1" out="$2" branch="" counts="" origin_main=""
    branch="$(git -C "$dir" symbolic-ref --short -q HEAD)" || branch="(detached)"
    {
        printf 'head\t%s\n' "$(git -C "$dir" rev-parse HEAD)"
        printf 'branch\t%s\n' "$branch"
        printf 'commits\t%s\n' "$(git -C "$dir" rev-list --count HEAD)"
        printf 'uncommitted paths\t%s\n' "$(git -C "$dir" status --porcelain | wc -l)"
        git -C "$dir" remote -v | while IFS=$' \t' read -r rname rurl rkind; do
            printf 'remote\t%s %s %s\n' "$rname" "$rurl" "$rkind"
        done
        if origin_main="$(git -C "$dir" rev-parse --verify -q refs/remotes/origin/main)"; then
            printf 'origin/main (local copy)\t%s\n' "$origin_main"
            counts="$(git -C "$dir" rev-list --left-right --count HEAD...refs/remotes/origin/main)"
            printf 'ahead, behind origin/main\t%s\n' "${counts/$'\t'/, }"
        else
            printf 'origin/main (local copy)\tabsent\n'
        fi
        git -C "$dir" log -n 10 --format='recent commit%x09%h %s'
    } > "$out"
}

# Archives the project's HEAD, gathers its git facts and runs the report helper.
# Sets AI_SCRATCH.
run_inventory() {
    local dir="$PROJECTS_DIR/$AI_PROJECT" profile
    profile="${PROJECT_PROFILE[$AI_PROJECT]}"
    [[ -d "$dir" ]] || die "project directory not found: $dir"
    git -C "$dir" rev-parse --verify HEAD &>/dev/null || die "$AI_PROJECT has no commit"
    [[ -d "$AI_PROFILES_ROOT/$profile" ]] || die "profile directory not found: $AI_PROFILES_ROOT/$profile"
    AI_SCRATCH="$(mktemp -d)"
    # Registered immediately after the scratch directory exists.
    trap 'rm -rf -- "${AI_SCRATCH:?}"' EXIT
    git -C "$dir" archive --format=tar -o "$AI_SCRATCH/site.tar" HEAD
    gather_git "$dir" "$AI_SCRATCH/git.tsv"
    mkdir -p -- "$AI_OUT_DIR"
    echo "read $AI_PROJECT ($profile) at $(git -C "$dir" rev-parse --short HEAD)"
    python3 -I "$AI_HELPER" --project "$AI_PROJECT" --profile "$profile" \
        --archive "$AI_SCRATCH/site.tar" --git "$AI_SCRATCH/git.tsv" \
        --profiles-root "$AI_PROFILES_ROOT" --out "$AI_OUT_DIR"
    echo "--- summary"
    echo "report: $AI_OUT_DIR/${AI_PROJECT}_inventory.md"
    echo "files:  $AI_OUT_DIR/${AI_PROJECT}_files.tsv"
}

if (( $# > 1 )); then
    usage
    exit 1
fi
if (( $# == 1 )) && [[ "$1" == -h || "${1:-}" == --help ]]; then
    usage
    exit 0
fi

choose_project "${1:-}"
mkdir -p -- "$AI_SHARED_DIR"

# One lock for the output directory: the run writes there.
exec 9> "$AI_SHARED_DIR/.astro_inventory.lock"
flock -n 9 || die "another astro_inventory run is active"

{
    echo "== $(date '+%Y-%m-%d %H:%M:%S') astro_inventory.sh $AI_PROJECT"
    run_inventory
} 2>&1 | tee -a "$AI_LOG_FILE"
