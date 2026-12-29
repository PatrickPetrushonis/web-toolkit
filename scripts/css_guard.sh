#!/usr/bin/env bash
# Shows whether `site_update.sh --apply` would change a project's compiled CSS, and refuses when it
# would change more than margin, padding and gap. Works on a temporary copy (node_modules, dist and
# .git are not copied): the copy gets `site_update.sh --apply`, then src/styles/main.scss of the
# project and of the copy are compiled with the project's own Sass and compared by css_guard.py.
# The project itself is only read. site_update.sh --apply runs this first. See README.md "The scripts".
set -euo pipefail

if (( BASH_VERSINFO[0] < 4 )); then
    echo "ERROR: bash 4.0+ required (current: $BASH_VERSION)" >&2
    exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/lib/common.sh"

# Prints the usage text.
usage() {
    cat <<'USAGE'
Usage: css_guard.sh --master-config <dir> --profile <name> --target <dir> [--pack <name>]...
                    [--max-shown <n>]

  -m, --master-config <dir>  Directory holding profiles (expects
                          <dir>/profiles/<name>/).
  -p, --profile <name>        Profile the update applies.
  -t, --target <dir>         Existing project to assess. Never modified.
  -P, --pack <name>          A pack the update enforces. Repeatable.
  -x, --max-shown <n>        Refused differences to print; 0 prints every one. Default: CSS_GUARD_MAX_SHOWN in
                          config.sh (WEB_CSS_GUARD_MAX_SHOWN overrides it for one run).

Needs the target's node_modules/.bin/sass (SASS_BIN names another) and
src/styles/main.scss; without either, the check is skipped with a warning.
Exceptions come from "## 1.5 Pack adoption exceptions" in the target's
docs/style_profile_*.md (exactly one such file), when it has the section.
Exit status: 0 when the CSS is the same or differs only as allowed, or the
check is skipped; 1 on a refusal or an error.
USAGE
}

MASTER_CONFIG=""
PROFILE=""
TARGET_DIR=""
MAX_SHOWN=""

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
        -x|--max-shown) MAX_SHOWN="$2"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "ERROR: unknown argument: $1" >&2; usage; exit 1 ;;
    esac
done

# The limit: --max-shown, else CSS_GUARD_MAX_SHOWN from config.sh, read in a subshell so that its other
# variables do not reach this script.
if [[ -z "$MAX_SHOWN" ]]; then
    MAX_SHOWN="$(export SCRIPTS_DIR="$SCRIPT_DIR"; set +u; source "${SCRIPT_DIR}/config.sh"; printf '%s' "$CSS_GUARD_MAX_SHOWN")" \
        || { echo "ERROR: cannot read CSS_GUARD_MAX_SHOWN from ${SCRIPT_DIR}/config.sh" >&2; exit 1; }
fi
if [[ ! "$MAX_SHOWN" =~ ^[0-9]+$ ]]; then
    echo "ERROR: the limit must be a whole number (0 prints every difference), got: ${MAX_SHOWN}" >&2
    exit 1
fi

resolve_profile_dir
[[ -d "$TARGET_DIR" ]] || { echo "ERROR: --target must be an existing directory" >&2; exit 1; }
TARGET_DIR="$(cd "$TARGET_DIR" && pwd)"
NAME="$(target_name "$TARGET_DIR")"

init_log_file "${NAME}.css_guard.log"

ENTRY_REL="src/styles/main.scss"
SASS="${SASS_BIN:-${TARGET_DIR}/node_modules/.bin/sass}"

if [[ ! -f "${TARGET_DIR}/${ENTRY_REL}" ]]; then
    log_info "css guard skipped for ${NAME}: no ${ENTRY_REL}"
    exit 0
fi
if [[ ! -x "$SASS" ]]; then
    log_warn "css guard skipped for ${NAME}: sass not executable: ${SASS}"
    exit 0
fi

WORK="$(mktemp -d)"
# Removes the work directory.
cleanup() { rm -rf -- "${WORK:?}"; }
trap cleanup EXIT

COPY="${WORK}/${NAME}.guard"
mkdir -p -- "$COPY"
tar -C "$TARGET_DIR" --exclude=./node_modules --exclude=./dist --exclude=./.git -cf - . | tar -C "$COPY" -xf -

build_pack_args
UPDATE_RC=0
SITE_UPDATE_CSS_GUARD=off "${SCRIPT_DIR}/site_update.sh" --master-config "$MASTER_CONFIG" --profile "$PROFILE" \
    --target "$COPY" "${PACK_ARGS[@]+"${PACK_ARGS[@]}"}" --apply >"${WORK}/update.out" 2>&1 || UPDATE_RC=$?
if (( UPDATE_RC != 0 )); then
    log_error "css guard: site_update.sh --apply failed on the copy of ${NAME} (exit ${UPDATE_RC}):"
    tail -n 20 -- "${WORK}/update.out" >&2
    exit 1
fi

SASS_ARGS=(--no-source-map --quiet)
if [[ -d "${TARGET_DIR}/node_modules" ]]; then
    SASS_ARGS+=("--load-path=${TARGET_DIR}/node_modules")
fi
for side in before after; do
    entry="${TARGET_DIR}/${ENTRY_REL}"
    [[ "$side" == "after" ]] && entry="${COPY}/${ENTRY_REL}"
    compile_rc=0
    compile_err="$("$SASS" "${SASS_ARGS[@]}" "$entry" "${WORK}/${side}.css" 2>&1)" || compile_rc=$?
    if (( compile_rc != 0 )); then
        log_error "css guard: the ${side} stylesheet of ${NAME} does not compile: ${compile_err}"
        exit 1
    fi
done

GUARD_ARGS=(--before "${WORK}/before.css" --after "${WORK}/after.css" --site "$NAME" --max-shown "$MAX_SHOWN")
shopt -s nullglob
DOCS=("${TARGET_DIR}"/docs/style_profile_*.md)
shopt -u nullglob
if (( ${#DOCS[@]} > 1 )); then
    log_error "css guard: ${#DOCS[@]} profile docs in ${TARGET_DIR}/docs; exactly one style_profile_*.md may exist"
    exit 1
fi
if (( ${#DOCS[@]} == 1 )); then
    GUARD_ARGS+=(--doc "${DOCS[0]}")
fi
GUARD_RC=0
python3 -I "${SCRIPT_DIR}/css_guard.py" "${GUARD_ARGS[@]}" | tee -a "$LOG_FILE" || GUARD_RC=$?
exit "$GUARD_RC"
