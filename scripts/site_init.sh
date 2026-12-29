#!/usr/bin/env bash
# Scaffolds a new project and brings it into exact parity with a single
# profile under a master config. See README.md "Master/child
# relationship" for the zero-drift-per-profile policy this enforces,
# and for how site_init.sh relates to site_update.sh and site_convert.sh.
set -euo pipefail

if (( BASH_VERSINFO[0] < 4 )); then
    echo "ERROR: bash 4.0+ required (current: $BASH_VERSION)" >&2
    exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/lib/common.sh"

# Prints the usage text.
usage() {
    cat <<'EOF'
Usage: site_init.sh --master-config <dir> --profile <name> --target <dir> [--pack <name>]... [--apply]

  -m, --master-config <dir>  Directory holding profiles (expects
                          <dir>/profiles/<name>/). Exactly one - there
                          is a single source of truth, not a stack.
  -p, --profile <name>        Which profile to apply (e.g. vite-react,
                          astro-static). Exactly one - profiles are
                          never mixed.
  -t, --target <dir>         Where to scaffold the project. A directory that
                          does not exist is created. An existing directory
                          must hold no package.json; scaffolded files
                          whose names already exist in it are kept as
                          they are and skipped. A directory that holds a
                          package.json is an existing project: use
                          site_update.sh.
  -P, --pack <name>          A pack the profile defines in manifest.json
                          ("packs"), applied with the profile. Repeatable.
  -a, --apply                Actually write changes. Without this flag,
                          site_init.sh reports what it would do and exits.
EOF
}

MASTER_CONFIG=""
PROFILE=""
TARGET_DIR=""
DRY_RUN=1
TARGET_EXISTS=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        -m|--master-config)
            reject_if_already_set MASTER_CONFIG "--master-config given more than once - exactly one master config, not a stack"
            # shellcheck disable=SC2034  # read by resolve_profile_dir in lib/common.sh
            MASTER_CONFIG="$2"; shift 2 ;;
        -p|--profile)
            reject_if_already_set PROFILE "--profile given more than once - profiles are never mixed"
            PROFILE="$2"; shift 2 ;;
        -P|--pack)    add_pack "$2"; shift 2 ;;
        -t|--target)  TARGET_DIR="$2"; shift 2 ;;
        -a|--apply)   DRY_RUN=0; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "ERROR: unknown argument: $1" >&2; usage; exit 1 ;;
    esac
done

resolve_profile_dir
[[ -z "$TARGET_DIR" ]] && { echo "ERROR: --target is required" >&2; exit 1; }
if [[ -e "$TARGET_DIR" ]]; then
    [[ -d "$TARGET_DIR" ]] || { echo "ERROR: target exists and is not a directory: $TARGET_DIR" >&2; exit 1; }
    [[ -e "${TARGET_DIR}/package.json" ]] && { echo "ERROR: target already holds a project (package.json found): $TARGET_DIR (use site_update.sh, not site_init.sh, on an existing project)" >&2; exit 1; }
    TARGET_EXISTS=1
fi

init_log_file "$(target_name "$TARGET_DIR").init.log"
acquire_target_lock "$TARGET_DIR"

check_node_version 20

MANIFEST="${PROFILE_DIR}/manifest.json"
[[ -f "$MANIFEST" ]] || { log_error "manifest.json not found in profile: $PROFILE_DIR"; exit 1; }
jq empty "$MANIFEST" || { log_error "manifest.json is not valid JSON: $MANIFEST"; exit 1; }

# The scaffold command is profile-declared, not hardcoded - a Vite
# React profile and an Astro profile use different scaffolding tools
# entirely, so this can't be one fixed npm-create invocation the way
# it was before profiles existed.
SCAFFOLD_CMD="$(jq -r '.scaffold_command // empty' "$MANIFEST")"
if [[ -z "$SCAFFOLD_CMD" ]]; then
    log_error "manifest.json has no scaffold_command: $MANIFEST"
    exit 1
fi
# Run as an argv array, not through eval: the target path can hold spaces
# or shell metacharacters. The command's words are split on whitespace, so
# an argument in scaffold_command must not itself contain a space.
# create-vite 9.3.4 created an absolute --target under the current
# directory (observed), so the scaffold runs from the target's parent with
# the target's own name.
TARGET_PARENT="$(cd "$(dirname -- "$TARGET_DIR")" 2>/dev/null && pwd)" || {
    log_error "parent directory of --target does not exist: $(dirname -- "$TARGET_DIR")"
    exit 1
}
TARGET_NAME="$(basename -- "$TARGET_DIR")"
read -r -a SCAFFOLD_ARGV <<< "$SCAFFOLD_CMD"
for i in "${!SCAFFOLD_ARGV[@]}"; do
    SCAFFOLD_ARGV[i]="${SCAFFOLD_ARGV[i]//\{target\}/$TARGET_NAME}"
