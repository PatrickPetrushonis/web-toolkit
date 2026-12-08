#!/usr/bin/env bash
# Adds the buttons-styles pack to the vite-react-themed and vite-react-cloudflare
# profiles. The pack's _buttons.scss is a template made from the buttons partial
# that eidetus carries: each declaration whose value differs between sites is
# written as `property: tokens.$name;`, and the partial loads a site-owned
# _buttons-tokens.scss that sets each token. A token left null makes Sass omit
# its declaration, so a site that has no such declaration sets it to null.
#
#   buttons-styles  src/styles/components/_buttons.scss          the template
#                   src/styles/components/_buttons-tokens.scss   seed, every token null
#
# Each manifest.json gains a "buttons-styles" entry at the end of its "packs"
# field. PROJECT_PACKS in config.sh is not touched: the buttons-styles candidate
# of shared_apply.sh lists a site once it has written the site's tokens file and
# shown that the compiled CSS does not change.
#
# Refusals (nothing is written): a buttons partial that does not match the
# template in eidetus, petlia or health-protocol (each must equal the template
# with the token declarations replaced by the site's values, or left out when
# the site has none); a value that spans lines or holds a semicolon or a brace;
# an anchor not found exactly once; a manifest whose "packs" field does not end
# as expected; a profile file that exists in only part of the change; a target
# file that is not committed and clean.
#
# Usage: buttons_styles_pack_patch.sh [--apply] [--sites-dir DIR]
#   (no flag)    dry run: prints the planned files and the manifest diff and
#                checks them; writes only the log.
#   --apply      writes the files when every check passes.
#   --sites-dir  the directory that holds the site projects (default: the
#                directory that holds this toolkit).
# Exit status: 0 when the run succeeds or the change is already in place;
# 1 on a refusal or error.
set -euo pipefail

if (( BASH_VERSINFO[0] < 4 )); then
    echo "ERROR: bash 4.0+ required (current: ${BASH_VERSION})" >&2
    exit 1
fi

die() { echo "ERROR: $*" >&2; exit 1; }
require() { command -v "$1" &>/dev/null || die "'$1' not found on PATH"; }
for tool in git python3 jq flock sha256sum mktemp cp mkdir tee cut dirname basename grep find sort wc; do
    require "$tool"
done
[[ $EUID -ne 0 ]] || die "do not run this with sudo, it writes files a normal user must own"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOOLKIT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
PROFILES_DIR="${TOOLKIT_ROOT}/configs/base/profiles"
LOG_DIR="${TOOLKIT_ROOT}/logs/shared"
LOG_FILE="${LOG_DIR}/buttons_styles_pack_patch.log"

DRY_RUN=1
SITES_DIR="$(cd "${TOOLKIT_ROOT}/.." && pwd)"
SCRATCH=""
PLAN_PY=""
STATE_PRESENT=0
STATE_TOTAL=0
UNCOMMITTED_TARGETS=0
CREATE_COUNT=0
EDIT_COUNT=0

usage() { sed -n '/^# Usage:/,/^# 1 on a refusal/s/^# \{0,1\}//p' "${BASH_SOURCE[0]}"; }

