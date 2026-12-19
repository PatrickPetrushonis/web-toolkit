#!/usr/bin/env bash
# shared_audit.sh PHASE
#
# Read-only audit of the web projects registered in config.sh. It finds files
# that several projects hold identically (candidates for the profile) and
# lists the tools each project declares and has installed.
#
# Phases:
#   inventory  list every tracked file of each project's committed HEAD and of
#              each profile directory in web-toolkit's committed HEAD, with
#              sha256 and a whitespace-normalized sha256; read the tool
#              versions and each profile's always_copy list
#   files      group files held by 2 or more projects (needs a fresh inventory)
#   diverge    for each path that 2 or more projects hold with different
#              bytes, write a diff against the most common variant and say
#              whether the variants differ only in literals (diverge.tsv,
#              diverge/*.diff)
#   config     for each line-set file (.gitignore), list every non-blank line
#              with the projects that hold it (config_lines.md,
#              config_lines.tsv)
#   report     write shared_candidates.md and shared_candidates.tsv
#   all        inventory, files, diverge, config, report
#
# A project's uncommitted changes never enter a result: files come from HEAD.
# The tool versions come from package.json at HEAD (declared) and from the
# working tree's node_modules (installed).
#
# Output: web-toolkit/logs/shared/ (gitignored). It writes nothing under a
# project. The report files contain no timestamp, so a second run over the same
# commits is byte-identical; the log carries the times.
#
# Limits:
#   - Normalization is line endings, trailing whitespace and trailing blank
#     lines. A difference only in comments is not identical here.
#   - package-lock.json is skipped.
#   - The profile manifests are read as {"always_copy": ["path", ...]}; an
#     entry that is not a string is counted and logged, not used.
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
for tool in git jq sha256sum python3 flock sort awk sed cut; do
    require "$tool"
done

# The logs stay user-owned, so a run under sudo is refused.
if [[ $EUID -eq 0 ]]; then
    die "do not run this with sudo; it writes logs a normal user needs to own."
fi

SA_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SA_TOOLKIT_DIR="$(cd "$SA_SCRIPT_DIR/.." && pwd)"
SA_PROJECTS_ROOT="$(cd "$SA_TOOLKIT_DIR/.." && pwd)"
SA_PROFILES_REL="configs/base/profiles"
SA_OUT_DIR="$SA_TOOLKIT_DIR/logs/shared"
SA_LOG_FILE="$SA_OUT_DIR/shared_audit.log"
SA_HELPER="$SA_SCRIPT_DIR/shared_audit_files.py"
SA_SELF="$SA_SCRIPT_DIR/shared_audit.sh"
SA_CONFIG_FILE="$SA_SCRIPT_DIR/config.sh"

[[ -f "$SA_HELPER" ]] || die "missing helper: $SA_HELPER"
[[ -f "$SA_CONFIG_FILE" ]] || die "missing config: $SA_CONFIG_FILE"

