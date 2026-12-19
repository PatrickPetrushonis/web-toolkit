#!/usr/bin/env bash
# shell_audit.sh
#
# Read-only audit of the header, footer, layout and style files of the web
# projects registered in config.sh. It answers what a `shell` pack needs to
# know before any file is written: how far each site's header, footer, layout
# and style partials are from the others, which literals differ (the content a
# site config would carry), which sites are near each other (changed lines
# between every pair of variants), which palette keys hold equal values under
# different names, which color() references resolve in each site's palette,
# which Sass tokens and mixins each site defines, how each site loads its
# styles, and which layout features each file uses.
#
# Files come from each project's committed HEAD, so an uncommitted change never
# enters a result. The src tree of each project is archived to a scratch
# directory outside every project and read in memory; nothing is written under
# a project.
#
# Output: web-toolkit/logs/shared/shell/ (gitignored)
#   shell_audit.md      the report
#   shell_groups.tsv    one row per variant: kind, role, file, variant, sites,
#                       paths, lines, changed lines against variant v0, class
#   shell_diffs/*.diff  the diff of each variant against v0
# The report holds no timestamp, so a second run over the same commits is
# byte-identical; the log carries the times.
#
# Limits:
#   - Files are matched by base name (Header, Footer, Layout, App, PageSection,
#     Nav*, Menu*, Hamburger*, useElementHeight, useHeaderReveal; SCSS partials
#     header, footer, nav*, sections, page, layout, buttons, theme-toggle,
#     app-root, hamburger*). A shell file with another name is not compared.
#   - The classes and the other limits are defined in shell_audit_report.py.
#   - This script does not source lib/common.sh: its functions are not read yet.
set -euo pipefail

if (( BASH_VERSINFO[0] < 4 )); then
    echo "ERROR: bash 4.0+ required (current: $BASH_VERSION)" >&2
    exit 1
fi

# Prints the arguments as an error to standard error and exits with status 1.
die() { echo "ERROR: $*" >&2; exit 1; }
# Exits through die unless the command $1 is on PATH.
require() { command -v "$1" &>/dev/null || die "'$1' not found on PATH"; }
for tool in git python3 flock tee mktemp; do
    require "$tool"
done

# The logs stay user-owned, so a run under sudo is refused.
if [[ $EUID -eq 0 ]]; then
    die "do not run this with sudo; it writes logs a normal user needs to own."
fi

SH_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SH_TOOLKIT_DIR="$(cd "$SH_SCRIPT_DIR/.." && pwd)"
SH_PROJECTS_ROOT="$(cd "$SH_TOOLKIT_DIR/.." && pwd)"
SH_SHARED_DIR="$SH_TOOLKIT_DIR/logs/shared"
SH_OUT_DIR="$SH_SHARED_DIR/shell"
SH_LOG_FILE="$SH_SHARED_DIR/shell_audit.log"
SH_HELPER="$SH_SCRIPT_DIR/shell_audit_report.py"
SH_SELF="$SH_SCRIPT_DIR/shell_audit.sh"
SH_CONFIG_FILE="$SH_SCRIPT_DIR/config.sh"

[[ -f "$SH_HELPER" ]] || die "missing helper: $SH_HELPER"
[[ -f "$SH_CONFIG_FILE" ]] || die "missing config: $SH_CONFIG_FILE"

# config.sh is the toolkit's registry (shared_audit.sh reads it the same way).
# It is sourced at top level so its associative array stays global, with -u off
# because its variables are not known to this script.
set +u
# shellcheck source=/dev/null
source "$SH_CONFIG_FILE"
set -u
declare -p PROJECTS &>/dev/null || die "$SH_CONFIG_FILE defines no PROJECTS array"
declare -p PROJECT_PROFILE &>/dev/null || die "$SH_CONFIG_FILE defines no PROJECT_PROFILE array"
[[ "$(declare -p PROJECT_PROFILE)" == "declare -A"* ]] || die "PROJECT_PROFILE is not an associative array"
(( ${#PROJECTS[@]} > 0 )) || die "PROJECTS is empty"

# Counters, each with its own meaning (printed in the summary).
SH_COUNT_ARCHIVED=0   # projects whose src tree was archived
SH_COUNT_SKIPPED=0     # projects with no directory, no commit or no src

# Prints the usage text.
usage() {
    sed -n '2,/^set -euo pipefail/p' "$SH_SELF" | sed -e '/^set -euo pipefail/d' -e 's/^# \{0,1\}//'
}

# Archives the src tree of one project's HEAD to $SH_SCRATCH/<name>.tar and
# appends "name, head, profile" to the sites file. A project with no directory,
# no commit or no src at HEAD is skipped and logged.
# Argument: project name. Adds to SH_COUNT_ARCHIVED or SH_COUNT_SKIPPED.
archive_project() {
    local name="$1" dir="$SH_PROJECTS_ROOT/$1" head profile
    if [[ ! -d "$dir" ]] || ! head="$(git -C "$dir" rev-parse --verify HEAD 2>/dev/null)"; then
        echo "SKIP (no directory or no commit): $name"
        SH_COUNT_SKIPPED=$(( SH_COUNT_SKIPPED + 1 ))
        return
    fi
    if [[ -z "$(git -C "$dir" ls-tree --name-only HEAD -- src)" ]]; then
        echo "SKIP (no src at HEAD): $name"
        SH_COUNT_SKIPPED=$(( SH_COUNT_SKIPPED + 1 ))
        return
    fi
    profile="${PROJECT_PROFILE[$name]:-}"
    [[ -n "$profile" ]] || die "PROJECT_PROFILE has no entry for $name"
    git -C "$dir" archive --format=tar -o "$SH_SCRATCH/$name.tar" HEAD -- src
    printf '%s\t%s\t%s\n' "$name" "$head" "$profile" >> "$SH_SITES_FILE"
    SH_COUNT_ARCHIVED=$(( SH_COUNT_ARCHIVED + 1 ))
    echo "read $name"
}

# Archives every registered project, then runs the report helper.
run_audit() {
    local name
    SH_SCRATCH="$(mktemp -d)"
    SH_SITES_FILE="$SH_SCRATCH/sites.tsv"
    # Registered immediately after the scratch directory exists.
    trap 'rm -rf -- "${SH_SCRATCH:?}"' EXIT
    : > "$SH_SITES_FILE"
    for name in "${PROJECTS[@]}"; do
        archive_project "$name"
    done
    (( SH_COUNT_ARCHIVED > 0 )) || die "no project could be read"
    mkdir -p -- "$SH_OUT_DIR"
    python3 -I "$SH_HELPER" --scratch "$SH_SCRATCH" --sites "$SH_SITES_FILE" --out "$SH_OUT_DIR"
    echo "--- summary"
    echo "projects archived:           $SH_COUNT_ARCHIVED"
    echo "projects skipped:            $SH_COUNT_SKIPPED (no directory, no commit or no src)"
    echo "output: $SH_OUT_DIR"
}

if (( $# != 0 )); then
    usage
    [[ "$1" == -h || "$1" == --help ]] && exit 0
    exit 1
fi

mkdir -p -- "$SH_SHARED_DIR"

# One lock for the output directory: the run writes there.
exec 9> "$SH_SHARED_DIR/.shell_audit.lock"
flock -n 9 || die "another shell_audit run is active"

{
    echo "== $(date '+%Y-%m-%d %H:%M:%S') shell_audit.sh"
    run_audit
} 2>&1 | tee -a "$SH_LOG_FILE"
