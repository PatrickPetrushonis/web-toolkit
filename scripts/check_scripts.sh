#!/usr/bin/env bash
# Runs check_scripts.py over the repositories under the projects directory and writes its output to
# logs/check_scripts_<UTC time>.txt. The terminal gets the log's path and line count; the exit
# status is the checker's: 0 for no finding, 1 for a finding, 2 for a usage error.
#
#   scripts/check_scripts.sh [-r ROOT] [-q] [-h] [REPO ...]
#
#   -r   directory that holds the repositories (default: the parent of this repository)
#   -q   write the summary only
#   -h   show this help
#
# REPO is a repository directory name under ROOT or a path; without one, every repository found is
# checked. The rules and the way a script records an exception are in check_scripts.py.
set -euo pipefail

# Version and identity guards before anything else runs
if (( BASH_VERSINFO[0] < 4 )); then
    echo "ERROR: bash 4.0+ required (current: $BASH_VERSION)" >&2
    exit 1
fi

# The log is written under this repository, so a normal user needs to own it.
if [[ $EUID -eq 0 ]]; then
    echo "ERROR: do not run this with sudo, it creates files a normal user needs to own." >&2
    exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHECKER="$SCRIPT_DIR/check_scripts.py"
LOG_DIR="$SCRIPT_DIR/../logs"
ARGS=()

# Prints the usage text, which is this file's header comment.
usage() {
    sed -n '2,/^set -euo/p' "${BASH_SOURCE[0]}" | sed '$d' | sed 's/^# \{0,1\}//'
}

while getopts ':r:qh' option; do
    case "$option" in
        r) ARGS+=(-r "$OPTARG") ;;
        q) ARGS+=(-q) ;;
        h) usage; exit 0 ;;
        :) echo "ERROR: option -$OPTARG needs a value" >&2; usage >&2; exit 2 ;;
        *) echo "ERROR: unknown option -$OPTARG" >&2; usage >&2; exit 2 ;;
    esac
done
shift $(( OPTIND - 1 ))

if [[ ! -x "$CHECKER" ]]; then
    echo "ERROR: $CHECKER not found or not executable" >&2
    exit 1
fi

mkdir -p -- "$LOG_DIR"
OUT="$(cd "$LOG_DIR" && pwd)/check_scripts_$(date -u +%Y%m%dT%H%M%SZ).txt"
status=0
{ "$CHECKER" ${ARGS[@]+"${ARGS[@]}"} "$@"; } > "$OUT" || status=$?
echo "$OUT ($(wc -l < "$OUT") lines)"
exit "$status"