while (( $# > 0 )); do
    case "$1" in
        --apply) DRY_RUN=0; shift ;;
        --sites-dir)
            (( $# >= 2 )) || die "--sites-dir needs a directory"
            SITES_DIR="$2"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; die "unknown argument: $1" ;;
    esac
done

# Prints the Python program with two modes. "state PROFILES_DIR" prints
# "<present> <total>": how many of the change's parts are in place (per profile,
# a manifest that names the pack, the template and the seed file). "build
# SCRATCH SITES_DIR PROFILES_DIR" derives the template, checks it against the
# three sites, prints the plan and stages the new files under SCRATCH/new and
# the edited manifests under SCRATCH/edit; it writes nothing when a check fails.
plan_source() {
    cat <<'PY'
import difflib
import json
import re
import sys
from pathlib import Path

PROFILES = ["vite-react-themed", "vite-react-cloudflare"]
PACK_NAME = "buttons-styles"
COMPONENT_REL = "src/styles/components/_buttons.scss"
CONFIG_REL = "src/styles/components/_buttons-tokens.scss"
PACK = {"files": [COMPONENT_REL], "seed": [CONFIG_REL]}

# The site the template is made from, and the sites that must match it.
SOURCE_SITE = "eidetus"
SITES = ["eidetus", "petlia", "health-protocol"]

USE_ANCHOR = "@use '../utilities' as *;\n"
USE_LINE = "@use 'buttons-tokens' as tokens;\n"

# The lines of eidetus's partial that become token declarations: (anchor line,
# lines that replace it). An optional declaration that eidetus lacks is added.
TOKEN_EDITS = [
    ("  background-color: color(primary, mid);\n", "  background-color: tokens.$background-color;\n"),
    ("  border: 2px solid color(gray, light);\n", "  border: tokens.$border;\n"),
    ("  border-radius: 30px;\n", "  border-radius: tokens.$border-radius;\n"),
    ("  box-shadow: 0 0 4px 0 color(primary, light);\n", "  box-shadow: tokens.$box-shadow;\n"),
    ("  text-shadow: 0 0 0 $text-shadow-button;\n", "  text-shadow: tokens.$text-shadow;\n"),
    ("    border: 2px solid color(primary, light);\n",
     "    background-color: tokens.$hover-background-color;\n    border: tokens.$hover-border;\n"),
    ("    box-shadow: 1px 1px 2px 0 $inset-shadow inset;\n", "    box-shadow: tokens.$hover-box-shadow;\n"),
    ("    text-shadow: 0 0 1px color(gray, light);\n", "    text-shadow: tokens.$hover-text-shadow;\n"),
    ("  background-color: color(gray, jet);\n", "  background-color: tokens.$return-top-background-color;\n"),
    ("  color: color(mono, paper);\n", "  color: tokens.$return-top-color;\n"),
]
TOKEN_LINE_RE = re.compile(r"^(\s*)([a-z-]+): tokens\.\$([a-z-]+);$")
VALUE_RE = re.compile(r"^(\s*)([a-z-]+): ([^;{}]+);$")
SEED_LINE_RE = re.compile(r"^\$([a-z-]+): null;$", re.M)

SEED = (
    "@use '../utilities' as *;\n"
    "\n"
    "// Button values. A value left null leaves its declaration out of the\n"
    "// compiled CSS.\n"
    "$background-color: null;\n"
    "$border: null;\n"
    "$border-radius: null;\n"
    "$box-shadow: null;\n"
    "$text-shadow: null;\n"
    "$hover-background-color: null;\n"
    "$hover-border: null;\n"
    "$hover-box-shadow: null;\n"
    "$hover-text-shadow: null;\n"
    "$return-top-background-color: null;\n"
    "$return-top-color: null;\n"
)

# The end of the last entry of the "packs" field and the text that follows it.
MANIFEST_ANCHOR = (
    '    }\n'
    '  },\n'
    '  "required_lines": {'
)

failures = 0


def fail(message):
    global failures
    failures += 1
    print(f"FAIL  {message}")


def state(profiles_dir):
    present = total = 0
    for profile in PROFILES:
        manifest = json.loads((profiles_dir / profile / "manifest.json").read_text(encoding="utf-8"))
        total += 1
        present += int(PACK_NAME in manifest.get("packs", {}))
        for rel in (COMPONENT_REL, CONFIG_REL):
            total += 1
            present += int((profiles_dir / profile / rel).exists())
    print(present, total)


def template_of(text):
    """Returns the template made from eidetus's partial, or None unless each
    anchor line occurs once."""
    if text.count(USE_ANCHOR) != 1:
        return None
    out = text.replace(USE_ANCHOR, USE_ANCHOR + USE_LINE, 1)
    for old, new in TOKEN_EDITS:
        if out.count(old) != 1:
            return None
        out = out.replace(old, new, 1)
    return out


def match(text, template):
    """Returns {token: value or None} when text equals the template with each
    token declaration replaced by the site's declaration of the same property,
    or left out, or None."""
    expected = [line for line in template.splitlines() if line + "\n" != USE_LINE]
    actual = text.splitlines()
    values = {}
    j = 0
    for line in expected:
        token = TOKEN_LINE_RE.match(line)
        if token is None:
            if j >= len(actual) or actual[j] != line:
                return None
            j += 1
            continue
        indent, prop, name = token.groups()
        found = VALUE_RE.match(actual[j]) if j < len(actual) else None
        if found is not None and found.group(1) == indent and found.group(2) == prop:
            values[name] = found.group(3)
            j += 1
        else:
            values[name] = None
    return values if j == len(actual) else None


def build(scratch, sites, profiles_dir):
    source_path = sites / SOURCE_SITE / COMPONENT_REL
    print("== template")
    if not source_path.is_file():
        fail(f"not found: {source_path}")
        print(f"refusing: {failures} check(s) failed")
        sys.exit(1)
    template = template_of(source_path.read_text(encoding="utf-8"))
    if template is None:
        fail(f"{source_path}: the declarations to turn into tokens are not each found once")
    else:
        print(f"template from {SOURCE_SITE}: {len(template)} bytes")
        template_tokens = sorted(TOKEN_LINE_RE.match(line).group(3) for line in template.splitlines() if TOKEN_LINE_RE.match(line))
        if template_tokens != sorted(SEED_LINE_RE.findall(SEED)):
            fail("the template's tokens and the seed's tokens differ")
        for site in SITES:
            path = sites / site / COMPONENT_REL
            if not path.is_file():
                fail(f"not found: {path}")
                continue
            values = match(path.read_text(encoding="utf-8"), template)
            if values is None:
                fail(f"{path} differs from the template by more than the token declarations")
                continue
            print(f"site    {site}: " + "; ".join(f"{name} = {value if value is not None else 'null'}" for name, value in values.items()))

    stage_new = {}
    if template is not None:
        for profile in PROFILES:
            for rel, data in ((COMPONENT_REL, template), (CONFIG_REL, SEED)):
                target = profiles_dir / profile / rel
                if target.exists():
                    fail(f"already exists: {target}")
                stage_new[(profile, rel)] = data

    addition = "    },\n" + "\n".join(json.dumps({"packs": {PACK_NAME: PACK}}, indent=2).splitlines()[2:-2]) + "\n  },\n  \"required_lines\": {"
    replacement = MANIFEST_ANCHOR.replace("    }\n  },\n  \"required_lines\": {", addition)
    stage_edit = {}
    for profile in PROFILES:
        manifest_path = profiles_dir / profile / "manifest.json"
        old = manifest_path.read_text(encoding="utf-8")
        count = old.count(MANIFEST_ANCHOR)
        if count != 1:
            fail(f"{manifest_path}: anchor found {count} times, expected once: the end of the last pack entry")
            continue
        edited = old.replace(MANIFEST_ANCHOR, replacement)
        try:
            before = json.loads(old)["packs"]
            after = json.loads(edited)["packs"]
        except (ValueError, KeyError) as error:
            fail(f"{manifest_path}: the manifest is not valid JSON with packs ({error})")
            continue
        if list(after) != list(before) + [PACK_NAME] or after[PACK_NAME] != PACK:
            fail(f"{manifest_path}: the edited packs differ from the planned pack")
            continue
        if any(after[name] != before[name] for name in before):
            fail(f"{manifest_path}: an existing pack changed")
            continue
        stage_edit[(profile, "manifest.json", old)] = edited

    if failures:
        print(f"refusing: {failures} check(s) failed")
        sys.exit(1)

    for (profile, rel), data in stage_new.items():
        target = scratch / "new" / profile / rel
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(data, encoding="utf-8")
    for (profile, name, _), edited in stage_edit.items():
        target = scratch / "edit" / profile / name
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(edited, encoding="utf-8")

    print("\n== new files")
    for (profile, rel), data in sorted(stage_new.items()):
        print(f"new     {profiles_dir / profile / rel}  ({len(data.encode('utf-8'))} bytes)")
    print("\n== template (the load line and the token declarations)")
    for line in template.splitlines():
        if "tokens" in line:
            print(line)

    print("\n== edits")
    for (profile, name, old), edited in sorted(stage_edit.items()):
        sys.stdout.writelines(
            difflib.unified_diff(
                old.splitlines(True), edited.splitlines(True),
                str(profiles_dir / profile / name), f"{profiles_dir / profile / name} (planned)",
            )
        )


def main():
    mode = sys.argv[1]
    if mode == "state":
        state(Path(sys.argv[2]))
    elif mode == "build":
        build(Path(sys.argv[2]), Path(sys.argv[3]), Path(sys.argv[4]))
    else:
        sys.exit(f"unknown mode: {mode}")


main()
PY
}

# Returns 0 when file $1 is tracked by git and has no uncommitted change.
committed_clean() {
    local dir name
    dir="$(dirname -- "$1")"
    name="$(basename -- "$1")"
    git -C "$dir" ls-files --error-unmatch -- "$name" &>/dev/null || return 1
    [[ -z "$(git -C "$dir" status --porcelain -- "$name")" ]]
}

# Counts target file $1 as uncommitted when it is untracked or modified.
check_target_committed() {
    if ! committed_clean "$1"; then
        echo "FAIL  not tracked or has uncommitted changes: $1"
        UNCOMMITTED_TARGETS=$(( UNCOMMITTED_TARGETS + 1 ))
    fi
}

# Sets STATE_PRESENT and STATE_TOTAL: how many parts of the change are in place.
read_state() {
    local line
    line="$(python3 -I "$PLAN_PY" state "$PROFILES_DIR")" || true
    [[ "$line" =~ ^[0-9]+\ [0-9]+$ ]] || die "could not read the state of the profiles under ${PROFILES_DIR}"
    read -r STATE_PRESENT STATE_TOTAL <<< "$line"
}

# Returns 0 when the change is already in place, 1 when none of it is, and ends
# the run with an error when only part of it is.
change_state() {
    read_state
    if (( STATE_PRESENT == STATE_TOTAL )); then
        return 0
    elif (( STATE_PRESENT == 0 )); then
        return 1
    fi
    die "the change is partly in place (${STATE_PRESENT} of ${STATE_TOTAL} parts); finish or undo it with git before running this"
}

# Writes the staged files to the profiles: new files by exclusive creation,
# edited manifests over their committed originals.
write_staged() {
    local src rel dest
    while IFS= read -r -d '' src; do
        rel="${src#"${SCRATCH}/new/"}"
        dest="${PROFILES_DIR}/${rel}"
        [[ ! -e "$dest" ]] || die "appeared while running: ${dest}"
        mkdir -p -- "$(dirname -- "$dest")"
        cp -- "$src" "$dest"
        echo "created ${dest}"
    done < <(find "${SCRATCH}/new" -type f -print0 | sort -z)
    while IFS= read -r -d '' src; do
        rel="${src#"${SCRATCH}/edit/"}"
        dest="${PROFILES_DIR}/${rel}"
        cp -- "$src" "$dest"
        echo "edited  ${dest}"
    done < <(find "${SCRATCH}/edit" -type f -print0 | sort -z)
}

# Checks the written profiles: every part of the change is in place and each
# manifest ends its packs with footer-styles and buttons-styles.
verify_written() {
    local profile
    change_state || die "verification failed: ${STATE_PRESENT} of ${STATE_TOTAL} parts are in place"
    for profile in vite-react-themed vite-react-cloudflare; do
        jq -e '(.packs | keys_unsorted | .[-2:]) == ["footer-styles","buttons-styles"]' "${PROFILES_DIR}/${profile}/manifest.json" >/dev/null \
            || die "verification failed: ${profile}/manifest.json does not end its packs with footer-styles and buttons-styles"
    done
    echo "verified: ${STATE_PRESENT} of ${STATE_TOTAL} parts in place"
}

# Runs the patch: state check, template and site checks, plan, target checks,
# the write.
run() {
    local src rel
    echo "== $(date '+%Y-%m-%d %H:%M:%S') buttons_styles_pack_patch.sh ($( (( DRY_RUN )) && echo dry run || echo apply ))"
    [[ -d "$PROFILES_DIR" ]] || die "not found: ${PROFILES_DIR}"
    [[ -d "$SITES_DIR" ]] || die "sites directory not found: ${SITES_DIR}"
    echo "sites directory: ${SITES_DIR}"
    if change_state; then
        echo "already in place: nothing to do"
        return 0
    fi
    mkdir -p -- "${SCRATCH}/new" "${SCRATCH}/edit"
    if ! python3 -I "$PLAN_PY" build "$SCRATCH" "$SITES_DIR" "$PROFILES_DIR"; then
        return 1
    fi
    while IFS= read -r -d '' src; do
        rel="${src#"${SCRATCH}/edit/"}"
        check_target_committed "${PROFILES_DIR}/${rel}"
        EDIT_COUNT=$(( EDIT_COUNT + 1 ))
    done < <(find "${SCRATCH}/edit" -type f -print0 | sort -z)
    CREATE_COUNT="$(find "${SCRATCH}/new" -type f | wc -l)"
    echo
    echo "--- summary"
    echo "files to create:             ${CREATE_COUNT}"
    echo "files to edit:               ${EDIT_COUNT}"
    echo "uncommitted target files:    ${UNCOMMITTED_TARGETS}"
    if (( UNCOMMITTED_TARGETS > 0 )); then
        echo "refusing: commit or stash the files above first"
        return 1
    fi
    if (( DRY_RUN )); then
        echo "[DRY RUN] would create ${CREATE_COUNT} files and edit ${EDIT_COUNT}; re-run with --apply"
        return 0
    fi
    write_staged
    verify_written
    echo "next: bash ${SCRIPT_DIR}/shared_apply.sh buttons-styles"
}

mkdir -p -- "$LOG_DIR"
LOCK_HASH="$(printf '%s' "$(cd "$TOOLKIT_ROOT" && pwd -P)" | sha256sum | cut -d' ' -f1)"
exec 9>"${LOG_DIR}/buttons_styles_pack.${LOCK_HASH}.lock"
flock -n 9 || die "another buttons_styles_pack_patch.sh run is active against ${TOOLKIT_ROOT}"
SCRATCH="$(mktemp -d)"
trap 'rm -rf -- "$SCRATCH"' EXIT
PLAN_PY="${SCRATCH}/plan.py"
plan_source > "$PLAN_PY"

{ run; } 2>&1 | tee -a "$LOG_FILE"
