#!/usr/bin/env bash
set -euo pipefail

# Single entry point for the web-toolkit and the web projects it manages.
# Every command can be run from any directory. A project is named as
# config.sh lists it, and each runs under the profile config.sh gives it.
#
# Usage: site.sh COMMAND [ARGS]
#   help                                this list
#   projects                            each project with its profile
#   status [PROJECT...]                 branch and uncommitted changes
#   drift [PROJECT...]                  site_update.sh dry run, one line each
#   preflight [PROJECT...] [--skip-baseline]
#                                       site_preflight.sh, one line each
#   verify [PROJECT...] [--install]     site_verify.sh, one line each
#   update PROJECT [--apply] [--allow-dirty]
#                                       site_update.sh on one project
#   scratch DIR                         copy the master config to DIR
#   serve [PROJECT...] [--list]         site_serve.sh: npm run dev for each project with changes
#   packs [--master-config DIR]         pack_check.py: pack files that differ between profiles, tokens a seed lacks
#   inspect PROJECT...                  site_inspect.sh: read-only inventory report of each project
#   csscheck record|compare PROJECT     site_css_check.sh: hash the CSS a build emits, then compare a later build
#   images [PROJECT...] [--apply] [--max-edge N] [--quality N]
#                                       site_images.py: convert PNG and JPEG images to WebP and rewrite their references
# drift, preflight, packs and update also take --master-config DIR, which replaces
# the toolkit's configs/base (a scratch copy, for example). Without PROJECT,
# drift, preflight, verify and status visit every project. drift, preflight
# and verify write each run's full output to logs/site/PROJECT.COMMAND.txt.
# Exit status: 0 when every project succeeds; 1 when any project fails or on a
# usage error.

# Prints the arguments as an error to standard error and exits with status 1.
die() { echo "ERROR: $*" >&2; exit 1; }
# Exits through die unless the command $1 is on PATH.
require() { command -v "$1" &>/dev/null || die "'$1' not found on PATH"; }
# Prints the Usage block of this script's header comment.
usage() { sed -n '/^# Usage:/,/^# Exit status:/s/^# \{0,1\}//p' "${BASH_SOURCE[0]}"; }

(( BASH_VERSINFO[0] >= 4 )) || die "bash 4.0+ required (current: ${BASH_VERSION})"
# Exits through die when run as root; $1 names the command.
not_root() { (( EUID != 0 )) || die "do not run '$1' with sudo, the scripts it runs create files your user must own"; }

require git
require tar

SCRIPTS_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
# shellcheck source=config.sh
source "${SCRIPTS_DIR}/config.sh"

# The flags each command accepts, besides its project names.
declare -A COMMAND_FLAGS=(
    [projects]=""
    [status]=""
    [drift]="--master-config -m"
    [preflight]="--master-config -m --skip-baseline -b"
    [verify]="--install -i"
    [update]="--master-config -m --apply -a --allow-dirty -d"
    [serve]="--list -l"
    [packs]="--master-config -m"
    [inspect]=""
    [csscheck]=""
    [images]="--apply -a --max-edge -e --quality -q"
    [scratch]=""
)

FAILED=0
SELECTED=()
PROJECT_DIR=""
RUN_OUT=""
RUN_RC=0

# Parses the arguments after the command name. $1 is the command, which
# decides the flags accepted. Sets ARG_MASTER (MASTER_CONFIG unless
# --master-config is given), ARG_SKIP_BASELINE, ARG_INSTALL, ARG_APPLY and
# ARG_ALLOW_DIRTY (each 0 or 1), ARG_MAX_EDGE and ARG_QUALITY (the value given, else empty),
# and ARG_NAMES (the positional words).
parse_args() {
    local command_name="$1" arg
    shift
    ARG_MASTER="$MASTER_CONFIG"
    ARG_SKIP_BASELINE=0; ARG_INSTALL=0; ARG_APPLY=0; ARG_ALLOW_DIRTY=0; ARG_LIST=0
    ARG_MAX_EDGE=""; ARG_QUALITY=""
    ARG_NAMES=()
    while (( $# > 0 )); do
        arg="$1"
        if [[ "$arg" == -* ]]; then
            [[ " ${COMMAND_FLAGS[$command_name]} " == *" ${arg} "* ]] \
                || die "'${command_name}' does not take ${arg} (see: site.sh help)"
            case "$arg" in
                -m|--master-config)
                    (( $# >= 2 )) || die "--master-config needs a directory"
                    ARG_MASTER="$2"
                    shift ;;
                -e|--max-edge)
                    (( $# >= 2 )) || die "--max-edge needs a number"
                    ARG_MAX_EDGE="$2"
                    shift ;;
                -q|--quality)
                    (( $# >= 2 )) || die "--quality needs a number"
                    ARG_QUALITY="$2"
                    shift ;;
                -b|--skip-baseline) ARG_SKIP_BASELINE=1 ;;
                -i|--install)       ARG_INSTALL=1 ;;
                -a|--apply)         ARG_APPLY=1 ;;
                -d|--allow-dirty)   ARG_ALLOW_DIRTY=1 ;;
                -l|--list)          ARG_LIST=1 ;;
            esac
        else
            ARG_NAMES+=("$arg")
        fi
        shift
    done
}