done

# Scaffolds into a staging directory beside the target, then moves each
# scaffolded entry into the existing target. An entry whose name already
# exists in the target is kept as it is, logged as skipped and discarded
# with the staging directory. Sets STAGE_MOVED and STAGE_SKIPPED. A failed
# run leaves the staging directory in place and logs its path.
scaffold_into_existing() {
    STAGE_MOVED=0; STAGE_SKIPPED=0
    local stage entry name
    stage="$(mktemp -d "${TARGET_PARENT}/.${TARGET_NAME}.init-stage.XXXXXX")"
    ( cd "$stage" && "${SCAFFOLD_ARGV[@]}" )
    if [[ ! -d "${stage}/${TARGET_NAME}" ]]; then
        log_error "scaffold produced no directory named ${TARGET_NAME} in: $stage"
        exit 1
    fi
    # A failure inside < <(...) is not visible to set -e (see lib/common.sh);
    # the directory was verified above, so find has nothing to fail on.
    while IFS= read -r -d '' entry; do
        name="$(basename -- "$entry")"
        if [[ -e "${TARGET_DIR}/${name}" || -L "${TARGET_DIR}/${name}" ]]; then
            log_info "SKIPPING (already exists in target): $name"
            STAGE_SKIPPED=$(( STAGE_SKIPPED + 1 ))
        else
            mv -- "$entry" "${TARGET_DIR}/${name}"
            STAGE_MOVED=$(( STAGE_MOVED + 1 ))
        fi
    done < <(find "${stage}/${TARGET_NAME}" -mindepth 1 -maxdepth 1 -print0)
    rm -rf -- "$stage"
    log_info "moved $STAGE_MOVED scaffolded entries into $TARGET_DIR, skipped $STAGE_SKIPPED"
}

SYNCED=0
UNCHANGED=0

log_info "scaffolding project at: $TARGET_DIR (profile: $PROFILE)"
if (( DRY_RUN )); then
    if (( TARGET_EXISTS )); then
        log_info "[DRY RUN] would run in a staging directory under $TARGET_PARENT: $(printf '%q ' "${SCAFFOLD_ARGV[@]}")"
        log_info "[DRY RUN] would then move each scaffolded entry that is absent from $TARGET_DIR into it"
    else
        log_info "[DRY RUN] would run in $TARGET_PARENT: $(printf '%q ' "${SCAFFOLD_ARGV[@]}")"
    fi
elif (( TARGET_EXISTS )); then
    scaffold_into_existing
else
    ( cd "$TARGET_PARENT" && "${SCAFFOLD_ARGV[@]}" )
fi

# Whatever default config files the scaffold tool ships (Vite's own
# tsconfig.json/eslint.config.js, Astro's equivalents) get replaced by
# the profile's versions here - copy_template_file always overwrites
# rather than skipping on an existing file.
log_info "applying profile: $PROFILE_DIR"
apply_master_config "$PROFILE_DIR" "$TARGET_DIR"
enforce_required_lines "$PROFILE_DIR" "$TARGET_DIR"
SYNCED=$((SYNCED + APPLY_CHANGED_COUNT))
UNCHANGED=$((UNCHANGED + APPLY_UNCHANGED_COUNT))

if (( DRY_RUN )); then
    log_info "[DRY RUN] would run: npm install (in $TARGET_DIR)"
    INSTALLED="skipped (dry run)"
else
    log_info "installing dependencies"
    ( cd "$TARGET_DIR" && npm install )
    INSTALLED="yes"
fi

# Checked here too, not just in site_update.sh: a project that only ever
# runs site_init.sh and never site_update.sh again would otherwise get zero
# protection from this check. Not folded into SYNCED/UNCHANGED - right
# after a fresh scaffold these markers are expected to be missing,
# not drifted; this is a to-do reminder for this run, not an error.
# Skipped in a dry run: TARGET_DIR doesn't exist yet in that case
# (the scaffold step itself was skipped), so there's nothing to check.
if (( DRY_RUN )); then
    MARKER_MISSING_COUNT=0
    log_info "[DRY RUN] would check structural markers after applying"
else
    check_structural_markers "$PROFILE_DIR" "$TARGET_DIR"
fi

echo
echo "Summary:"
echo "  Profile:              $PROFILE"
echo "  Brought into parity: $SYNCED"
echo "  Already in sync:     $UNCHANGED"
echo "  Installed:            $INSTALLED"
echo "  Still to hand-author:  $MARKER_MISSING_COUNT (see warnings above)"
echo "  Log:                 $LOG_FILE"
if (( DRY_RUN )); then
    echo "  Mode:                 DRY RUN - no files were written. Re-run with --apply to write."
fi
