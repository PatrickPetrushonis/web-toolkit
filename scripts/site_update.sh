#!/usr/bin/env bash
# Brings an existing project into exact parity with a single profile
# under a master config, and runs that profile's route parity check if
# it declares one. See README.md "Master/child relationship" for the
# zero-drift-per-profile policy this enforces.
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
Usage: site_update.sh --master-config <dir> --profile <name> --target <dir> [--pack <name>]... [--apply]

  -m, --master-config <dir>  Directory holding profiles (expects
                          <dir>/profiles/<name>/). Exactly one - there
                          is a single source of truth, not a stack.
  -p, --profile <name>        Which profile to enforce. Exactly one -
                          profiles are never mixed.
  -t, --target <dir>         Existing project to check/update.
  -P, --pack <name>          A pack the profile defines in manifest.json
                          ("packs"), enforced with the profile. Repeatable.
  -a, --apply                Write the parity-enforcing changes instead of
                          only reporting what would change.
  -d, --allow-dirty          With --apply, proceed when the target has
                          uncommitted changes; a backup tarball is
                          written to logs/backups/ first.
EOF
}

MASTER_CONFIG=""
PROFILE=""
TARGET_DIR=""
DRY_RUN=1
ALLOW_DIRTY=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        -m|--master-config)
            reject_if_already_set MASTER_CONFIG "--master-config given more than once - exactly one master config, not a stack"
            MASTER_CONFIG="$2"; shift 2 ;;
        -p|--profile)
            reject_if_already_set PROFILE "--profile given more than once - profiles are never mixed"
            PROFILE="$2"; shift 2 ;;
        -P|--pack)    add_pack "$2"; shift 2 ;;
        -t|--target)  TARGET_DIR="$2"; shift 2 ;;
        -a|--apply)   DRY_RUN=0; shift ;;
        -d|--allow-dirty) ALLOW_DIRTY=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "ERROR: unknown argument: $1" >&2; usage; exit 1 ;;
    esac
done

resolve_profile_dir
[[ -d "$TARGET_DIR" ]] || { echo "ERROR: --target must be an existing directory" >&2; exit 1; }

init_log_file "$(target_name "$TARGET_DIR").update.log"
acquire_target_lock "$TARGET_DIR"

IN_SYNC=0
DRIFTED=0

# Dev and preview server settings a site leaves to its tool. Every site uses
# the tool's default ports (Vite 5173 and 4173, Astro 4321) and opens no
# browser, so a pinned value is drift. Each file below that the target has is
# searched for the keys at the start of a line or after a brace or comma. Sets PINNED_SERVER_COUNT (files
# that pin a setting) and PINNED_SERVER_CLEAN_COUNT (files that do not).
# Read-only; unaffected by DRY_RUN.
PINNED_SERVER_FILES=(vite.config.ts astro.config.mjs)
PINNED_SERVER_PATTERN='(^|[{,])[[:space:]]*(port|strictPort|open)[[:space:]]*:'

# Warns about each file of the target $1 that pins a server setting and counts the files with and
# without one; exits when grep fails.
check_pinned_server_settings() {
    local target_dir="$1" file hits grep_rc
    PINNED_SERVER_COUNT=0
    PINNED_SERVER_CLEAN_COUNT=0
    for file in "${PINNED_SERVER_FILES[@]}"; do
        [[ -f "$target_dir/$file" ]] || continue
        grep_rc=0
        hits="$(grep -nE -- "$PINNED_SERVER_PATTERN" "$target_dir/$file")" || grep_rc=$?
        if (( grep_rc == 0 )); then
            log_warn "$file pins a server setting; remove it so the tool's default applies: $(echo "$hits" | tr '\n' ' ')"
            PINNED_SERVER_COUNT=$((PINNED_SERVER_COUNT+1))
        elif (( grep_rc == 1 )); then
            log_info "no pinned server setting in $file"
            PINNED_SERVER_CLEAN_COUNT=$((PINNED_SERVER_CLEAN_COUNT+1))
        else
            log_error "cannot search $target_dir/$file for pinned server settings (grep exit ${grep_rc})"
            exit 1
        fi
    done
    return 0
}

check_deploy_branch "$PROFILE_DIR" "$TARGET_DIR"
DRIFTED=$((DRIFTED + DEPLOY_BRANCH_MISMATCH))
if (( DEPLOY_BRANCH_MISMATCH && ! DRY_RUN )); then
    log_error "refusing --apply: fix the branch mismatch above first"
    exit 1
fi
if (( ! DRY_RUN )); then
    check_clean_tree "$TARGET_DIR"
    if (( TARGET_DIRTY )); then
        if (( ALLOW_DIRTY )); then
            backup_target "$TARGET_DIR"
            log_info "target has uncommitted changes; backup written: $BACKUP_FILE"
        else
            log_error "target has uncommitted changes: commit or stash them, or pass --allow-dirty (writes a backup first)"
            exit 1
        fi
    fi
fi