# config.sh is the toolkit's registry (site.sh reads it the same way). It is
# sourced at top level so its associative array stays global, with -u off
# because its variables are not known to this script.
set +u
# shellcheck source=/dev/null
source "$SA_CONFIG_FILE"
set -u
declare -p PROJECTS &>/dev/null || die "$SA_CONFIG_FILE defines no PROJECTS array"
declare -p PROJECT_PROFILE &>/dev/null || die "$SA_CONFIG_FILE defines no PROJECT_PROFILE array"
[[ "$(declare -p PROJECT_PROFILE)" == "declare -A"* ]] || die "PROJECT_PROFILE is not an associative array"
(( ${#PROJECTS[@]} > 0 )) || die "PROJECTS is empty"

# Counters, each with its own meaning (printed in the summary).
SA_COUNT_PROJECTS=0        # projects read
SA_COUNT_PROJECTS_SKIPPED=0  # projects with no directory or no commit
SA_COUNT_FILES=0           # files listed
SA_COUNT_TEXT=0            # files normalized as text
SA_COUNT_SKIPPED_PATHS=0   # files skipped (tab or newline in the path)
SA_COUNT_MANIFEST_WARN=0   # manifest problems (missing file, non-string entry)

# Prints the usage text.
usage() {
    sed -n '2,/^set -euo pipefail/p' "$SA_SELF" | sed -e '/^set -euo pipefail/d' -e 's/^# \{0,1\}//'
}

# Returns 0 when a path holds text that is normalized before hashing.
# A file with another name is hashed as bytes.
is_text() {
    case "${1##*/}" in
        *.scss|*.css|*.ts|*.tsx|*.js|*.mjs|*.cjs|*.json|*.md|*.html|*.yml|*.yaml|*.sh|*.py|*.txt|*.svg|*.xml|*.toml) return 0 ;;
        .nvmrc|.gitignore|CNAME) return 0 ;;
    esac
    return 1
}

# Reads stdin, writes stdout: line endings to LF, trailing whitespace removed,
# trailing blank lines removed.
normalize() {
    sed -e 's/\r$//' -e 's/[ \t]*$//' | awk 'NF { for (i = 0; i < blank; i++) print ""; blank = 0; print; next } { blank++ }'
}

# Appends one inventory row. Arguments: label, git directory, path in the
# repository, blob id, path to record.
# Sets nothing; adds to SA_COUNT_FILES, SA_COUNT_TEXT and the inventory file.
add_row() {
    local label="$1" gitdir="$2" blob="$3" path="$4"
    local size sha nsha
    size="$(git -C "$gitdir" cat-file -s "$blob")"
    sha="$(git -C "$gitdir" cat-file blob "$blob" | sha256sum | cut -d' ' -f1)"
    if is_text "$path"; then
        nsha="$(git -C "$gitdir" cat-file blob "$blob" | normalize | sha256sum | cut -d' ' -f1)"
        SA_COUNT_TEXT=$(( SA_COUNT_TEXT + 1 ))
    else
        nsha="$sha"
    fi
    printf '%s\t%s\t%s\t%s\t%s\n' "$label" "$path" "$size" "$sha" "$nsha" >> "$SA_TMP_INVENTORY"
    SA_COUNT_FILES=$(( SA_COUNT_FILES + 1 ))
}

# Lists the blobs of one tree and adds a row for each.
# Arguments: label, git directory, path prefix inside the repository ("" for all).
list_tree() {
    local label="$1" gitdir="$2" prefix="$3"
    local listing entry meta path mode type blob
    listing="$(mktemp)"
    if [[ -n "$prefix" ]]; then
        git -C "$gitdir" ls-tree -r -z HEAD -- "$prefix" > "$listing"
    else
        git -C "$gitdir" ls-tree -r -z HEAD > "$listing"
    fi
    while IFS= read -r -d '' entry; do
        meta="${entry%%$'\t'*}"
        path="${entry#*$'\t'}"
        read -r mode type blob <<< "$meta"
        [[ "$type" == blob && "$mode" != 120000 ]] || continue
        path="${path#"$prefix"}"
        [[ "${path##*/}" == package-lock.json ]] && continue
        if [[ "$path" == *$'\t'* || "$path" == *$'\n'* ]]; then
            echo "SKIP (tab or newline in path): $label"
            SA_COUNT_SKIPPED_PATHS=$(( SA_COUNT_SKIPPED_PATHS + 1 ))
            continue
        fi
        add_row "$label" "$gitdir" "$blob" "$path"
    done < "$listing"
    rm -f -- "$listing"
}

# Prints the declared version of a package in package.json at HEAD, or "-".
# Arguments: git directory, package name.
declared_version() {
    local gitdir="$1" name="$2" value
    value="$(git -C "$gitdir" show HEAD:package.json 2>/dev/null \
        | jq -r --arg n "$name" '.devDependencies[$n] // .dependencies[$n] // "-"' 2>/dev/null)" || true
    echo "${value:--}"
}

# Prints the installed version of a package from the working tree, or "-".
# Arguments: project directory, package name.
installed_version() {
    local dir="$1" name="$2" value
    [[ -f "$dir/node_modules/$name/package.json" ]] || { echo "-"; return; }
    value="$(jq -r '.version // "-"' "$dir/node_modules/$name/package.json" 2>/dev/null)" || true
    echo "${value:--}"
}

# Reads one project: HEAD, files and tools. Skips (logged) a project with no
# directory or no commit. Adds rows to the temporary inventory, heads and tools.
inventory_project() {
    local name="$1" dir="$SA_PROJECTS_ROOT/$1" head profile
    if [[ ! -d "$dir" ]] || ! head="$(git -C "$dir" rev-parse --verify HEAD 2>/dev/null)"; then
        echo "SKIP (no directory or no commit): $name"
        SA_COUNT_PROJECTS_SKIPPED=$(( SA_COUNT_PROJECTS_SKIPPED + 1 ))
        return
    fi
    profile="${PROJECT_PROFILE[$name]:-}"
    [[ -n "$profile" ]] || die "PROJECT_PROFILE has no entry for $name"
    printf '%s\t%s\n' "$name" "$head" >> "$SA_TMP_HEADS"
    list_tree "$name" "$dir" ""
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$name" "$profile" \
        "$(declared_version "$dir" typescript)" "$(installed_version "$dir" typescript)" \
        "$(declared_version "$dir" sass)" "$(installed_version "$dir" sass)" \
        "$(declared_version "$dir" @fontsource/oxygen)" >> "$SA_TMP_TOOLS"
    SA_COUNT_PROJECTS=$(( SA_COUNT_PROJECTS + 1 ))
    echo "read $name"
}

# Reads each profile directory of web-toolkit's HEAD as a pseudo-project named
# profile:<name>, and writes its always_copy paths to the temporary manifests.
inventory_profiles() {
    local head listing prof manifest bad
    head="$(git -C "$SA_TOOLKIT_DIR" rev-parse --verify HEAD)" || die "web-toolkit has no commit"
    printf 'web-toolkit\t%s\n' "$head" >> "$SA_TMP_HEADS"
    listing="$(git -C "$SA_TOOLKIT_DIR" ls-tree -d --name-only HEAD "$SA_PROFILES_REL/")"
    while IFS= read -r prof; do
        [[ -n "$prof" ]] || continue
        prof="${prof##*/}"
        list_tree "profile:$prof" "$SA_TOOLKIT_DIR" "$SA_PROFILES_REL/$prof/"
        if ! manifest="$(git -C "$SA_TOOLKIT_DIR" show "HEAD:$SA_PROFILES_REL/$prof/manifest.json" 2>/dev/null)"; then
            echo "WARN: profile $prof has no manifest.json"
            SA_COUNT_MANIFEST_WARN=$(( SA_COUNT_MANIFEST_WARN + 1 ))
            continue
        fi
        jq -r --arg p "$prof" '(.always_copy // [])[] | select(type == "string") | [$p, .] | @tsv' <<< "$manifest" \
            >> "$SA_TMP_MANIFESTS" || die "manifest of profile $prof is not valid JSON"
        bad="$(jq -r '[(.always_copy // [])[] | select(type != "string")] | length' <<< "$manifest")"
        if (( bad > 0 )); then
            echo "WARN: profile $prof lists $bad always_copy entries that are not strings"
            SA_COUNT_MANIFEST_WARN=$(( SA_COUNT_MANIFEST_WARN + bad ))
        fi
        echo "read profile:$prof"
    done <<< "$listing"
}

# Writes the inventory files. Output files are replaced as a set only after
# every project has been read.
phase_inventory() {
    local name
    SA_TMP_INVENTORY="$(mktemp)"; SA_TMP_HEADS="$(mktemp)"
    SA_TMP_TOOLS="$(mktemp)"; SA_TMP_MANIFESTS="$(mktemp)"
    trap 'rm -f -- "$SA_TMP_INVENTORY" "$SA_TMP_HEADS" "$SA_TMP_TOOLS" "$SA_TMP_MANIFESTS"' EXIT
    for name in "${PROJECTS[@]}"; do
        inventory_project "$name"
    done
    inventory_profiles
    (( SA_COUNT_PROJECTS > 0 )) || die "no project could be read"
    LC_ALL=C sort -t $'\t' -k1,1 -k2,2 "$SA_TMP_INVENTORY" > "$SA_OUT_DIR/inventory.tsv"
    LC_ALL=C sort "$SA_TMP_HEADS" > "$SA_OUT_DIR/heads.tsv"
    LC_ALL=C sort "$SA_TMP_TOOLS" > "$SA_OUT_DIR/tools.tsv"
    LC_ALL=C sort "$SA_TMP_MANIFESTS" > "$SA_OUT_DIR/manifests.tsv"
    # Outputs of later phases describe the previous inventory; remove them so a
    # report can never mix two inventories.
    rm -f -- "$SA_OUT_DIR"/files_exact.tsv "$SA_OUT_DIR"/files_normalized.tsv \
        "$SA_OUT_DIR"/diverge.tsv "$SA_OUT_DIR"/config_lines.md "$SA_OUT_DIR"/config_lines.tsv \
        "$SA_OUT_DIR"/shared_candidates.md "$SA_OUT_DIR"/shared_candidates.tsv \
        "$SA_OUT_DIR"/diverge/*.diff
}

# Refuses to continue when the inventory is missing or its commits no longer
# match the projects' current HEADs, or a registered project is absent from it.
require_fresh_inventory() {
    local name head recorded
    local inventory_cmd="bash $SA_SELF inventory"
    [[ -f "$SA_OUT_DIR/heads.tsv" && -f "$SA_OUT_DIR/inventory.tsv" ]] \
        || die "no inventory. Run: $inventory_cmd"
    while IFS=$'\t' read -r name recorded; do
        if [[ "$name" == web-toolkit ]]; then
            head="$(git -C "$SA_TOOLKIT_DIR" rev-parse --verify HEAD)"
        else
            head="$(git -C "$SA_PROJECTS_ROOT/$name" rev-parse --verify HEAD 2>/dev/null)" || head="missing"
        fi
        [[ "$head" == "$recorded" ]] || die "the inventory is stale for $name. Run: $inventory_cmd"
    done < "$SA_OUT_DIR/heads.tsv"
    for name in "${PROJECTS[@]}"; do
        if [[ -d "$SA_PROJECTS_ROOT/$name" ]] && ! grep -q -P "^\Q$name\E\t" "$SA_OUT_DIR/heads.tsv"; then
            die "$name is registered and missing from the inventory. Run: $inventory_cmd"
        fi
    done
}

# Runs the helper's files command after checking that the inventory is fresh.
phase_files() {
    require_fresh_inventory
    python3 -I "$SA_HELPER" files --dir "$SA_OUT_DIR"
}

# Runs the helper's diverge command after checking that the inventory is fresh.
phase_diverge() {
    require_fresh_inventory
    python3 -I "$SA_HELPER" diverge --dir "$SA_OUT_DIR" --root "$SA_PROJECTS_ROOT" --toolkit "$SA_TOOLKIT_DIR"
}

# Runs the helper's config command after checking that the inventory is fresh.
phase_config() {
    require_fresh_inventory
    python3 -I "$SA_HELPER" config --dir "$SA_OUT_DIR" --root "$SA_PROJECTS_ROOT" --toolkit "$SA_TOOLKIT_DIR"
}

# Runs the helper's report command after checking that the inventory is fresh.
phase_report() {
    require_fresh_inventory
    python3 -I "$SA_HELPER" report --dir "$SA_OUT_DIR"
}

# Prints the counters with what each means.
summary() {
    echo "--- summary"
    echo "projects read:               $SA_COUNT_PROJECTS"
    echo "projects skipped:            $SA_COUNT_PROJECTS_SKIPPED (no directory or no commit)"
    echo "files listed:                $SA_COUNT_FILES"
    echo "files normalized as text:    $SA_COUNT_TEXT"
    echo "paths skipped:               $SA_COUNT_SKIPPED_PATHS (tab or newline in the path)"
    echo "manifest warnings:           $SA_COUNT_MANIFEST_WARN"
    echo "output: $SA_OUT_DIR"
}

# Runs the phase named by $1.
run_phase() {
    case "$1" in
        inventory) phase_inventory; summary ;;
        files) phase_files ;;
        diverge) phase_diverge ;;
        config) phase_config ;;
        report) phase_report ;;
        all) phase_inventory; summary; phase_files; phase_diverge; phase_config; phase_report ;;
        *) usage; return 1 ;;
    esac
}

if (( $# != 1 )) || [[ "$1" == -h || "$1" == --help ]]; then
    usage
    [[ "${1:-}" == -h || "${1:-}" == --help ]] && exit 0
    exit 1
fi

mkdir -p -- "$SA_OUT_DIR"

# One lock for the output directory: every phase writes there.
exec 9> "$SA_OUT_DIR/.lock"
flock -n 9 || die "another shared_audit run is active"

{
    echo "== $(date '+%Y-%m-%d %H:%M:%S') shared_audit.sh $1"
    run_phase "$1"
} 2>&1 | tee -a "$SA_LOG_FILE"