# Sets SELECTED to the projects a command visits: the names given, or every
# project in config order when none are given. Exits on a name config.sh does
# not list.
select_projects() {
    SELECTED=()
    local name
    if (( ${#ARG_NAMES[@]} == 0 )); then
        SELECTED=("${PROJECTS[@]}")
        return 0
    fi
    for name in "${ARG_NAMES[@]}"; do
        [[ -n "${PROJECT_PROFILE[$name]:-}" ]] || die "unknown project '${name}' (see: site.sh projects)"
        SELECTED+=("$name")
    done
}

# Exits unless the master config named by ARG_MASTER holds a profiles directory.
require_master() {
    [[ -d "${ARG_MASTER}/profiles" ]] || die "master config has no profiles directory: ${ARG_MASTER}"
}

# Exits unless the script $1 is executable; a script moved into place can
# lose its executable bit.
require_script() {
    [[ -x "$1" ]] || die "not executable: $1 (run: chmod +x $1)"
}

# Sets PROJECT_DIR to the directory of project $1. Prints a FAIL line and
# returns 1 when that directory does not exist.
locate_project() {
    PROJECT_DIR="${PROJECTS_DIR}/$1"
    if [[ ! -d "$PROJECT_DIR" ]]; then
        report FAIL "$1" "directory not found: ${PROJECT_DIR}"
        return 1
    fi
}

# Prints one result line: label $1, project $2, detail $3.
report() {
    printf '%-6s%s: %s\n' "$1" "$2" "$3"
}

# Counts one failed project. A counter assignment, not a bare (( )) statement,
# so set -e is not tripped by a zero value.
count_failure() {
    FAILED=$(( FAILED + 1 ))
}

# Runs the command "$@" for project $1 under the label $2, saving its output to
# OUT_DIR/PROJECT.LABEL.txt. Sets RUN_OUT (that file) and RUN_RC (the command's
# exit status). A command that fails is a result here, not an error.
run_logged() {
    local name="$1" label="$2"
    shift 2
    RUN_OUT="${OUT_DIR}/${name}.${label}.txt"
    RUN_RC=0
    mkdir -p -- "$OUT_DIR"
    echo "running ${label}: ${name}"
    "$@" > "$RUN_OUT" 2>&1 || RUN_RC=$?
}

# Prints the first number that follows the summary key $1 in the saved output
# $2 (for example "In sync"), or nothing when the key is absent.
summary_number() {
    sed -n "s/^  $1: *\\([0-9][0-9]*\\).*/\\1/p" "$2" | sed -n '1p'
}

# Prints the text that follows the summary key $1 in the saved output $2, from
# the last line carrying it, or nothing when the key is absent.
summary_text() {
    sed -n "s/^  $1: *//p" "$2" | tail -n 1
}

# Prints the closing line for a command that visited $1 projects, and exits 1
# when any failed.
finish() {
    echo
    if (( FAILED == 0 )); then
        echo "All $1 succeeded. Output: ${OUT_DIR}"
    else
        echo "${FAILED} of $1 failed. Output: ${OUT_DIR}"
        exit 1
    fi
}

# Lists each project with its profile and whether its directory exists.
cmd_projects() {
    local name state
    for name in "${PROJECTS[@]}"; do
        state=""
        [[ -d "${PROJECTS_DIR}/${name}" ]] || state="  (directory not found)"
        printf '%-22s%s%s\n' "$name" "${PROJECT_PROFILE[$name]}" "$state"
    done
}

# Prints the branch and the count of uncommitted files of each selected project.
cmd_status() {
    local name branch dirty
    select_projects
    for name in "${SELECTED[@]}"; do
        locate_project "$name" || { count_failure; continue; }
        if ! git -C "$PROJECT_DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
            report FAIL "$name" "not a git work tree"
            count_failure
            continue
        fi
        branch="$(git -C "$PROJECT_DIR" status --short --branch | sed -n '1s/^## //p')"
        dirty="$(git -C "$PROJECT_DIR" status --porcelain -- . | wc -l)"
        printf '%-22s%s, %s uncommitted\n' "$name" "$branch" "$dirty"
    done
    finish "${#SELECTED[@]}"
}

# Reports how many files of each selected project are in sync with the profile and how many have
# drifted.
cmd_drift() {
    local name in_sync drifted label
    require_master
    require_script "$UPDATE_SH"
    select_projects
    for name in "${SELECTED[@]}"; do
        locate_project "$name" || { count_failure; continue; }
        project_pack_args "$name"
        run_logged "$name" drift "$UPDATE_SH" \
            --master-config "$ARG_MASTER" --profile "${PROJECT_PROFILE[$name]}" --target "$PROJECT_DIR" \
            "${PACK_ARGS[@]+"${PACK_ARGS[@]}"}"
        if (( RUN_RC != 0 )); then
            report FAIL "$name" "site_update.sh exit ${RUN_RC} (see ${RUN_OUT})"
            count_failure
            continue
        fi
        in_sync="$(summary_number "In sync" "$RUN_OUT")"
        drifted="$(summary_number "Drifted" "$RUN_OUT")"
        label="OK"
        [[ "${drifted:-0}" == "0" ]] || label="DRIFT"
        report "$label" "$name" "in sync ${in_sync:-?}, drifted ${drifted:-?}"
    done
    finish "${#SELECTED[@]}"
}

# Runs site_preflight.sh on each selected project and reports whether verify passes after the
# update.
cmd_preflight() {
    local name drifted baseline after changed
    local flags=()
    require_master
    require_script "$PREFLIGHT_SH"
    select_projects
    if (( ARG_SKIP_BASELINE )); then
        flags+=(--skip-baseline)
    fi
    for name in "${SELECTED[@]}"; do
        locate_project "$name" || { count_failure; continue; }
        project_pack_args "$name"
        run_logged "$name" preflight "$PREFLIGHT_SH" \
            --master-config "$ARG_MASTER" --profile "${PROJECT_PROFILE[$name]}" --target "$PROJECT_DIR" \
            "${PACK_ARGS[@]+"${PACK_ARGS[@]}"}" \
            "${flags[@]+"${flags[@]}"}"
        drifted="$(summary_number "Drifted" "$RUN_OUT")"
        baseline="$(summary_text "Baseline verify" "$RUN_OUT")"
        after="$(summary_text "Verify after" "$RUN_OUT")"
        changed="$(grep -c -E '^    (Files |Only in )' "$RUN_OUT" || true)"
        if (( RUN_RC != 0 )) || [[ "$after" != "PASS" ]]; then
            report FAIL "$name" "drifted ${drifted:-?}, would change ${changed} file(s), baseline ${baseline:-?}, after ${after:-?} (see ${RUN_OUT})"
            count_failure
        else
            report PASS "$name" "drifted ${drifted:-?}, would change ${changed} file(s), baseline ${baseline:-?}, after ${after:-?}"
        fi
    done
    finish "${#SELECTED[@]}"
}

# Runs site_verify.sh on each selected project and reports its PASS and FAIL lines.
cmd_verify() {
    local name results
    local flags=()
    require_script "$VERIFY_SH"
    select_projects
    if (( ARG_INSTALL )); then
        flags+=(--install)
    fi
    for name in "${SELECTED[@]}"; do
        locate_project "$name" || { count_failure; continue; }
        run_logged "$name" verify "$VERIFY_SH" --target "$PROJECT_DIR" "${flags[@]+"${flags[@]}"}"
        results="$(grep -E '^  (PASS|FAIL)  ' "$RUN_OUT" | sed 's/^  //; s/  */ /g' | paste -sd',' - | sed 's/,/, /g')" || true
        if (( RUN_RC != 0 )); then
            report FAIL "$name" "${results:-no result lines} (see ${RUN_OUT})"
            count_failure
        else
            report PASS "$name" "${results:-no result lines}"
        fi
    done
    finish "${#SELECTED[@]}"
}

# Runs site_update.sh on one project with its output on the terminal. --apply
# writes; without it the run is a dry run.
cmd_update() {
    local args=()
    require_master
    require_script "$UPDATE_SH"
    (( ${#ARG_NAMES[@]} == 1 )) || die "'update' takes exactly one PROJECT (see: site.sh projects)"
    select_projects
    locate_project "${SELECTED[0]}" || exit 1
    project_pack_args "${SELECTED[0]}"
    args=(--master-config "$ARG_MASTER" --profile "${PROJECT_PROFILE[${SELECTED[0]}]}" --target "$PROJECT_DIR" "${PACK_ARGS[@]+"${PACK_ARGS[@]}"}")
    if (( ARG_APPLY )); then
        args+=(--apply)
    fi
    if (( ARG_ALLOW_DIRTY )); then
        args+=(--allow-dirty)
    fi
    "$UPDATE_SH" "${args[@]}"
}

# Starts site_serve.sh for the projects named, or for every project when none is named; --list only prints
# which projects qualify. site_serve.sh runs in place of this script, so Ctrl-C reaches it.
cmd_serve() {
    local args=()
    require_script "$SERVE_SH"
    select_projects
    if (( ARG_LIST )); then
        args+=(--list)
    fi
    if (( ${#ARG_NAMES[@]} > 0 )); then
        args+=("${SELECTED[@]}")
    fi
    exec "$SERVE_SH" "${args[@]+"${args[@]}"}"
}

# Runs site_inspect.sh for each project named; the report and the file list go to logs/shared/inspect/.
cmd_inspect() {
    local name
    require_script "$INSPECT_SH"
    (( ${#ARG_NAMES[@]} >= 1 )) || die "'inspect' takes one or more PROJECT (see: site.sh projects)"
    select_projects
    for name in "${SELECTED[@]}"; do
        locate_project "$name" || { count_failure; continue; }
        "$INSPECT_SH" "$name" || count_failure
    done
    if (( FAILED > 0 )); then
        echo "${FAILED} of ${#SELECTED[@]} failed"
        exit 1
    fi
}

# Runs site_css_check.sh with the mode and the one project named, with its output on the terminal. record builds the
# project and stores the hashes of its CSS; compare builds again and reports any difference.
cmd_csscheck() {
    local mode
    require_script "$CSS_CHECK_SH"
    (( ${#ARG_NAMES[@]} == 2 )) || die "'csscheck' takes record|compare and one PROJECT (see: site.sh help)"
    mode="${ARG_NAMES[0]}"
    [[ "$mode" == record || "$mode" == compare ]] || die "'csscheck' takes record or compare, not '${mode}'"
    ARG_NAMES=("${ARG_NAMES[1]}")
    select_projects
    locate_project "${SELECTED[0]}" || exit 1
    exec "$CSS_CHECK_SH" "$mode" "${SELECTED[0]}"
}

# Lists the pack files that two profiles hold in different versions and the tokens a pack reads that its seed does not
# define (pack_check.py profiles, then tokens); exits 1 when either finds one.
cmd_packs() {
    local rc=0
    require python3
    (( ${#ARG_NAMES[@]} == 0 )) || die "'packs' takes no PROJECT (see: site.sh help)"
    require_master
    python3 -I "$PACK_CHECK_PY" profiles --master-config "$ARG_MASTER" || rc=1
    python3 -I "$PACK_CHECK_PY" tokens --master-config "$ARG_MASTER" || rc=1
    exit "$rc"
}

# Runs site_images.py over the projects named, or over every project when none is named: it converts their PNG and
# JPEG images to WebP and rewrites the references. Without --apply it writes only its report; --max-edge and
# --quality are passed through. The report path is printed by the script.
cmd_images() {
    local name
    local args=()
    require python3
    [[ -f "$IMAGES_PY" ]] || die "missing: $IMAGES_PY"
    select_projects
    for name in "${SELECTED[@]}"; do
        locate_project "$name" || { count_failure; continue; }
        args+=(--target "$PROJECT_DIR")
    done
    if (( FAILED > 0 )); then
        echo "${FAILED} of ${#SELECTED[@]} failed"
        exit 1
    fi
    if (( ARG_APPLY )); then
        args+=(--apply)
    fi
    if [[ -n "$ARG_MAX_EDGE" ]]; then
        args+=(--max-edge "$ARG_MAX_EDGE")
    fi
    if [[ -n "$ARG_QUALITY" ]]; then
        args+=(--quality "$ARG_QUALITY")
    fi
    exec python3 -I "$IMAGES_PY" "${args[@]}"
}

# Copies the master config to the directory named by the one positional word.
# An existing path is never overwritten.
cmd_scratch() {
    local dir
    (( ${#ARG_NAMES[@]} == 1 )) || die "'scratch' takes exactly one DIR"
    dir="${ARG_NAMES[0]}"
    [[ ! -e "$dir" ]] || die "already exists: ${dir}"
    mkdir -p -- "$dir"
    tar -C "$MASTER_CONFIG" -cf - . | tar -C "$dir" -xf -
    echo "scratch master config: ${dir}"
    echo "use it with: site.sh drift|preflight|update --master-config ${dir}"
}

(( $# >= 1 )) || { usage; exit 1; }
COMMAND_NAME="$1"
shift

case "$COMMAND_NAME" in
    help|-h|--help)
        usage ;;
    projects)
        not_root projects
        parse_args projects "$@"
        (( ${#ARG_NAMES[@]} == 0 )) || die "'projects' takes no arguments (see: site.sh help)"
        cmd_projects ;;
    status|drift|preflight|verify|update|serve|packs|inspect|csscheck|images|scratch)
        not_root "$COMMAND_NAME"
        parse_args "$COMMAND_NAME" "$@"
        "cmd_${COMMAND_NAME}" ;;
    *)
        die "unknown command '${COMMAND_NAME}' (see: site.sh help)" ;;
esac