# Applies the profile to a copy first and refuses a change to the compiled CSS beyond margin, padding and gap
# (css_guard.sh). The guard's own run on the copy sets SITE_UPDATE_CSS_GUARD=off.
if (( ! DRY_RUN )) && [[ "${SITE_UPDATE_CSS_GUARD:-on}" != "off" ]]; then
    build_pack_args
    if ! "${SCRIPT_DIR}/css_guard.sh" --master-config "$MASTER_CONFIG" --profile "$PROFILE" \
        --target "$TARGET_DIR" "${PACK_ARGS[@]+"${PACK_ARGS[@]}"}"; then
        log_error "refusing --apply: the compiled CSS would change beyond margin, padding and gap (see above)"
        exit 1
    fi
fi

log_info "enforcing parity against profile: $PROFILE_DIR"
apply_master_config "$PROFILE_DIR" "$TARGET_DIR"
DRIFTED=$((DRIFTED + APPLY_CHANGED_COUNT))
IN_SYNC=$((IN_SYNC + APPLY_UNCHANGED_COUNT))

enforce_required_lines "$PROFILE_DIR" "$TARGET_DIR"
DRIFTED=$((DRIFTED + REQUIRED_LINES_CHANGED))
IN_SYNC=$((IN_SYNC + REQUIRED_LINES_UNCHANGED))

check_structural_markers "$PROFILE_DIR" "$TARGET_DIR"
DRIFTED=$((DRIFTED + MARKER_MISSING_COUNT))
IN_SYNC=$((IN_SYNC + MARKER_PRESENT_COUNT))

check_required_files "$PROFILE_DIR" "$TARGET_DIR"
DRIFTED=$((DRIFTED + REQUIRED_MISSING_COUNT))
check_review_patterns "$PROFILE_DIR" "$TARGET_DIR"
check_pack_variables "$PROFILE_DIR" "$TARGET_DIR"
DRIFTED=$((DRIFTED + PACK_VARS_MISSING_COUNT))
check_pinned_server_settings "$TARGET_DIR"
DRIFTED=$((DRIFTED + PINNED_SERVER_COUNT))
IN_SYNC=$((IN_SYNC + PINNED_SERVER_CLEAN_COUNT))

# Route parity check: static <Route path="..."> entries in App.tsx
# (excluding dynamic segments and the catch-all) versus the routes
# array in vite.config.ts. Grep-based, not a real JSX/TS parser -
# known limitation: a path split across multiple lines or built from a
# template literal won't match. Correct for the flat string-literal
# style this toolkit's own vite-react profile uses. Only meaningful for
# a profile that actually has App.tsx-style client routing at all -
# see the manifest.json check below, not a file-existence guess.
check_route_parity() {
    local app_tsx="$1" vite_config="$2"
    if [[ ! -f "$app_tsx" || ! -f "$vite_config" ]]; then
        log_warn "route parity check skipped - App.tsx or vite.config.ts not found"
        return
    fi
    local app_routes vite_routes only_in_app only_in_vite
    app_routes="$(grep -oP '(?<=path=")[^"]+' "$app_tsx" | grep -v ':' | grep -v '^\*$' | grep -v '^/$' | sed 's#^/##' | sort -u)" || true
    vite_routes="$(grep -oP "(?<=')[a-zA-Z0-9_-]+(?=')" "$vite_config" | sort -u)" || true
    only_in_app="$(comm -23 <(echo "$app_routes") <(echo "$vite_routes"))"
    only_in_vite="$(comm -13 <(echo "$app_routes") <(echo "$vite_routes"))"
    if [[ -n "$only_in_app" ]]; then
        log_warn "routes in App.tsx but missing from vite.config.ts routes array: $(echo "$only_in_app" | tr '\n' ' ')"
        DRIFTED=$((DRIFTED+1))
    fi
    if [[ -n "$only_in_vite" ]]; then
        log_warn "routes in vite.config.ts but not found as static routes in App.tsx: $(echo "$only_in_vite" | tr '\n' ' ')"
        DRIFTED=$((DRIFTED+1))
    fi
    if [[ -z "$only_in_app" && -z "$only_in_vite" ]]; then
        log_info "route parity check: in sync"
        IN_SYNC=$((IN_SYNC+1))
    fi
}

ROUTE_CHECK_TYPE_MANIFEST="${PROFILE_DIR}/manifest.json"
jq empty "$ROUTE_CHECK_TYPE_MANIFEST" || { log_error "manifest.json is not valid JSON: $ROUTE_CHECK_TYPE_MANIFEST"; exit 1; }
ROUTE_CHECK_TYPE="$(jq -r '.route_parity_check // "none"' "$ROUTE_CHECK_TYPE_MANIFEST")"
if [[ "$ROUTE_CHECK_TYPE" == "vite-react-spa" ]]; then
    check_route_parity "$TARGET_DIR/src/App.tsx" "$TARGET_DIR/vite.config.ts"
else
    log_info "route parity check not applicable for profile '$PROFILE' (route_parity_check: $ROUTE_CHECK_TYPE)"
fi

echo
echo "Summary:"
echo "  Profile:  $PROFILE"
echo "  In sync:  $IN_SYNC"
echo "  Drifted:  $DRIFTED  (see log for exactly which keys/files/routes)"
echo "  Log:      $LOG_FILE"
if (( DRY_RUN )); then
    echo "  Mode:     DRY RUN - re-run with --apply to write config changes."
fi
