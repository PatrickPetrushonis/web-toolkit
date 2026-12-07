#!/usr/bin/env bash
# astro_sass_patch.sh
#
# Declares the `sass` package in the astro-static profile and in the one
# astro-static project, and removes `sass-embedded` from that project:
#
#   <profiles>/astro-static/package.json   devDependencies gains
#                                          "sass": "<range>" before "typescript"
#   <project>/package.json                 devDependencies loses "sass-embedded"
#                                          and gains "sass": "<range>" in the
#                                          same place
#
# The range is read from devDependencies.sass of the vite-react-themed profile
# at run time, so all profiles that declare sass name one range. The project's
# package-lock.json and node_modules change only when `npm install` runs after
# this script; this script writes the two package.json files and nothing else.
#
# Refusals (nothing is written): a target file that is not committed and clean;
# the themed profile declares no sass; an anchor not found exactly once; a
# result that is not valid JSON or lacks the intended entries; a change that is
# in place in one file and missing in the other.
#
# Usage: astro_sass_patch.sh [--apply] [PROJECT]
#   (no flag)  dry run: prints both diffs and checks them; writes only the log.
#   --apply    writes both files when every check passes.
#   PROJECT    a name in config.sh whose profile is astro-static. With none, the
#              one project of that profile is used; zero or several is a refusal.
# Exit status: 0 when the run succeeds or the change is already in place;
# 1 on a refusal or error.
set -euo pipefail

if (( BASH_VERSINFO[0] < 4 )); then
    echo "ERROR: bash 4.0+ required (current: $BASH_VERSION)" >&2
    exit 1
fi

die() { echo "ERROR: $*" >&2; exit 1; }
require() { command -v "$1" &>/dev/null || die "'$1' not found on PATH"; }
for tool in git python3 flock tee mkdir; do
    require "$tool"
done
[[ $EUID -ne 0 ]] || die "do not run this with sudo, it writes files a normal user must own"

AS_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
AS_SELF="$AS_SCRIPT_DIR/astro_sass_patch.sh"
AS_PROFILE="astro-static"
AS_SOURCE_PROFILE="vite-react-themed"

[[ -f "$AS_SCRIPT_DIR/config.sh" ]] || die "missing config: $AS_SCRIPT_DIR/config.sh"
# config.sh expects SCRIPTS_DIR and defines TOOLKIT_ROOT, MASTER_CONFIG,
# PROJECTS_DIR, PROJECTS and PROJECT_PROFILE; it is sourced at top level with
# -u off because its variables are not known to this script.
SCRIPTS_DIR="$AS_SCRIPT_DIR"
set +u
# shellcheck source=/dev/null
source "$AS_SCRIPT_DIR/config.sh"
set -u
declare -p PROJECTS &>/dev/null || die "config.sh defines no PROJECTS array"
[[ "$(declare -p PROJECT_PROFILE 2>/dev/null)" == "declare -A"* ]] || die "PROJECT_PROFILE is not an associative array"
[[ -n "${MASTER_CONFIG:-}" && -n "${PROJECTS_DIR:-}" && -n "${TOOLKIT_ROOT:-}" ]] \
    || die "config.sh does not define MASTER_CONFIG, PROJECTS_DIR and TOOLKIT_ROOT"

AS_LOG_DIR="$TOOLKIT_ROOT/logs/shared"
AS_LOG_FILE="$AS_LOG_DIR/astro_sass_patch.log"
AS_APPLY=0
AS_PROJECT=""

# Prints the usage text.
usage() {
    sed -n '2,/^set -euo pipefail/p' "$AS_SELF" | sed -e '/^set -euo pipefail/d' -e 's/^# \{0,1\}//'
}

