#!/usr/bin/env bash
# site_serve.sh [--list] [PROJECT...]
#
# Starts `npm run dev` in every project registered in config.sh that has
# uncommitted or untracked changes, commits not pushed to its upstream branch,
# or no upstream branch to compare with. With PROJECT names, only those
# projects are considered. Ctrl-C stops every server it started.
#
#   -l, --list   print which projects qualify and why, start nothing
#
# Each server's output goes to web-toolkit/logs/dev/PROJECT.dev.log. The
# script prints the first http URL each log shows. A busy port is not forced:
# Vite and Astro pick the next free one, and the URL printed is the real one.
#
# Limits:
#   - "Not pushed" compares HEAD with the remote-tracking branch already in
#     the clone; nothing is fetched, so a push made elsewhere is not seen.
#   - A project without node_modules is reported and skipped; nothing is
#     installed.
#   - What `npm run dev` starts is whatever the project's package.json says.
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
for tool in git npm setsid sed grep; do
    require "$tool"
done

if [[ $EUID -eq 0 ]]; then
    die "do not run this with sudo; it starts servers that write files a normal user must own."
fi

SS_SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
SS_TOOLKIT_DIR="$(cd "$SS_SCRIPT_DIR/.." && pwd)"
SS_ROOT="$(cd "$SS_TOOLKIT_DIR/.." && pwd)"
SS_LOG_DIR="$SS_TOOLKIT_DIR/logs/dev"
SS_SELF="$SS_SCRIPT_DIR/site_serve.sh"
SS_CONFIG_FILE="$SS_SCRIPT_DIR/config.sh"
SS_URL_WAIT=30   # seconds to wait for a server to print its URL

[[ -f "$SS_CONFIG_FILE" ]] || die "missing config: $SS_CONFIG_FILE"
# config.sh is the toolkit's registry; sourced with -u off because its variables are not known here.
set +u
# shellcheck source=/dev/null
source "$SS_CONFIG_FILE"
set -u
declare -p PROJECTS &>/dev/null || die "$SS_CONFIG_FILE defines no PROJECTS array"
(( ${#PROJECTS[@]} > 0 )) || die "PROJECTS is empty"

# Prints the usage text.
usage() {
    sed -n '2,/^set -euo pipefail/p' "$SS_SELF" | sed -e '/^set -euo pipefail/d' -e 's/^# \{0,1\}//'
}

LIST_ONLY=0
NAMES=()
for arg in "$@"; do
    case "$arg" in
        -h|--help) usage; exit 0 ;;
        -l|--list) LIST_ONLY=1 ;;
        --*) usage; die "unknown flag $arg" ;;
        *) NAMES+=("$arg") ;;
    esac
done

CANDIDATES=("${PROJECTS[@]}")
if (( ${#NAMES[@]} > 0 )); then
    CANDIDATES=()
    for name in "${NAMES[@]}"; do
        found=0
        for known in "${PROJECTS[@]}"; do [[ "$known" == "$name" ]] && found=1; done
        (( found )) || die "unknown project '$name' (see: site.sh projects)"
        CANDIDATES+=("$name")
    done
fi

declare -A REASON=()
SELECTED=()
SKIPPED=()

# Sets REASON[$1] and returns 0 when project $1 has changes to look at; returns 1 when it has none.
# A project that cannot be read adds a line to SKIPPED and returns 1.
classify() {
    local name="$1" dir="$SS_ROOT/$1" dirty upstream ahead parts=()
    if [[ ! -d "$dir/.git" ]]; then
        SKIPPED+=("$name: not a git work tree")
        return 1
    fi
    dirty="$(git -C "$dir" status --porcelain | wc -l)"
    (( dirty == 0 )) || parts+=("$dirty uncommitted or untracked")
    if upstream="$(git -C "$dir" rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>/dev/null)"; then
        ahead="$(git -C "$dir" rev-list --count "$upstream..HEAD")"
        (( ahead == 0 )) || parts+=("$ahead commit(s) not pushed to $upstream")
    else
        parts+=("no upstream branch")
    fi
    (( ${#parts[@]} > 0 )) || return 1
    local joined="${parts[0]}" part
    for part in "${parts[@]:1}"; do joined+="; $part"; done
    REASON[$name]="$joined"
    return 0
}

for name in "${CANDIDATES[@]}"; do
    if classify "$name"; then
        if [[ ! -d "$SS_ROOT/$name/node_modules" ]]; then
            SKIPPED+=("$name: ${REASON[$name]}, but no node_modules (run npm install there)")
        else
            SELECTED+=("$name")
        fi
    fi
done

echo "projects with changes: ${#SELECTED[@]} of ${#CANDIDATES[@]}"
for name in "${SELECTED[@]+"${SELECTED[@]}"}"; do
    printf '  %-22s %s\n' "$name" "${REASON[$name]}"
done
for line in "${SKIPPED[@]+"${SKIPPED[@]}"}"; do
    echo "  skipped  $line"
done
(( LIST_ONLY == 0 )) || exit 0
(( ${#SELECTED[@]} > 0 )) || { echo "nothing to start"; exit 0; }

mkdir -p -- "$SS_LOG_DIR"
declare -A PIDS=()

# Stops every server group this script started.
cleanup() {
    local name pid
    trap - INT TERM EXIT
    for name in "${!PIDS[@]}"; do
        pid="${PIDS[$name]}"
        kill -TERM -- "-$pid" 2>/dev/null || true
    done
    echo
    echo "stopped ${#PIDS[@]} server(s)"
}
trap cleanup INT TERM EXIT

# Starts `npm run dev` for project $1 in its own session so cleanup can stop npm and its children.
start_site() {
    local name="$1" log="$SS_LOG_DIR/$1.dev.log"
    : > "$log"
    ( cd "$SS_ROOT/$name" && exec setsid npm run dev ) > "$log" 2>&1 &
    PIDS[$name]=$!
}

for name in "${SELECTED[@]}"; do
    start_site "$name"
done

# Prints the first http URL in project $1's log, waiting up to SS_URL_WAIT seconds; prints a failure
# line when the server exits first.
report_url() {
    local name="$1" log="$SS_LOG_DIR/$1.dev.log" pid="${PIDS[$1]}" waited=0 url=""
    while (( waited < SS_URL_WAIT )); do
        url="$(sed 's/\x1b\[[0-9;]*m//g' "$log" | grep -Eo 'https?://[^ ]+' | head -n 1 || true)"
        [[ -z "$url" ]] || { printf '  %-22s %s\n' "$name" "$url"; return 0; }
        if ! kill -0 "$pid" 2>/dev/null; then
            printf '  %-22s FAILED (exited); see %s\n' "$name" "$log"
            return 1
        fi
        sleep 1
        waited=$(( waited + 1 ))
    done
    printf '  %-22s no URL after %ss; see %s\n' "$name" "$SS_URL_WAIT" "$log"
}

echo "servers (logs in $SS_LOG_DIR):"
for name in "${SELECTED[@]}"; do
    report_url "$name" || true
done

echo "Ctrl-C stops them all."
while :; do
    alive=0
    for name in "${!PIDS[@]}"; do
        kill -0 "${PIDS[$name]}" 2>/dev/null && alive=1
    done
    (( alive )) || break
    sleep 1
done
echo "every server has exited"