# Sets AS_PROJECT to the argument $1 when given, else to the one project whose
# profile is astro-static. Refuses an unknown project, one of another profile,
# and zero or several candidates.
choose_project() {
    local given="$1" name
    local -a candidates=()
    AS_PROJECT=""
    if [[ -n "$given" ]]; then
        [[ -n "${PROJECT_PROFILE[$given]:-}" ]] || die "$given is not in PROJECT_PROFILE"
        [[ "${PROJECT_PROFILE[$given]}" == "$AS_PROFILE" ]] || die "$given has profile ${PROJECT_PROFILE[$given]}, not $AS_PROFILE"
        AS_PROJECT="$given"
        return
    fi
    for name in "${PROJECTS[@]}"; do
        [[ "${PROJECT_PROFILE[$name]:-}" == "$AS_PROFILE" ]] && candidates+=("$name")
    done
    (( ${#candidates[@]} == 1 )) || die "${#candidates[@]} projects have profile $AS_PROFILE; name one"
    AS_PROJECT="${candidates[0]}"
}

# Refuses unless file $2 in repository $1 is tracked and has no change.
# Arguments: repository directory, path relative to it.
require_committed_clean() {
    local repo="$1" rel="$2"
    git -C "$repo" ls-files --error-unmatch -- "$rel" &>/dev/null || die "$repo/$rel is not tracked"
    [[ -z "$(git -C "$repo" status --porcelain -- "$rel")" ]] || die "$repo/$rel has uncommitted changes"
}

# Plans (and with AS_APPLY=1 writes) the two package.json edits. All anchors
# are checked before anything is written. Arguments: themed profile file,
# astro-static profile file, project file, apply flag.
run_patch() {
    python3 -I - "$1" "$2" "$3" "$4" <<'PY'
import difflib
import json
import os
import re
import sys

themed_path, profile_path, site_path, apply = sys.argv[1:5]
apply = apply == "1"


def fail(message: str) -> None:
    sys.exit(f"ERROR: {message}")


def load(path: str) -> tuple[str, dict]:
    text = open(path, encoding="utf-8").read()
    try:
        return text, json.loads(text)
    except json.JSONDecodeError as exc:
        fail(f"{path} is not valid JSON: {exc}")


_, themed = load(themed_path)
rng = themed.get("devDependencies", {}).get("sass")
if not isinstance(rng, str) or not rng:
    fail(f"{themed_path} declares no devDependencies.sass")

profile_text, profile = load(profile_path)
site_text, site = load(site_path)
profile_dev = profile.get("devDependencies", {})
site_dev = site.get("devDependencies", {})

profile_done = profile_dev.get("sass") == rng
site_done = site_dev.get("sass") == rng and "sass-embedded" not in site_dev
if profile_done and site_done:
    print(f"already in place: sass {rng} in the profile and the project")
    sys.exit(0)
if profile_done != site_done:
    fail("the change is in place in one file and missing in the other; nothing written")
if "sass" in profile_dev or "sass-embedded" in profile_dev:
    fail(f"{profile_path} declares a Sass package that is not sass {rng}")
if "sass" in site_dev or "sass" in site.get("dependencies", {}):
    fail(f"{site_path} declares sass with another range or section")
if "sass-embedded" not in site_dev:
    fail(f"{site_path} declares no devDependencies.sass-embedded")

anchor = re.compile(r'(?m)^    "typescript": ')
sass_line = f'    "sass": "{rng}",\n'
embedded = re.compile(r'(?m)^    "sass-embedded": "[^"]+",\n')

for label, text, rx in (("profile typescript", profile_text, anchor), ("project typescript", site_text, anchor), ("project sass-embedded", site_text, embedded)):
    found = len(rx.findall(text))
    if found != 1:
        fail(f"anchor '{label}' occurs {found} times, not once; nothing written")

new_profile = anchor.sub(lambda m: sass_line + m.group(0), profile_text, count=1)
new_site = embedded.sub("", site_text, count=1)
new_site = anchor.sub(lambda m: sass_line + m.group(0), new_site, count=1)

for label, text in (("profile", new_profile), ("project", new_site)):
    try:
        data = json.loads(text)
    except json.JSONDecodeError as exc:
        fail(f"the new {label} file is not valid JSON: {exc}")
    dev = data["devDependencies"]
    if dev.get("sass") != rng or "sass-embedded" in dev:
        fail(f"the new {label} file lacks the intended entries")

for label, path, old, new in (("profile", profile_path, profile_text, new_profile), ("project", site_path, site_text, new_site)):
    print(f"--- {label}: {path}")
    for line in difflib.unified_diff(old.splitlines(), new.splitlines(), lineterm="", n=1):
        print(line)

if apply:
    for path, new in ((profile_path, new_profile), (site_path, new_site)):
        tmp = path + ".tmp"
        with open(tmp, "w", encoding="utf-8") as handle:
            handle.write(new)
        os.replace(tmp, path)
    print(f"wrote both files: sass {rng}")
else:
    print("dry run: nothing written")
PY
}

run_all() {
    local profile_rel="configs/base/profiles/$AS_PROFILE/package.json"
    local themed_file="$MASTER_CONFIG/profiles/$AS_SOURCE_PROFILE/package.json"
    local profile_file="$MASTER_CONFIG/profiles/$AS_PROFILE/package.json"
    local site_dir="$PROJECTS_DIR/$AS_PROJECT"
    [[ -f "$themed_file" ]] || die "missing: $themed_file"
    [[ -f "$profile_file" ]] || die "missing: $profile_file"
    [[ -f "$site_dir/package.json" ]] || die "missing: $site_dir/package.json"
    require_committed_clean "$TOOLKIT_ROOT" "$profile_rel"
    require_committed_clean "$site_dir" "package.json"
    run_patch "$themed_file" "$profile_file" "$site_dir/package.json" "$AS_APPLY"
}

while (( $# > 0 )); do
    case "$1" in
        --apply) AS_APPLY=1; shift ;;
        -h|--help) usage; exit 0 ;;
        -*) usage; exit 1 ;;
        *) break ;;
    esac
done
(( $# <= 1 )) || { usage; exit 1; }

choose_project "${1:-}"
mkdir -p -- "$AS_LOG_DIR"
exec 9> "$AS_LOG_DIR/.astro_sass_patch.lock"
flock -n 9 || die "another astro_sass_patch run is active"

{
    echo "== $(date '+%Y-%m-%d %H:%M:%S') astro_sass_patch.sh $AS_PROJECT apply=$AS_APPLY"
    run_all
} 2>&1 | tee -a "$AS_LOG_FILE"
