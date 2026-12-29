#!/usr/bin/env bash
# Applies one shared-library candidate to the toolkit and its sites: a change
# that makes a file identical in every site that carries it while each site
# keeps its own values. Each candidate is registered below and runs behind its
# own gate; a run refuses to write unless the gate passes for every site in
# scope and every target file is committed and unmodified.
#
# Candidates:
#   grid-wide-screen  base/_grid.scss gets $wide-screen, default $medium-screen
#                     (the value every site but one uses). A site that starts
#                     .flex__wide--N at another width passes it where its
#                     main.scss loads the grid. Gate: every themed site compiles
#                     to byte-identical CSS before and after.
#   theme             alumni, eidetus, petlia, nine-lives-ikigai and
#                     health-protocol take the theme pack: the shared
#                     utils/theme.ts, which imports THEME_TOGGLE and
#                     DEFAULT_THEME from a site-owned utils/theme.config.ts
#                     written here from each site's current values, and the
#                     shared ThemeToggle.tsx; each site is listed in
#                     PROJECT_PACKS. Gate: the site's theme.ts equals the shared
#                     file apart from its settings, ThemeToggle.tsx equals the
#                     pack's copy, every name the site imports from utils/theme
#                     is exported by the shared file, and index.html carries the
#                     same two settings.
#   section           eidetus, petlia and health-protocol take the section pack
#                     (PageSection.tsx), and layout, the layout pack
#   layout            (useElementHeight.ts): each site is listed in
#                     PROJECT_PACKS. The pack file is already the site's own
#                     file, so only config.sh changes. Gate: the site holds the
#                     pack's file and its content equals the pack's copy.
#   footer            eidetus, petlia and health-protocol take the footer pack:
#                     the shared Footer.tsx, which imports FOOTER_LINE_ONE and
#                     FOOTER_LINE_TWO from a site-owned utils/footer.config.ts
#                     written here from each site's current text; each site is
#                     listed in PROJECT_PACKS. Gate: the site's Footer.tsx equals
#                     the pack's copy apart from those two lines of text.
#   scroll-shared     eidetus, petlia and health-protocol take the scroll pack:
#                     utils/scroll.ts becomes utils/scrollToTop.ts, the
#                     scrollToTop import in Header.tsx follows it, and the
#                     pack's ScrollToTop.tsx and useScrolledPast.ts replace the
#                     sites' copies; each site is listed in PROJECT_PACKS. Gate:
#                     each file equals the pack's copy apart from the util
#                     path, and no other file imports utils/scroll.
#   header            eidetus and petlia take the header pack: the shared
#                     Header.tsx, which imports HEADER_LOGO_TEXT from a
#                     site-owned utils/header.config.ts written here from each
#                     site's logo text; each site is listed in PROJECT_PACKS.
#                     Gate: the site lists the theme and scroll packs, and its
#                     Header.tsx equals the pack's copy apart from the logo text.
#                     The pack also holds Nav.tsx and the seed nav.config.ts; the
#                     candidate gates Header.tsx and header.config.ts only.
#   page-layout       eidetus and petlia take the page-layout pack: the shared
#                     Layout.tsx, which imports SITE_NAME from a site-owned
#                     utils/layout.config.ts written here from each site's name
#                     in the page title; each site is listed in PROJECT_PACKS.
#                     Gate: the site lists the layout, footer, scroll and header
#                     packs, and its Layout.tsx equals the pack's copy apart
#                     from the site name. health-protocol keeps its own Layout.tsx.
#   footer-styles     eidetus, petlia and health-protocol take the footer-styles
#                     pack: the shared _footer.scss, whose differing declarations
#                     read their values from a site-owned _footer-tokens.scss
#                     written here from each site's current declarations (a
#                     declaration a site lacks is a null token); each site is
#                     listed in PROJECT_PACKS. Gate: the site's partial equals the
#                     pack's copy apart from those declarations, and the stylesheet
#                     compiles to byte-identical CSS before and after.
#   buttons-styles    the same for _buttons.scss and _buttons-tokens.scss in
#                     eidetus, petlia and health-protocol.
#   header-styles     the same for _header.scss and _header-tokens.scss in
#                     eidetus and petlia; health-protocol keeps its own partial.
#   sections-styles   the same for _sections.scss and _sections-tokens.scss in
#                     eidetus and petlia; a block of the partial made only of
#                     token declarations may be absent from a site whose tokens
#                     for it are null. health-protocol keeps its own partial.
#
# Adding a candidate: write the functions candidate_<id>_<hook> for each hook
# listed in HOOKS, where <id> is the candidate name with "-" written as "_",
# and add the name to CANDIDATES. The hooks are:
#   describe     prints one line for --list
#   sites        prints the sites in scope, one per line
#   state        returns 0 when the change is in place, 1 when none of it is,
#                and ends the run with an error when only part of it is
#   build        stages every edited file under SCRATCH and counts each failed
#                anchor in EDIT_FAILURES
#   show         prints the planned edits as diffs
#   check_site   runs the gate for the site named by $1; adds to GATE_PASSED for
#                a pass and to GATE_FAILURES for a failure
#   targets      prints each existing file the run will overwrite, one per line
#   summary      prints the candidate's own count lines
#   write        copies the staged files into place and prints one line each
#   next         prints the step to run after a write
#
# Usage: shared_apply.sh CANDIDATE [--apply] [--sass PATH]
#        shared_apply.sh --list
#   CANDIDATE    a name printed by --list.
#   (no flag)    dry run: prints the planned edits, runs the candidate's gate on
#                every site in scope, writes only the log.
#   -a, --apply      writes the edits when the gate passes for every site and every
#                target file is committed and unmodified.
#   -s, --sass PATH  the sass executable for every site, for a candidate that
#                compiles stylesheets; the default is each site's
#                node_modules/.bin/sass.
#   -l, --list       prints the candidates and exits.
# Exit status: 0 when the run succeeds or the change is already in place;
# 1 on a refusal or error.
set -euo pipefail

if (( BASH_VERSINFO[0] < 4 )); then
    echo "ERROR: bash 4.0+ required (current: ${BASH_VERSION})" >&2
    exit 1
fi

# Prints the arguments as an error to standard error and exits with status 1.
die() { echo "ERROR: $*" >&2; exit 1; }
# Exits through die unless the command $1 is on PATH.
require() { command -v "$1" &>/dev/null || die "'$1' not found on PATH"; }
for tool in git python3 jq flock sha256sum mktemp cp mv mkdir cmp diff tee cut dirname basename grep; do
    require "$tool"
done
[[ $EUID -ne 0 ]] || die "do not run this with sudo, it writes files a normal user must own"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# config.sh expects SCRIPTS_DIR and defines TOOLKIT_ROOT, MASTER_CONFIG,
# PROJECTS_DIR, PROJECTS and PROJECT_PROFILE.
SCRIPTS_DIR="$SCRIPT_DIR"
# shellcheck source=config.sh
source "${SCRIPT_DIR}/config.sh"

LOG_DIR="${TOOLKIT_ROOT}/logs/shared"
LOG_FILE="${LOG_DIR}/shared_apply.log"
HOOKS=(describe sites state build show check_site targets summary write next)

CANDIDATE=""
CAND_ID=""
LIST_ONLY=0
DRY_RUN=1
SASS_BIN=""
SCRATCH=""
EDIT_BAD_ANCHOR=""
EDIT_FAILURES=0
GATE_PASSED=0
GATE_FAILURES=0
UNCOMMITTED_TARGETS=0

# Prints the Usage block of this script's header comment.
usage() { sed -n '/^# Usage:/,/^# 1 on a refusal/s/^# \{0,1\}//p' "${BASH_SOURCE[0]}"; }

# ---- shared helpers

# Prints file $1 with the one occurrence of text $2 replaced by $3. Returns 1
# when $2 does not occur exactly once. The output goes through a redirect, never
# a command substitution, which would drop the final newline.
replaced_content() {
    python3 -I -c '
import sys
path, old, new = sys.argv[1:4]
text = open(path, encoding="utf-8").read()
if text.count(old) != 1:
    sys.exit(1)
sys.stdout.write(text.replace(old, new))
' "$1" "$2" "$3"
}

# Copies file $1 to $2, then replaces each old text with its new text, the pairs
# being the remaining arguments. Returns 1 and sets EDIT_BAD_ANCHOR to the first
# old text that does not occur exactly once in the file.
apply_edits() {
    local src="$1" dest="$2" old new
    shift 2
    EDIT_BAD_ANCHOR=""
    cp -- "$src" "$dest"
    while (( $# >= 2 )); do
        old="$1"; new="$2"
        shift 2
        if ! replaced_content "$dest" "$old" "$new" > "${dest}.next"; then
            EDIT_BAD_ANCHOR="$old"
            return 1
        fi
        mv -- "${dest}.next" "$dest"
    done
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

# Lists the sites that carry profile $1, in config order.
sites_on_profile() {
    local site
    for site in "${PROJECTS[@]}"; do
        [[ "${PROJECT_PROFILE[$site]:-}" == "$1" ]] && echo "$site"
    done
    return 0
}

# Compiles stylesheet $3 into $4 with executable $1, adding load path $2 when
# that directory exists. Sets COMPILE_ERR to the compiler's output and returns
# the compiler's status.
compile_css() {
    local bin="$1" load_path="$2" entry="$3" out="$4" rc=0
    local args=(--no-source-map --quiet)
    if [[ -d "$load_path" ]]; then
        args+=("--load-path=${load_path}")
    fi
    COMPILE_ERR=""
    COMPILE_ERR="$("$bin" "${args[@]}" "$entry" "$out" 2>&1)" || rc=$?
    return "$rc"
}

# ---- pack helpers

# Prints the profile directory of site $1.
profile_dir_of() {
    echo "${MASTER_CONFIG}/profiles/${PROJECT_PROFILE[$1]}"
}

# Prints the "files" paths of pack $2 in the manifest of profile directory $1,
# one per line.
pack_files_of() {
    jq -r --arg p "$2" '.packs[$p].files[]?' "${1}/manifest.json"
}

# Returns 0 when site $1 lists pack $2 in PROJECT_PACKS.
pack_listed() {
    local pack
    # shellcheck disable=SC2086  # the value is a list of names, split on purpose
    for pack in ${PROJECT_PACKS[$1]:-}; do
        [[ "$pack" == "$2" ]] && return 0
    done
    return 1
}

# Ends the run with an error unless site $1 is configured, has a project
# directory, and its profile defines pack $2.
require_pack_site() {
    local site="$1" pack="$2"
    [[ "$(declare -p PROJECT_PACKS 2>/dev/null)" == "declare -A"* ]] || die "config.sh declares no PROJECT_PACKS associative array"
    [[ -n "${PROJECT_PROFILE[$site]:-}" ]] || die "${site} has no profile in config.sh"
    [[ -d "${PROJECTS_DIR}/${site}" ]] || die "project directory not found: ${PROJECTS_DIR}/${site}"
    jq -e --arg p "$pack" '(.packs // {}) | has($p)' "$(profile_dir_of "$site")/manifest.json" >/dev/null \
        || die "profile ${PROJECT_PROFILE[$site]} defines no pack ${pack}"
}

# Checks the "files" of pack $2 against site $1: a file the site already has must
# equal the profile's copy unless its path is one of the remaining arguments.
# Prints a FAIL line for each file that differs and returns 1 when any does.
check_pack_overwrite() {
    local site="$1" pack="$2" profile_dir rel allowed bad=0
    shift 2
    profile_dir="$(profile_dir_of "$site")"
    while IFS= read -r rel; do
        [[ -f "${PROJECTS_DIR}/${site}/${rel}" ]] || continue
        for allowed in "$@"; do
            [[ "$allowed" == "$rel" ]] && continue 2
        done
        if ! cmp -s -- "${profile_dir}/${rel}" "${PROJECTS_DIR}/${site}/${rel}"; then
            echo "FAIL  ${site}: ${rel} differs from the ${pack} pack's copy"
            bad=1
        fi
    done < <(pack_files_of "$profile_dir" "$pack")
    return "$bad"
}

# Prints the Python program behind pack_config_edit.
pack_config_edit_source() {
    cat <<'PY'
import re
import sys

src, dest = sys.argv[1:3]
pairs = sys.argv[3:]
text = open(src, encoding="utf-8").read()
empty = "declare -A PROJECT_PACKS=()\n"
block = re.compile(r"^declare -A PROJECT_PACKS=\(\n(.*?)^\)\n", re.M | re.S)
entry = re.compile(r'    \[([^\]]+)\]="([^"]*)"\n')

if text.count("declare -A PROJECT_PACKS=") != 1:
    sys.exit(1)
if text.count(empty) == 1:
    start = text.index(empty)
    end = start + len(empty)
    lines = []
else:
    found = block.search(text)
    if found is None:
        sys.exit(1)
    start, end = found.start(), found.end()
    lines = found.group(1).splitlines(True)

for pair in pairs:
    site, pack = pair.split(" ", 1)
    for index, line in enumerate(lines):
        match = entry.fullmatch(line)
        if match and match.group(1) == site:
            packs = match.group(2).split()
            if pack not in packs:
                packs.append(pack)
            lines[index] = "    [" + site + "]=\"" + " ".join(packs) + "\"\n"
            break
    else:
        lines.append("    [" + site + "]=\"" + pack + "\"\n")

replacement = "declare -A PROJECT_PACKS=(\n" + "".join(lines) + ")\n"
with open(dest, "w", encoding="utf-8") as out:
    out.write(text[:start] + replacement + text[end:])
PY
}

# Writes to $2 a copy of config file $1 in which PROJECT_PACKS lists each pair in
# the remaining arguments ("site pack"), adding the pack to the site's entry when
# one exists. Returns 1 when $1 holds no PROJECT_PACKS array in a form it reads.
pack_config_edit() {
    local src="$1" dest="$2"
    shift 2
    python3 -I -c "$(pack_config_edit_source)" "$src" "$dest" "$@"
}

# Stages under SCRATCH a copy of config.sh in which PROJECT_PACKS lists pack $1
# for each site in the remaining arguments, and counts each failed edit in
# EDIT_FAILURES: no PROJECT_PACKS array in a readable form, a result that does
# not parse, or a result that does not list every site.
stage_pack_config() {
    local pack="$1" site pairs=()
    shift
    for site in "$@"; do
        pairs+=("${site} ${pack}")
    done
    if ! pack_config_edit "${SCRIPT_DIR}/config.sh" "${SCRATCH}/config.sh" "${pairs[@]}"; then
        echo "FAIL  ${SCRIPT_DIR}/config.sh: no PROJECT_PACKS array in a form the edit reads"
        EDIT_FAILURES=$(( EDIT_FAILURES + 1 ))
    elif ! bash -n "${SCRATCH}/config.sh"; then
        echo "FAIL  the edited config.sh does not parse"
        EDIT_FAILURES=$(( EDIT_FAILURES + 1 ))
    elif ! ( export SCRIPTS_DIR="$SCRIPT_DIR"; source "${SCRATCH}/config.sh"; for site in "$@"; do pack_listed "$site" "$pack" || exit 1; done ); then
        echo "FAIL  the edited config.sh does not list every site for the ${pack} pack"
        EDIT_FAILURES=$(( EDIT_FAILURES + 1 ))
    fi
}

# Prints the planned change to config.sh as a diff.
show_pack_config() {
    diff -u --label "${SCRIPT_DIR}/config.sh" --label "${SCRIPT_DIR}/config.sh (planned)" -- \
        "${SCRIPT_DIR}/config.sh" "${SCRATCH}/config.sh" || true
}

# ---- listing candidates: a pack whose files every site in scope already holds

# Returns 0 when every site in the remaining arguments lists pack $1 in
# PROJECT_PACKS, 1 when none does, and ends the run with an error when only some
# do. The pack's files equal the sites' files before the change, so the listing
# is the only part that changes.
listing_state() {
    local pack="$1" site present=0 total=0
    shift
    for site in "$@"; do
        require_pack_site "$site" "$pack"
        total=$(( total + 1 ))
        pack_listed "$site" "$pack" && present=$(( present + 1 ))
    done
    if (( present == total )); then
        return 0
    elif (( present == 0 )); then
        return 1
    fi
    die "the change is partly in place (${present} of ${total} sites list the ${pack} pack); finish or undo it with git before running this"
}

# Runs the gate for site $2 and pack $1: the site holds every file of the pack
# and each equals the pack's copy. Adds one to GATE_PASSED or GATE_FAILURES.
listing_check_site() {
    local pack="$1" site="$2" rel ok=1
    while IFS= read -r rel; do
        if [[ ! -f "${PROJECTS_DIR}/${site}/${rel}" ]]; then
            echo "FAIL  ${site}: ${rel} is missing; the ${pack} pack would add it"
            ok=0
        fi
    done < <(pack_files_of "$(profile_dir_of "$site")" "$pack")
    check_pack_overwrite "$site" "$pack" || ok=0
    if (( ok )); then
        echo "OK    ${site}: every ${pack} pack file equals the pack's copy"
        GATE_PASSED=$(( GATE_PASSED + 1 ))
    else
        GATE_FAILURES=$(( GATE_FAILURES + 1 ))
    fi
}

# Prints the count lines of a listing candidate with $1 sites in scope.
listing_summary() {
    echo "sites in scope:              $1"
    echo "sites passing the gate:      ${GATE_PASSED}"
    echo "sites failing the gate:      ${GATE_FAILURES}"
}

# Copies the staged config.sh into place.
listing_write() {
    cp -- "${SCRATCH}/config.sh" "${SCRIPT_DIR}/config.sh"
    echo "wrote ${SCRIPT_DIR}/config.sh"
}

# Prints the step to run after a config.sh write.
listing_next() {
    echo "next: bash ${SCRIPT_DIR}/site.sh drift, then bash ${SCRIPT_DIR}/site.sh verify, then commit config.sh in the toolkit"
}

# ---- candidate: grid-wide-screen

PROFILE_NAME="vite-react-themed"
GRID_REL="src/styles/base/_grid.scss"
MAIN_REL="src/styles/main.scss"
PROFILE_GRID="${MASTER_CONFIG}/profiles/${PROFILE_NAME}/${GRID_REL}"
COMPILE_ERR=""
SITES_EQUAL=0
SITES_DIFFER=0
SITES_NO_SASS=0
SITES_COMPILE_FAILED=0
SITES_SKIPPED=0

# Sites that start .flex__wide--N above $medium-screen, each with the breakpoint
# variable (from its own utilities) that the grid takes.
declare -A WIDE_SCREEN_OVERRIDE=(
    [pat.wil.pet]='$large-screen'
)

# Hook describe: prints the one-line --list entry of the grid-wide-screen candidate.
candidate_grid_wide_screen_describe() {
    echo "base/_grid.scss takes a \$wide-screen token; each site keeps its own breakpoint"
}

# Hook sites: prints the sites in scope of the grid-wide-screen candidate, one per line.
candidate_grid_wide_screen_sites() {
    sites_on_profile "$PROFILE_NAME"
}

# Returns 0 when the change is already in place, 1 when it is not, and exits the
# run with an error when only part of it is.
candidate_grid_wide_screen_state() {
    local site var present=0 total=1
    grep -qF -- 'wide-screen: $medium-screen !default;' "$PROFILE_GRID" && present=1
    while IFS= read -r site; do
        var="${WIDE_SCREEN_OVERRIDE[$site]:-}"
        [[ -n "$var" && -f "${PROJECTS_DIR}/${site}/${MAIN_REL}" ]] || continue
        total=$(( total + 1 ))
        if grep -qF -- 'with ($wide-screen:' "${PROJECTS_DIR}/${site}/${MAIN_REL}"; then
            present=$(( present + 1 ))
        fi
    done < <(candidate_grid_wide_screen_sites)
    if (( present == total )); then
        return 0
    elif (( present == 0 )); then
        return 1
    fi
    die "the change is partly in place (${present} of ${total} files); finish or undo it with git before running this"
}

# Builds the new profile grid and each override site's new main.scss under
# SCRATCH. Counts an anchor that does not occur exactly once as an edit failure.
candidate_grid_wide_screen_build() {
    local site var
    local grid_old_use="@use '../utilities' as *;"
    local grid_new_use="${grid_old_use}

// The width from which .flex__wide--N columns start. A site that starts them
// elsewhere passes its own width where it loads this file:
// @use 'base/grid' with (\$wide-screen: util.\$large-screen);
\$wide-screen: \$medium-screen !default;"
    [[ -f "$PROFILE_GRID" ]] || die "profile grid not found: ${PROFILE_GRID}"
    if ! apply_edits "$PROFILE_GRID" "${SCRATCH}/profile_grid.scss" \
        "$grid_old_use" "$grid_new_use" \
        '// Columns from $medium-screen up. Emitted after the large set so a' \
        '// Columns from $wide-screen up. Emitted after the large set so a' \
        '    @include breakpoint($medium-screen) {' \
        '    @include breakpoint($wide-screen) {'; then
        echo "FAIL  ${PROFILE_GRID}: anchor not found exactly once: ${EDIT_BAD_ANCHOR}"
        EDIT_FAILURES=$(( EDIT_FAILURES + 1 ))
    fi
    while IFS= read -r site; do
        var="${WIDE_SCREEN_OVERRIDE[$site]:-}"
        [[ -n "$var" && -f "${PROJECTS_DIR}/${site}/${MAIN_REL}" ]] || continue
        if ! apply_edits "${PROJECTS_DIR}/${site}/${MAIN_REL}" "${SCRATCH}/main.${site}.scss" \
            "@use 'utilities/themes';" \
            "@use 'utilities' as util;
@use 'utilities/themes';" \
            "@use 'base/grid';" \
            "@use 'base/grid' with (\$wide-screen: util.${var});"; then
            echo "FAIL  ${site}/${MAIN_REL}: anchor not found exactly once: ${EDIT_BAD_ANCHOR}"
            EDIT_FAILURES=$(( EDIT_FAILURES + 1 ))
        fi
    done < <(candidate_grid_wide_screen_sites)
}

# Prints the planned edits as diffs against the current files.
candidate_grid_wide_screen_show() {
    local site
    diff -u --label "$PROFILE_GRID" --label "$PROFILE_GRID (planned)" -- "$PROFILE_GRID" "${SCRATCH}/profile_grid.scss" || true
    while IFS= read -r site; do
        [[ -f "${SCRATCH}/main.${site}.scss" ]] || continue
        diff -u --label "${site}/${MAIN_REL}" --label "${site}/${MAIN_REL} (planned)" -- \
            "${PROJECTS_DIR}/${site}/${MAIN_REL}" "${SCRATCH}/main.${site}.scss" || true
    done < <(candidate_grid_wide_screen_sites)
}

# Compiles the stylesheet of site $1 as it is and with the planned edits, and
# counts the result: equal, different, no sass, compile failed or skipped.
candidate_grid_wide_screen_check_site() {
    local site="$1" dir bin before after rc=0
    dir="${PROJECTS_DIR}/${site}"
    if [[ ! -f "${dir}/${MAIN_REL}" || ! -f "${dir}/${GRID_REL}" ]]; then
        echo "SKIP  ${site}: no ${MAIN_REL} or ${GRID_REL}"
        SITES_SKIPPED=$(( SITES_SKIPPED + 1 ))
        return 0
    fi
    bin="${SASS_BIN:-${dir}/node_modules/.bin/sass}"
    if [[ ! -x "$bin" ]]; then
        echo "FAIL  ${site}: sass not executable: ${bin}"
        SITES_NO_SASS=$(( SITES_NO_SASS + 1 ))
        GATE_FAILURES=$(( GATE_FAILURES + 1 ))
        return 0
    fi
    before="${SCRATCH}/before/${site}"
    after="${SCRATCH}/after/${site}"
    mkdir -p -- "$before" "$after"
    cp -a -- "${dir}/src/styles/." "${before}/"
    cp -a -- "${dir}/src/styles/." "${after}/"
    cp -- "${SCRATCH}/profile_grid.scss" "${after}/base/_grid.scss"
    if [[ -f "${SCRATCH}/main.${site}.scss" ]]; then
        cp -- "${SCRATCH}/main.${site}.scss" "${after}/main.scss"
    fi
    compile_css "$bin" "${dir}/node_modules" "${before}/main.scss" "${SCRATCH}/${site}.before.css" || rc=$?
    if (( rc != 0 )); then
        echo "FAIL  ${site}: current stylesheet does not compile: ${COMPILE_ERR}"
        SITES_COMPILE_FAILED=$(( SITES_COMPILE_FAILED + 1 ))
        GATE_FAILURES=$(( GATE_FAILURES + 1 ))
        return 0
    fi
    compile_css "$bin" "${dir}/node_modules" "${after}/main.scss" "${SCRATCH}/${site}.after.css" || rc=$?
    if (( rc != 0 )); then
        echo "FAIL  ${site}: stylesheet with the edits does not compile: ${COMPILE_ERR}"
        SITES_COMPILE_FAILED=$(( SITES_COMPILE_FAILED + 1 ))
        GATE_FAILURES=$(( GATE_FAILURES + 1 ))
        return 0
    fi
    if cmp -s -- "${SCRATCH}/${site}.before.css" "${SCRATCH}/${site}.after.css"; then
        echo "SAME  ${site}: compiled CSS identical"
        SITES_EQUAL=$(( SITES_EQUAL + 1 ))
        GATE_PASSED=$(( GATE_PASSED + 1 ))
    else
        echo "DIFF  ${site}: compiled CSS differs"
        diff -u -- "${SCRATCH}/${site}.before.css" "${SCRATCH}/${site}.after.css" | head -n 40 || true
        SITES_DIFFER=$(( SITES_DIFFER + 1 ))
        GATE_FAILURES=$(( GATE_FAILURES + 1 ))
    fi
}

# Hook targets: prints each existing file the grid-wide-screen run will overwrite, one per line.
candidate_grid_wide_screen_targets() {
    local site
    echo "$PROFILE_GRID"
    for site in "${!WIDE_SCREEN_OVERRIDE[@]}"; do
        [[ -f "${SCRATCH}/main.${site}.scss" ]] && echo "${PROJECTS_DIR}/${site}/${MAIN_REL}"
    done
    return 0
}

# Hook summary: prints the count lines of the grid-wide-screen candidate.
candidate_grid_wide_screen_summary() {
    echo "sites with identical CSS:    ${SITES_EQUAL}"
    echo "sites with different CSS:    ${SITES_DIFFER}"
    echo "sites without sass:          ${SITES_NO_SASS}"
    echo "sites that did not compile:  ${SITES_COMPILE_FAILED}"
    echo "sites skipped:               ${SITES_SKIPPED}"
}

# Hook write: copies the staged grid-wide-screen files into place and prints one line each.
candidate_grid_wide_screen_write() {
    local site
    cp -- "${SCRATCH}/profile_grid.scss" "$PROFILE_GRID"
    echo "wrote ${PROFILE_GRID}"
    for site in "${!WIDE_SCREEN_OVERRIDE[@]}"; do
        [[ -f "${SCRATCH}/main.${site}.scss" ]] || continue
        cp -- "${SCRATCH}/main.${site}.scss" "${PROJECTS_DIR}/${site}/${MAIN_REL}"
        echo "wrote ${PROJECTS_DIR}/${site}/${MAIN_REL}"
    done
}

# Hook next: prints the step to run after the grid-wide-screen write.
candidate_grid_wide_screen_next() {
    echo "next: bash ${SCRIPT_DIR}/site.sh update <site> --apply for each site named above, then bash ${SCRIPT_DIR}/site.sh verify"
}

# ---- candidate: theme

THEME_PACK="theme"
THEME_REL="src/utils/theme.ts"
THEME_CONFIG_REL="src/utils/theme.config.ts"
THEME_SITES=(alumni eidetus petlia nine-lives-ikigai health-protocol)

# A site whose theme.ts holds no settings takes fixed ones: "<THEME_TOGGLE>
# <DEFAULT_THEME>". health-protocol shows the toggle, and DEFAULT_THEME has no
# effect while THEME_TOGGLE is true.
declare -A THEME_FIXED=(
    [health-protocol]="true light"
)

# Prints the Python program behind the theme gate. "constants SITE_DIR FIXED"
# prints "<toggle> <default>", read from the site's theme.ts or from FIXED.
# "gate SITE SITE_DIR PROFILE_DIR FIXED" checks the site and prints one OK line
# or a FAIL line per problem.
theme_gate_source() {
    cat <<'PY'
import difflib
import posixpath
import re
import sys
from pathlib import Path

# The code of theme.ts after its settings starts at this comment in the shared
# file and in every site's file.
TAIL_MARK = "// The saved choice."
GUARD = "  if (!THEME_TOGGLE) return DEFAULT_THEME;\n"
TOGGLE_RE = re.compile(r"^export const THEME_TOGGLE = (true|false);$", re.M)
DEFAULT_RE = re.compile(r"^export const DEFAULT_THEME: Theme = '(light|dark)';$", re.M)
IMPORT_RE = re.compile(r"import\s+([^;]*?)\s+from\s+['\"]([^'\"]+)['\"]")
EXPORT_DECL_RE = re.compile(r"export\s+(?:function|const|let|class|type|interface)\s+(\w+)")
EXPORT_LIST_RE = re.compile(r"export\s*\{([^}]*)\}")
INDEX_TOGGLE_RE = re.compile(r"\bTOGGLE\s*=\s*(true|false)")
INDEX_DEFAULT_RE = re.compile(r"\bDEFAULT_THEME\s*=\s*['\"](light|dark)['\"]")
SHARED_REL = "src/utils/theme"
THEME_REL = "src/utils/theme.ts"


def tail(text):
    """Returns the text from the marker on, or None unless the marker occurs once."""
    if text.count(TAIL_MARK) != 1:
        return None
    return text[text.index(TAIL_MARK):]


def settings(site_dir, fixed):
    """Returns (toggle, default) from FIXED or the site's theme.ts, or None."""
    if fixed:
        toggle, default = fixed.split()
        return toggle, default
    text = (site_dir / THEME_REL).read_text(encoding="utf-8")
    toggles = TOGGLE_RE.findall(text)
    defaults = DEFAULT_RE.findall(text)
    if len(toggles) != 1 or len(defaults) != 1:
        return None
    return toggles[0], defaults[0]


def exports_of(text):
    names = set(EXPORT_DECL_RE.findall(text))
    for group in EXPORT_LIST_RE.findall(text):
        for part in group.split(","):
            part = part.strip()
            if part:
                names.add(part.split(" as ")[-1].strip())
    return names


def imported_names(site_dir):
    """Returns ({name: [files]}, [problems]) for every import of utils/theme."""
    names = {}
    problems = []
    for path in sorted((site_dir / "src").rglob("*")):
        if path.suffix not in (".ts", ".tsx"):
            continue
        rel = path.relative_to(site_dir).as_posix()
        text = path.read_text(encoding="utf-8")
        for clause, spec in IMPORT_RE.findall(text):
            if not spec.startswith("."):
                continue
            if posixpath.normpath(posixpath.join(posixpath.dirname(rel), spec)) != SHARED_REL:
                continue
            body = re.sub(r"^type\s+", "", clause.strip())
            braces = re.fullmatch(r"\{([^}]*)\}", body)
            if braces is None:
                problems.append(rel + " imports utils/theme in a form the gate does not read: " + clause.strip())
                continue
            for part in braces.group(1).split(","):
                name = re.sub(r"^type\s+", "", part.strip()).split(" as ")[0].strip()
                if name:
                    names.setdefault(name, []).append(rel)
    return names, problems


def gate(site, site_dir, profile_dir, fixed):
    failures = []
    site_text = (site_dir / THEME_REL).read_text(encoding="utf-8")
    shared_text = (profile_dir / THEME_REL).read_text(encoding="utf-8")

    site_tail = tail(site_text)
    shared_tail = tail(shared_text)
    if site_tail is None or shared_tail is None:
        failures.append("theme.ts: the marker '" + TAIL_MARK + "' does not occur exactly once in the site's file and the shared file")
    else:
        expected = shared_tail
        if fixed:
            if GUARD not in shared_tail:
                failures.append("the shared theme.ts lacks the line the fixed-settings check removes")
            expected = shared_tail.replace(GUARD, "", 1)
        if site_tail != expected:
            diff = list(difflib.unified_diff(expected.splitlines(), site_tail.splitlines(), "shared", "site", lineterm="", n=0))
            failures.append("theme.ts differs from the shared file beyond its settings:\n      " + "\n      ".join(diff[:12]))

    values = settings(site_dir, fixed)
    if values is None:
        failures.append("theme.ts: THEME_TOGGLE and DEFAULT_THEME are not each declared once in the expected form")

    shared_exports = exports_of(shared_text)
    names, problems = imported_names(site_dir)
    failures.extend(problems)
    for name, files in sorted(names.items()):
        if name not in shared_exports:
            failures.append(", ".join(sorted(set(files))) + " import " + name + " from utils/theme, which the shared file does not export")

    if not fixed and values is not None:
        html = (site_dir / "index.html").read_text(encoding="utf-8") if (site_dir / "index.html").is_file() else ""
        toggles = INDEX_TOGGLE_RE.findall(html)
        defaults = INDEX_DEFAULT_RE.findall(html)
        if len(toggles) != 1 or len(defaults) != 1:
            shown = [str(number) + ": " + line.strip() for number, line in enumerate(html.splitlines(), 1) if "TOGGLE" in line or "DEFAULT_THEME" in line]
            failures.append("index.html: TOGGLE and DEFAULT_THEME are not each set once in the expected form; lines that mention them:\n      " + "\n      ".join(shown[:8] or ["(none)"]))
        elif (toggles[0], defaults[0]) != values:
            failures.append("index.html sets TOGGLE = " + toggles[0] + " and DEFAULT_THEME = " + defaults[0] + ", theme.ts sets " + values[0] + " and " + values[1])

    if failures:
        for message in failures:
            print("FAIL  " + site + ": " + message)
        return 1
    note = "settings fixed" if fixed else "index.html agrees"
    print("OK    " + site + ": THEME_TOGGLE = " + values[0] + ", DEFAULT_THEME = " + values[1] + " (" + note + "; " + str(len(names)) + " imported names found in the shared file)")
    return 0


mode = sys.argv[1]
if mode == "constants":
    found = settings(Path(sys.argv[2]), sys.argv[3])
    if found is None:
        print("FAIL  " + sys.argv[2] + "/" + THEME_REL + ": THEME_TOGGLE and DEFAULT_THEME are not each declared once in the expected form")
        sys.exit(1)
    print(found[0], found[1])
elif mode == "gate":
    sys.exit(gate(sys.argv[2], Path(sys.argv[3]), Path(sys.argv[4]), sys.argv[5]))
else:
    sys.exit("unknown mode: " + mode)
PY
}

# Hook describe: prints the one-line --list entry of the theme candidate.
candidate_theme_describe() {
    echo "the theme pack: shared theme.ts and ThemeToggle.tsx, each site's settings in theme.config.ts"
}

# Hook sites: prints the sites in scope of the theme candidate, one per line.
candidate_theme_sites() {
    printf '%s\n' "${THEME_SITES[@]}"
}

# Returns 0 when the change is already in place, 1 when none of it is, and exits
# the run with an error when only part of it is. Per site the parts are: the site
# lists the pack, theme.config.ts exists, and theme.ts equals the shared file.
candidate_theme_state() {
    local site present=0 total=0
    for site in "${THEME_SITES[@]}"; do
        require_pack_site "$site" "$THEME_PACK"
        total=$(( total + 3 ))
        pack_listed "$site" "$THEME_PACK" && present=$(( present + 1 ))
        [[ -f "${PROJECTS_DIR}/${site}/${THEME_CONFIG_REL}" ]] && present=$(( present + 1 ))
        cmp -s -- "$(profile_dir_of "$site")/${THEME_REL}" "${PROJECTS_DIR}/${site}/${THEME_REL}" && present=$(( present + 1 ))
    done
    if (( present == total )); then
        return 0
    elif (( present == 0 )); then
        return 1
    fi
    die "the change is partly in place (${present} of ${total} parts); finish or undo it with git before running this"
}

# Stages each site's theme.config.ts (the profile's seed with the site's own
# settings) and the config.sh that lists the sites, under SCRATCH. Counts each
# site whose settings cannot be read and each failed anchor as an edit failure.
candidate_theme_build() {
    local site profile_dir seed fixed line toggle default seed_toggle seed_default
    mkdir -p -- "${SCRATCH}/theme"
    for site in "${THEME_SITES[@]}"; do
        profile_dir="$(profile_dir_of "$site")"
        seed="${profile_dir}/${THEME_CONFIG_REL}"
        fixed="${THEME_FIXED[$site]:-}"
        if ! line="$(python3 -I -c "$(theme_gate_source)" constants "${PROJECTS_DIR}/${site}" "$fixed")"; then
            echo "$line"
            EDIT_FAILURES=$(( EDIT_FAILURES + 1 ))
            continue
        fi
        read -r toggle default <<< "$line"
        seed_toggle="$(sed -n 's/^export const THEME_TOGGLE = \(true\|false\);$/\1/p' "$seed")"
        seed_default="$(sed -n "s/^export const DEFAULT_THEME = '\\(light\\|dark\\)';\$/\\1/p" "$seed")"
        if [[ -z "$seed_toggle" || -z "$seed_default" ]]; then
            echo "FAIL  ${seed}: THEME_TOGGLE and DEFAULT_THEME are not each declared once in the expected form"
            EDIT_FAILURES=$(( EDIT_FAILURES + 1 ))
            continue
        fi
        if ! apply_edits "$seed" "${SCRATCH}/theme/${site}.config.ts" \
            "export const THEME_TOGGLE = ${seed_toggle};" "export const THEME_TOGGLE = ${toggle};" \
            "export const DEFAULT_THEME = '${seed_default}';" "export const DEFAULT_THEME = '${default}';"; then
            echo "FAIL  ${seed}: anchor not found exactly once: ${EDIT_BAD_ANCHOR}"
            EDIT_FAILURES=$(( EDIT_FAILURES + 1 ))
        fi
    done
    stage_pack_config "$THEME_PACK" "${THEME_SITES[@]}"
}

# Prints each site's planned theme.ts change, its new theme.config.ts and the
# config.sh change.
candidate_theme_show() {
    local site
    for site in "${THEME_SITES[@]}"; do
        [[ -f "${SCRATCH}/theme/${site}.config.ts" ]] || continue
        diff -u --label "${site}/${THEME_REL}" --label "${site}/${THEME_REL} (planned)" -- \
            "${PROJECTS_DIR}/${site}/${THEME_REL}" "$(profile_dir_of "$site")/${THEME_REL}" || true
        echo "new file ${site}/${THEME_CONFIG_REL}:"
        grep -E '^export const' "${SCRATCH}/theme/${site}.config.ts"
        echo
    done
    show_pack_config
}

# Runs the gate for site $1 and adds one to GATE_PASSED or GATE_FAILURES.
candidate_theme_check_site() {
    local site="$1" profile_dir ok=1 out
    profile_dir="$(profile_dir_of "$site")"
    if ! out="$(python3 -I -c "$(theme_gate_source)" gate "$site" "${PROJECTS_DIR}/${site}" "$profile_dir" "${THEME_FIXED[$site]:-}")"; then
        ok=0
    fi
    echo "$out"
    check_pack_overwrite "$site" "$THEME_PACK" "$THEME_REL" || ok=0
    if [[ -e "${PROJECTS_DIR}/${site}/${THEME_CONFIG_REL}" ]]; then
        echo "FAIL  ${site}: ${THEME_CONFIG_REL} exists; the site owns it and the run does not overwrite it"
        ok=0
    fi
    if (( ok )); then
        GATE_PASSED=$(( GATE_PASSED + 1 ))
    else
        GATE_FAILURES=$(( GATE_FAILURES + 1 ))
    fi
}

# Hook targets: prints each existing file the theme run will overwrite, one per line.
candidate_theme_targets() {
    local site
    for site in "${THEME_SITES[@]}"; do
        echo "${PROJECTS_DIR}/${site}/${THEME_REL}"
    done
    echo "${SCRIPT_DIR}/config.sh"
}

# Hook summary: prints the count lines of the theme candidate.
candidate_theme_summary() {
    echo "sites in scope:              ${#THEME_SITES[@]}"
    echo "sites passing the gate:      ${GATE_PASSED}"
    echo "sites failing the gate:      ${GATE_FAILURES}"
}

# Writes each site's theme.config.ts (never over an existing file) and the shared
# theme.ts, then config.sh.
candidate_theme_write() {
    local site dest
    for site in "${THEME_SITES[@]}"; do
        dest="${PROJECTS_DIR}/${site}/${THEME_CONFIG_REL}"
        [[ ! -e "$dest" ]] || die "appeared while running: ${dest}"
        cp -- "${SCRATCH}/theme/${site}.config.ts" "$dest"
        echo "wrote ${dest}"
        cp -- "$(profile_dir_of "$site")/${THEME_REL}" "${PROJECTS_DIR}/${site}/${THEME_REL}"
        echo "wrote ${PROJECTS_DIR}/${site}/${THEME_REL}"
    done
    cp -- "${SCRATCH}/config.sh" "${SCRIPT_DIR}/config.sh"
    echo "wrote ${SCRIPT_DIR}/config.sh"
}

# Hook next: prints the step to run after the theme write.
candidate_theme_next() {
    echo "next: bash ${SCRIPT_DIR}/site.sh drift, then bash ${SCRIPT_DIR}/site.sh verify, then commit in each site named above"
}

# ---- candidate: section

SECTION_PACK="section"
SECTION_SITES=(eidetus petlia health-protocol)

# Hook describe: prints the one-line --list entry of the section candidate.
candidate_section_describe() {
    echo "the section pack: PageSection.tsx, held identically by three sites"
}
# Hook sites: prints the sites in scope of the section candidate, one per line.
candidate_section_sites() { printf '%s\n' "${SECTION_SITES[@]}"; }
# Hook state: reports whether the section change is in place (0 when it is, 1 when none of it is).
candidate_section_state() { listing_state "$SECTION_PACK" "${SECTION_SITES[@]}"; }
# Hook build: stages the files the section candidate edits under SCRATCH.
candidate_section_build() { stage_pack_config "$SECTION_PACK" "${SECTION_SITES[@]}"; }
# Hook show: prints the planned section edits as diffs.
candidate_section_show() { show_pack_config; }
# Hook check_site: runs the section gate for the site $1.
candidate_section_check_site() { listing_check_site "$SECTION_PACK" "$1"; }
# Hook targets: prints each existing file the section run will overwrite, one per line.
candidate_section_targets() { echo "${SCRIPT_DIR}/config.sh"; }
# Hook summary: prints the count lines of the section candidate.
candidate_section_summary() { listing_summary "${#SECTION_SITES[@]}"; }
# Hook write: copies the staged section files into place and prints one line each.
candidate_section_write() { listing_write; }
# Hook next: prints the step to run after the section write.
candidate_section_next() { listing_next; }

# ---- candidate: layout

LAYOUT_PACK="layout"
LAYOUT_SITES=(eidetus petlia health-protocol)

# Hook describe: prints the one-line --list entry of the layout candidate.
candidate_layout_describe() {
    echo "the layout pack: useElementHeight.ts, held identically by three sites"
}
# Hook sites: prints the sites in scope of the layout candidate, one per line.
candidate_layout_sites() { printf '%s\n' "${LAYOUT_SITES[@]}"; }
# Hook state: reports whether the layout change is in place (0 when it is, 1 when none of it is).
candidate_layout_state() { listing_state "$LAYOUT_PACK" "${LAYOUT_SITES[@]}"; }
# Hook build: stages the files the layout candidate edits under SCRATCH.
candidate_layout_build() { stage_pack_config "$LAYOUT_PACK" "${LAYOUT_SITES[@]}"; }
# Hook show: prints the planned layout edits as diffs.
candidate_layout_show() { show_pack_config; }
# Hook check_site: runs the layout gate for the site $1.
candidate_layout_check_site() { listing_check_site "$LAYOUT_PACK" "$1"; }
# Hook targets: prints each existing file the layout run will overwrite, one per line.
candidate_layout_targets() { echo "${SCRIPT_DIR}/config.sh"; }
# Hook summary: prints the count lines of the layout candidate.
candidate_layout_summary() { listing_summary "${#LAYOUT_SITES[@]}"; }
# Hook write: copies the staged layout files into place and prints one line each.
candidate_layout_write() { listing_write; }
# Hook next: prints the step to run after the layout write.
candidate_layout_next() { listing_next; }

# ---- text packs: a component whose site text moves to a site-owned config file

# Prints the Python program behind the gate of a text pack. The pack's component
# is a template: each site's text is a token such as {FOOTER_LINE_ONE}, and one
# line imports the tokens from the site's config file. A site's component matches
# when it equals the template without that import line and with each token
# replaced by one line of text (a token that occurs twice takes the same text).
# The component, config file and import path come from the environment
# (TP_COMPONENT, TP_CONFIG, TP_IMPORT), and TP_ONE and TP_MANY name one text and
# several texts in messages.
# "check SITE SITE_DIR PROFILE_DIR" prints one OK line or one FAIL line and ends
# with status 0 or 1. "seed SITE_DIR PROFILE_DIR OUT" writes the profile's seed
# file to OUT with the site's text and prints each value.
text_pack_gate_source() {
    cat <<'PY'
import os
import re
import sys
from pathlib import Path

COMPONENT_REL = os.environ["TP_COMPONENT"]
CONFIG_REL = os.environ["TP_CONFIG"]
IMPORT_MODULE = os.environ["TP_IMPORT"]
NAME = os.path.basename(COMPONENT_REL)
IMPORT_LINE_RE = re.compile(r"^import \{[^}\n]*\} from '" + re.escape(IMPORT_MODULE) + r"';\n", re.M)
SEED_LINE_RE = re.compile(r"^export const ([A-Z][A-Z0-9_]*) = '[^'\n]*';$", re.M)
FORBIDDEN = re.compile(r"""['\\{}<>]""")


def amount(count):
    return os.environ["TP_ONE"] if count == 1 else f"{count} " + os.environ["TP_MANY"]


def strip_import(template):
    """Returns the template without its one config import line, or None."""
    found = list(IMPORT_LINE_RE.finditer(template))
    if len(found) != 1:
        return None
    before, after = template[:found[0].start()], template[found[0].end():]
    if before.endswith("\n\n") and after.startswith("\n"):
        after = after[1:]
    return before + after


def match(text, template, tokens):
    """Returns {token: literal} when text equals the template with each token
    replaced by one line of text, or None."""
    body = strip_import(template)
    if body is None:
        return None
    alternatives = "|".join(r"\$?" + re.escape("{" + token + "}") for token in tokens)
    pieces = re.split("(" + alternatives + ")", body)
    seen = []
    pattern = ""
    for piece in pieces:
        bare = piece[1:] if piece.startswith("$") else piece
        name = bare[1:-1]
        if bare.startswith("{") and name in tokens:
            if name in seen:
                pattern += "(?P=" + name + ")"
            else:
                pattern += "(?P<" + name + ">[^{}<>\n]+?)"
                seen.append(name)
        else:
            pattern += re.escape(piece)
    if sorted(seen) != sorted(tokens):
        return None
    found = re.fullmatch(pattern, text, re.S)
    return None if found is None else {name: found.group(name) for name in tokens}


def read_values(site_dir, profile_dir):
    """Returns ({token: literal}, seed text, None) or (None, None, problem)."""
    for rel in (COMPONENT_REL, CONFIG_REL):
        if not (profile_dir / rel).is_file():
            return None, None, f"not found: {profile_dir / rel}"
    template = (profile_dir / COMPONENT_REL).read_text(encoding="utf-8")
    seed = (profile_dir / CONFIG_REL).read_text(encoding="utf-8")
    tokens = SEED_LINE_RE.findall(seed)
    if not tokens:
        return None, None, f"{profile_dir / CONFIG_REL} declares no exported text in the expected form"
    path = site_dir / COMPONENT_REL
    if not path.is_file():
        return None, None, f"not found: {path}"
    values = match(path.read_text(encoding="utf-8"), template, tokens)
    if values is None:
        return None, None, f"{path} differs from the pack's copy by more than {amount(len(tokens))}"
    for token, literal in values.items():
        if FORBIDDEN.search(literal):
            return None, None, f"{path}: the text of {token} holds a character the config cannot carry"
    return values, seed, None


def main():
    mode = sys.argv[1]
    if mode == "check":
        site, site_dir, profile_dir = sys.argv[2], Path(sys.argv[3]), Path(sys.argv[4])
        values, _, problem = read_values(site_dir, profile_dir)
        if problem:
            print("FAIL  " + site + ": " + problem)
            return 1
        print(f"OK    {site}: {NAME} equals the pack's copy apart from {amount(len(values))}")
        return 0
    if mode == "seed":
        site_dir, profile_dir, out = Path(sys.argv[2]), Path(sys.argv[3]), Path(sys.argv[4])
        values, seed, problem = read_values(site_dir, profile_dir)
        if problem:
            print("FAIL  " + problem)
            return 1
        for token, literal in values.items():
            pattern = re.compile(r"^(export const " + token + r" = ')[^'\n]*(';)$", re.M)
            if len(pattern.findall(seed)) != 1:
                print(f"FAIL  {profile_dir / CONFIG_REL}: {token} is not declared once")
                return 1
            seed = pattern.sub(lambda m: m.group(1) + literal + m.group(2), seed)
            print(f"{token} = '{literal}'")
        out.write_text(seed, encoding="utf-8")
        return 0
    sys.exit("unknown mode: " + mode)


sys.exit(main())
PY
}

# Runs the text pack gate: text_pack_gate COMPONENT CONFIG IMPORT ONE MANY MODE ARGS...
text_pack_gate() {
    local component="$1" config="$2" module="$3" one="$4" many="$5"
    shift 5
    TP_COMPONENT="$component" TP_CONFIG="$config" TP_IMPORT="$module" TP_ONE="$one" TP_MANY="$many" \
        python3 -I -c "$(text_pack_gate_source)" "$@"
}

# textpack_state PACK COMPONENT CONFIG SITE...
# Returns 0 when the change is already in place, 1 when none of it is, and exits
# the run with an error when only part of it is. Per site the parts are: the site
# lists the pack, its config file exists, and its component equals the pack's.
textpack_state() {
    local pack="$1" component="$2" config="$3" site present=0 total=0
    shift 3
    for site in "$@"; do
        require_pack_site "$site" "$pack"
        total=$(( total + 3 ))
        pack_listed "$site" "$pack" && present=$(( present + 1 ))
        [[ -f "${PROJECTS_DIR}/${site}/${config}" ]] && present=$(( present + 1 ))
        cmp -s -- "$(profile_dir_of "$site")/${component}" "${PROJECTS_DIR}/${site}/${component}" && present=$(( present + 1 ))
    done
    if (( present == total )); then
        return 0
    elif (( present == 0 )); then
        return 1
    fi
    die "the change is partly in place (${present} of ${total} parts); finish or undo it with git before running this"
}

# textpack_build PACK GATE SITE...  (GATE is the name of the pack's gate function)
# Stages each site's config file (the profile's seed with the site's own text)
# under SCRATCH, and the config.sh that lists the sites. Counts each site whose
# text cannot be read as an edit failure.
textpack_build() {
    local pack="$1" gate="$2" site line
    shift 2
    mkdir -p -- "${SCRATCH}/${pack}"
    for site in "$@"; do
        if ! line="$("$gate" seed "${PROJECTS_DIR}/${site}" "$(profile_dir_of "$site")" "${SCRATCH}/${pack}/${site}.config.ts")"; then
            echo "FAIL  ${site}: ${line#FAIL  }"
            EDIT_FAILURES=$(( EDIT_FAILURES + 1 ))
        fi
    done
    stage_pack_config "$pack" "$@"
}

# textpack_show PACK COMPONENT CONFIG SITE...
# Prints each site's planned component change, its new config values and the
# config.sh change.
textpack_show() {
    local pack="$1" component="$2" config="$3" site
    shift 3
    for site in "$@"; do
        [[ -f "${SCRATCH}/${pack}/${site}.config.ts" ]] || continue
        diff -u --label "${site}/${component}" --label "${site}/${component} (planned)" -- \
            "${PROJECTS_DIR}/${site}/${component}" "$(profile_dir_of "$site")/${component}" || true
        echo "new file ${site}/${config}:"
        grep -E '^(export const |\$)' "${SCRATCH}/${pack}/${site}.config.ts"
        echo
    done
    show_pack_config
}

# textpack_gate_ok PACK GATE COMPONENT CONFIG REQUIRES SITE
# Runs the text pack gate for the site and prints its lines. Returns 1 when the
# component differs from the template, the pack's own files differ, a required
# pack is not listed or the site's config file exists. REQUIRES is a
# space-separated list of packs the site must list already.
textpack_gate_ok() {
    local pack="$1" gate="$2" component="$3" config="$4" requires="$5" site="$6" ok=1 out need
    if ! out="$("$gate" check "$site" "${PROJECTS_DIR}/${site}" "$(profile_dir_of "$site")")"; then
        ok=0
    fi
    echo "$out"
    check_pack_overwrite "$site" "$pack" "$component" || ok=0
    for need in $requires; do
        if ! pack_listed "$site" "$need"; then
            echo "FAIL  ${site}: the ${pack} pack requires the ${need} pack, which ${site} does not list"
            ok=0
        fi
    done
    if [[ -e "${PROJECTS_DIR}/${site}/${config}" ]]; then
        echo "FAIL  ${site}: ${config} exists; the site owns it and the run does not overwrite it"
        ok=0
    fi
    (( ok ))
}

# textpack_check_site PACK GATE COMPONENT CONFIG REQUIRES SITE
# Runs textpack_gate_ok and adds one to GATE_PASSED or GATE_FAILURES.
textpack_check_site() {
    if textpack_gate_ok "$@"; then
        GATE_PASSED=$(( GATE_PASSED + 1 ))
    else
        GATE_FAILURES=$(( GATE_FAILURES + 1 ))
    fi
}

# textpack_targets COMPONENT SITE...
textpack_targets() {
    local component="$1" site
    shift
    for site in "$@"; do
        echo "${PROJECTS_DIR}/${site}/${component}"
    done
    echo "${SCRIPT_DIR}/config.sh"
}

# textpack_write PACK COMPONENT CONFIG SITE...
# Writes each site's config file (never over an existing file) and the shared
# component, then config.sh.
textpack_write() {
    local pack="$1" component="$2" config="$3" site dest
    shift 3
    for site in "$@"; do
        dest="${PROJECTS_DIR}/${site}/${config}"
        [[ ! -e "$dest" ]] || die "appeared while running: ${dest}"
        cp -- "${SCRATCH}/${pack}/${site}.config.ts" "$dest"
        echo "wrote ${dest}"
        cp -- "$(profile_dir_of "$site")/${component}" "${PROJECTS_DIR}/${site}/${component}"
        echo "wrote ${PROJECTS_DIR}/${site}/${component}"
    done
    cp -- "${SCRATCH}/config.sh" "${SCRIPT_DIR}/config.sh"
    echo "wrote ${SCRIPT_DIR}/config.sh"
}

# Prints the step to run after a text-pack write.
textpack_next() {
    echo "next: bash ${SCRIPT_DIR}/site.sh drift, then bash ${SCRIPT_DIR}/site.sh verify, then commit in each site named above and config.sh in the toolkit"
}

# ---- candidate: footer

FOOTER_PACK="footer"
FOOTER_REL="src/components/Footer.tsx"
FOOTER_CONFIG_REL="src/utils/footer.config.ts"
FOOTER_SITES=(eidetus petlia health-protocol)

# Runs the shared pack gate for the footer pack on the site given in $@.
footer_gate() { text_pack_gate "$FOOTER_REL" "$FOOTER_CONFIG_REL" "../utils/footer.config" "1 line of text" "lines of text" "$@"; }

# Hook describe: prints the one-line --list entry of the footer candidate.
candidate_footer_describe() { echo "the footer pack: shared Footer.tsx, each site's text in footer.config.ts"; }
# Hook sites: prints the sites in scope of the footer candidate, one per line.
candidate_footer_sites() { printf '%s\n' "${FOOTER_SITES[@]}"; }
# Hook state: reports whether the footer change is in place (0 when it is, 1 when none of it is).
candidate_footer_state() { textpack_state "$FOOTER_PACK" "$FOOTER_REL" "$FOOTER_CONFIG_REL" "${FOOTER_SITES[@]}"; }
# Hook build: stages the files the footer candidate edits under SCRATCH.
candidate_footer_build() { textpack_build "$FOOTER_PACK" footer_gate "${FOOTER_SITES[@]}"; }
# Hook show: prints the planned footer edits as diffs.
candidate_footer_show() { textpack_show "$FOOTER_PACK" "$FOOTER_REL" "$FOOTER_CONFIG_REL" "${FOOTER_SITES[@]}"; }
# Hook check_site: runs the footer gate for the site $1.
candidate_footer_check_site() { textpack_check_site "$FOOTER_PACK" footer_gate "$FOOTER_REL" "$FOOTER_CONFIG_REL" "" "$1"; }
# Hook targets: prints each existing file the footer run will overwrite, one per line.
candidate_footer_targets() { textpack_targets "$FOOTER_REL" "${FOOTER_SITES[@]}"; }
# Hook summary: prints the count lines of the footer candidate.
candidate_footer_summary() { listing_summary "${#FOOTER_SITES[@]}"; }
# Hook write: copies the staged footer files into place and prints one line each.
candidate_footer_write() { textpack_write "$FOOTER_PACK" "$FOOTER_REL" "$FOOTER_CONFIG_REL" "${FOOTER_SITES[@]}"; }
# Hook next: prints the step to run after the footer write.
candidate_footer_next() { textpack_next; }

# ---- candidate: header

HEADER_PACK="header"
HEADER_REL="src/components/Header.tsx"
HEADER_CONFIG_REL="src/utils/header.config.ts"
HEADER_SITES=(eidetus petlia)

# Runs the shared pack gate for the header pack on the site given in $@.
header_gate() { text_pack_gate "$HEADER_REL" "$HEADER_CONFIG_REL" "../utils/header.config" "the logo text" "logo texts" "$@"; }

# Hook describe: prints the one-line --list entry of the header candidate.
candidate_header_describe() { echo "the header pack: shared Header.tsx, each site's logo text in header.config.ts"; }
# Hook sites: prints the sites in scope of the header candidate, one per line.
candidate_header_sites() { printf '%s\n' "${HEADER_SITES[@]}"; }
# Hook state: reports whether the header change is in place (0 when it is, 1 when none of it is).
candidate_header_state() { textpack_state "$HEADER_PACK" "$HEADER_REL" "$HEADER_CONFIG_REL" "${HEADER_SITES[@]}"; }
# Hook build: stages the files the header candidate edits under SCRATCH.
candidate_header_build() { textpack_build "$HEADER_PACK" header_gate "${HEADER_SITES[@]}"; }
# Hook show: prints the planned header edits as diffs.
candidate_header_show() { textpack_show "$HEADER_PACK" "$HEADER_REL" "$HEADER_CONFIG_REL" "${HEADER_SITES[@]}"; }
# Hook check_site: runs the header gate for the site $1.
candidate_header_check_site() { textpack_check_site "$HEADER_PACK" header_gate "$HEADER_REL" "$HEADER_CONFIG_REL" "theme scroll" "$1"; }
# Hook targets: prints each existing file the header run will overwrite, one per line.
candidate_header_targets() { textpack_targets "$HEADER_REL" "${HEADER_SITES[@]}"; }
# Hook summary: prints the count lines of the header candidate.
candidate_header_summary() { listing_summary "${#HEADER_SITES[@]}"; }
# Hook write: copies the staged header files into place and prints one line each.
candidate_header_write() { textpack_write "$HEADER_PACK" "$HEADER_REL" "$HEADER_CONFIG_REL" "${HEADER_SITES[@]}"; }
# Hook next: prints the step to run after the header write.
candidate_header_next() { textpack_next; }

# ---- candidate: page-layout

PAGE_LAYOUT_PACK="page-layout"
PAGE_LAYOUT_REL="src/components/Layout.tsx"
PAGE_LAYOUT_CONFIG_REL="src/utils/layout.config.ts"
PAGE_LAYOUT_SITES=(eidetus petlia)

# Runs the shared pack gate for the page-layout pack on the site given in $@.
page_layout_gate() { text_pack_gate "$PAGE_LAYOUT_REL" "$PAGE_LAYOUT_CONFIG_REL" "../utils/layout.config" "the site name" "site names" "$@"; }

# Hook describe: prints the one-line --list entry of the page-layout candidate.
candidate_page_layout_describe() { echo "the page-layout pack: shared Layout.tsx, each site's name in layout.config.ts"; }
# Hook sites: prints the sites in scope of the page-layout candidate, one per line.
candidate_page_layout_sites() { printf '%s\n' "${PAGE_LAYOUT_SITES[@]}"; }
# Hook state: reports whether the page-layout change is in place (0 when it is, 1 when none of it
# is).
candidate_page_layout_state() { textpack_state "$PAGE_LAYOUT_PACK" "$PAGE_LAYOUT_REL" "$PAGE_LAYOUT_CONFIG_REL" "${PAGE_LAYOUT_SITES[@]}"; }
# Hook build: stages the files the page-layout candidate edits under SCRATCH.
candidate_page_layout_build() { textpack_build "$PAGE_LAYOUT_PACK" page_layout_gate "${PAGE_LAYOUT_SITES[@]}"; }
# Hook show: prints the planned page-layout edits as diffs.
candidate_page_layout_show() { textpack_show "$PAGE_LAYOUT_PACK" "$PAGE_LAYOUT_REL" "$PAGE_LAYOUT_CONFIG_REL" "${PAGE_LAYOUT_SITES[@]}"; }
# Hook check_site: runs the page-layout gate for the site $1.
candidate_page_layout_check_site() { textpack_check_site "$PAGE_LAYOUT_PACK" page_layout_gate "$PAGE_LAYOUT_REL" "$PAGE_LAYOUT_CONFIG_REL" "layout footer scroll header" "$1"; }
# Hook targets: prints each existing file the page-layout run will overwrite, one per line.
candidate_page_layout_targets() { textpack_targets "$PAGE_LAYOUT_REL" "${PAGE_LAYOUT_SITES[@]}"; }
# Hook summary: prints the count lines of the page-layout candidate.
candidate_page_layout_summary() { listing_summary "${#PAGE_LAYOUT_SITES[@]}"; }
# Hook write: copies the staged page-layout files into place and prints one line each.
candidate_page_layout_write() { textpack_write "$PAGE_LAYOUT_PACK" "$PAGE_LAYOUT_REL" "$PAGE_LAYOUT_CONFIG_REL" "${PAGE_LAYOUT_SITES[@]}"; }
# Hook next: prints the step to run after the page-layout write.
candidate_page_layout_next() { textpack_next; }

# ---- candidate: footer-styles

FOOTER_STYLES_PACK="footer-styles"
FOOTER_STYLES_REL="src/styles/components/_footer.scss"
FOOTER_TOKENS_REL="src/styles/components/_footer-tokens.scss"
STYLES_MAIN_REL="src/styles/main.scss"
FOOTER_STYLES_SITES=(eidetus petlia health-protocol)

# Prints the Python program behind the gate of a styles pack. The partial and the
# tokens file come from the environment (SP_PARTIAL, SP_TOKENS). The pack's partial is
# a template: each declaration that differs between sites is written
# `property: tokens.$name;`, and one line loads the site's tokens file. A site's
# partial matches when, line by line, it equals the template without the load
# line, each token declaration being replaced by the site's declaration of the
# same property or left out (the token is then null).
# "check SITE SITE_DIR PROFILE_DIR" prints one OK line or one FAIL line and ends
# with status 0 or 1. "seed SITE_DIR PROFILE_DIR OUT" writes the profile's seed
# tokens file to OUT with the site's values and prints each one.
style_pack_gate_source() {
    cat <<'PY'
import os
import re
import sys
from pathlib import Path

PARTIAL_REL = os.environ["SP_PARTIAL"]
TOKENS_REL = os.environ["SP_TOKENS"]
NAME = os.path.basename(PARTIAL_REL)
LOAD_LINE_RE = re.compile(r"^@use '[a-z-]+' as tokens;$")
# A token line: the text before the property, the property, the token, the text
# after the semicolon (a one-line rule keeps its closing brace there).
TOKEN_LINE_RE = re.compile(r"^(.*?)([a-z-]+): tokens\.\$([a-z-]+);(.*)$")
SEED_LINE_RE = re.compile(r"^\$([a-z-]+): null;$", re.M)


def optional_regions(expected):
    """Maps the start index of each block made only of token declarations to the
    index after its closing line. Such a block, with the blank line before it,
    may be absent from a site whose tokens for it are all null: an empty block
    compiles to nothing."""
    regions = {}
    for i, line in enumerate(expected):
        if not line.endswith(" {"):
            continue
        close = " " * (len(line) - len(line.lstrip(" "))) + "}"
        k = i + 1
        while k < len(expected) and TOKEN_LINE_RE.match(expected[k]):
            k += 1
        if k > i + 1 and k < len(expected) and expected[k] == close:
            start = i - 1 if i > 0 and expected[i - 1] == "" else i
            regions[start] = k + 1
    return regions


def token_value(template_line, actual_line):
    """Returns the value the site's line gives the token of template_line, or None."""
    before, prop, _, after = TOKEN_LINE_RE.match(template_line).groups()
    found = re.fullmatch(re.escape(before + prop) + r": ([^;{}]+);" + re.escape(after), actual_line)
    return found.group(1) if found else None


def match(text, template):
    """Returns {token: value or None}, or None when text does not match."""
    expected = [line for line in template.splitlines() if not LOAD_LINE_RE.match(line)]
    regions = optional_regions(expected)
    actual = text.splitlines()
    values = {}
    j = 0
    i = 0
    while i < len(expected):
        if i in regions:
            block = expected[i:regions[i]]
            got = {}
            k = j
            for line in block:
                token = TOKEN_LINE_RE.match(line)
                if token is not None:
                    value = token_value(line, actual[k]) if k < len(actual) else None
                    if value is None:
                        got = None
                        break
                    got[token.group(3)] = value
                elif k >= len(actual) or actual[k] != line:
                    got = None
                    break
                k += 1
            if got is not None:
                values.update(got)
                j = k
            else:
                for line in block:
                    token = TOKEN_LINE_RE.match(line)
                    if token is not None:
                        values[token.group(3)] = None
            i = regions[i]
            continue
        line = expected[i]
        i += 1
        token = TOKEN_LINE_RE.match(line)
        if token is None:
            if j >= len(actual) or actual[j] != line:
                return None
            j += 1
            continue
        value = token_value(line, actual[j]) if j < len(actual) else None
        values[token.group(3)] = value
        if value is not None:
            j += 1
    return values if j == len(actual) else None


def read_values(site_dir, profile_dir):
    """Returns ({token: value or None}, seed text, None) or (None, None, problem)."""
    for rel in (PARTIAL_REL, TOKENS_REL):
        if not (profile_dir / rel).is_file():
            return None, None, f"not found: {profile_dir / rel}"
    template = (profile_dir / PARTIAL_REL).read_text(encoding="utf-8")
    seed = (profile_dir / TOKENS_REL).read_text(encoding="utf-8")
    names = sorted(m.group(3) for m in map(TOKEN_LINE_RE.match, template.splitlines()) if m)
    if not names or names != sorted(SEED_LINE_RE.findall(seed)):
        return None, None, f"the tokens of {profile_dir / PARTIAL_REL} and of {profile_dir / TOKENS_REL} differ"
    path = site_dir / PARTIAL_REL
    if not path.is_file():
        return None, None, f"not found: {path}"
    values = match(path.read_text(encoding="utf-8"), template)
    if values is None:
        return None, None, f"{path} differs from the pack's copy by more than its token declarations"
    return values, seed, None


def main():
    mode = sys.argv[1]
    if mode == "check":
        site, site_dir, profile_dir = sys.argv[2], Path(sys.argv[3]), Path(sys.argv[4])
        values, _, problem = read_values(site_dir, profile_dir)
        if problem:
            print("FAIL  " + site + ": " + problem)
            return 1
        print(f"OK    {site}: {NAME} equals the pack's copy apart from {len(values)} token declarations")
        return 0
    if mode == "seed":
        site_dir, profile_dir, out = Path(sys.argv[2]), Path(sys.argv[3]), Path(sys.argv[4])
        values, seed, problem = read_values(site_dir, profile_dir)
        if problem:
            print("FAIL  " + problem)
            return 1
        for name, value in values.items():
            print(f"${name}: {value if value is not None else 'null'};")
            if value is not None:
                seed = seed.replace(f"${name}: null;", f"${name}: {value};", 1)
        out.write_text(seed, encoding="utf-8")
        return 0
    sys.exit("unknown mode: " + mode)


sys.exit(main())
PY
}

# Runs the styles pack gate: style_pack_gate PARTIAL TOKENS MODE ARGS...
style_pack_gate() {
    local partial="$1" tokens="$2"
    shift 2
    SP_PARTIAL="$partial" SP_TOKENS="$tokens" python3 -I -c "$(style_pack_gate_source)" "$@"
}

# stylepack_check_site PACK GATE PARTIAL TOKENS SITE
# Runs the text pack gate for the site, then compiles the site's stylesheet as it
# is and with the pack's partial and the site's new tokens file, and requires
# the CSS to be byte-identical. Adds one to GATE_PASSED or GATE_FAILURES.
stylepack_check_site() {
    local pack="$1" gate="$2" partial="$3" tokens="$4" site="$5" dir bin before after rc=0 base
    dir="${PROJECTS_DIR}/${site}"
    base="$(dirname -- "$partial")"
    base="${base#src/styles/}"
    if ! textpack_gate_ok "$pack" "$gate" "$partial" "$tokens" "" "$site"; then
        GATE_FAILURES=$(( GATE_FAILURES + 1 ))
        return 0
    fi
    bin="${SASS_BIN:-${dir}/node_modules/.bin/sass}"
    if [[ ! -x "$bin" ]]; then
        echo "FAIL  ${site}: sass not executable: ${bin}"
        GATE_FAILURES=$(( GATE_FAILURES + 1 ))
        return 0
    fi
    if [[ ! -f "${dir}/${STYLES_MAIN_REL}" ]]; then
        echo "FAIL  ${site}: not found: ${dir}/${STYLES_MAIN_REL}"
        GATE_FAILURES=$(( GATE_FAILURES + 1 ))
        return 0
    fi
    before="${SCRATCH}/before/${pack}/${site}"
    after="${SCRATCH}/after/${pack}/${site}"
    mkdir -p -- "$before" "$after"
    cp -a -- "${dir}/src/styles/." "${before}/"
    cp -a -- "${dir}/src/styles/." "${after}/"
    cp -- "$(profile_dir_of "$site")/${partial}" "${after}/${base}/$(basename -- "$partial")"
    cp -- "${SCRATCH}/${pack}/${site}.config.ts" "${after}/${base}/$(basename -- "$tokens")"
    compile_css "$bin" "${dir}/node_modules" "${before}/main.scss" "${SCRATCH}/${pack}.${site}.before.css" || rc=$?
    if (( rc != 0 )); then
        echo "FAIL  ${site}: current stylesheet does not compile: ${COMPILE_ERR}"
        GATE_FAILURES=$(( GATE_FAILURES + 1 ))
        return 0
    fi
    compile_css "$bin" "${dir}/node_modules" "${after}/main.scss" "${SCRATCH}/${pack}.${site}.after.css" || rc=$?
    if (( rc != 0 )); then
        echo "FAIL  ${site}: stylesheet with the pack's partial does not compile: ${COMPILE_ERR}"
        GATE_FAILURES=$(( GATE_FAILURES + 1 ))
        return 0
    fi
    local css_before="${SCRATCH}/${pack}.${site}.before.css" css_after="${SCRATCH}/${pack}.${site}.after.css"
    local lines_before lines_after
    if cmp -s -- "$css_before" "$css_after"; then
        echo "SAME  ${site}: compiled CSS identical"
        GATE_PASSED=$(( GATE_PASSED + 1 ))
    elif diff -q <(grep -v '^[[:space:]]*$' -- "$css_before" || true) <(grep -v '^[[:space:]]*$' -- "$css_after" || true) >/dev/null; then
        # Sass leaves out the blank line after a rule that ends with an empty nested rule.
        lines_before="$(grep -c '^[[:space:]]*$' -- "$css_before" || true)"
        lines_after="$(grep -c '^[[:space:]]*$' -- "$css_after" || true)"
        echo "SAME  ${site}: compiled CSS identical apart from blank lines (before ${lines_before}, after ${lines_after})"
        GATE_PASSED=$(( GATE_PASSED + 1 ))
    else
        echo "DIFF  ${site}: compiled CSS differs"
        diff -u -- "$css_before" "$css_after" | head -n 40 || true
        GATE_FAILURES=$(( GATE_FAILURES + 1 ))
    fi
}

# Runs the shared pack gate for the footer-styles pack on the site given in $@.
footer_styles_gate() { style_pack_gate "$FOOTER_STYLES_REL" "$FOOTER_TOKENS_REL" "$@"; }

# Hook describe: prints the one-line --list entry of the footer-styles candidate.
candidate_footer_styles_describe() { echo "the footer-styles pack: shared _footer.scss, each site's values in _footer-tokens.scss"; }
# Hook sites: prints the sites in scope of the footer-styles candidate, one per line.
candidate_footer_styles_sites() { printf '%s\n' "${FOOTER_STYLES_SITES[@]}"; }
# Hook state: reports whether the footer-styles change is in place (0 when it is, 1 when none of it
# is).
candidate_footer_styles_state() { textpack_state "$FOOTER_STYLES_PACK" "$FOOTER_STYLES_REL" "$FOOTER_TOKENS_REL" "${FOOTER_STYLES_SITES[@]}"; }
# Hook build: stages the files the footer-styles candidate edits under SCRATCH.
candidate_footer_styles_build() { textpack_build "$FOOTER_STYLES_PACK" footer_styles_gate "${FOOTER_STYLES_SITES[@]}"; }
# Hook show: prints the planned footer-styles edits as diffs.
candidate_footer_styles_show() { textpack_show "$FOOTER_STYLES_PACK" "$FOOTER_STYLES_REL" "$FOOTER_TOKENS_REL" "${FOOTER_STYLES_SITES[@]}"; }
# Hook check_site: runs the footer-styles gate for the site $1.
candidate_footer_styles_check_site() { stylepack_check_site "$FOOTER_STYLES_PACK" footer_styles_gate "$FOOTER_STYLES_REL" "$FOOTER_TOKENS_REL" "$1"; }
# Hook targets: prints each existing file the footer-styles run will overwrite, one per line.
candidate_footer_styles_targets() { textpack_targets "$FOOTER_STYLES_REL" "${FOOTER_STYLES_SITES[@]}"; }
# Hook summary: prints the count lines of the footer-styles candidate.
candidate_footer_styles_summary() { listing_summary "${#FOOTER_STYLES_SITES[@]}"; }
# Hook write: copies the staged footer-styles files into place and prints one line each.
candidate_footer_styles_write() { textpack_write "$FOOTER_STYLES_PACK" "$FOOTER_STYLES_REL" "$FOOTER_TOKENS_REL" "${FOOTER_STYLES_SITES[@]}"; }
# Hook next: prints the step to run after the footer-styles write.
candidate_footer_styles_next() { textpack_next; }

# ---- candidate: buttons-styles

BUTTONS_STYLES_PACK="buttons-styles"
BUTTONS_STYLES_REL="src/styles/components/_buttons.scss"
BUTTONS_TOKENS_REL="src/styles/components/_buttons-tokens.scss"
BUTTONS_STYLES_SITES=(eidetus petlia health-protocol)

# Runs the shared pack gate for the buttons-styles pack on the site given in $@.
buttons_styles_gate() { style_pack_gate "$BUTTONS_STYLES_REL" "$BUTTONS_TOKENS_REL" "$@"; }

# Hook describe: prints the one-line --list entry of the buttons-styles candidate.
candidate_buttons_styles_describe() { echo "the buttons-styles pack: shared _buttons.scss, each site's values in _buttons-tokens.scss"; }
# Hook sites: prints the sites in scope of the buttons-styles candidate, one per line.
candidate_buttons_styles_sites() { printf '%s\n' "${BUTTONS_STYLES_SITES[@]}"; }
# Hook state: reports whether the buttons-styles change is in place (0 when it is, 1 when none of it
# is).
candidate_buttons_styles_state() { textpack_state "$BUTTONS_STYLES_PACK" "$BUTTONS_STYLES_REL" "$BUTTONS_TOKENS_REL" "${BUTTONS_STYLES_SITES[@]}"; }
# Hook build: stages the files the buttons-styles candidate edits under SCRATCH.
candidate_buttons_styles_build() { textpack_build "$BUTTONS_STYLES_PACK" buttons_styles_gate "${BUTTONS_STYLES_SITES[@]}"; }
# Hook show: prints the planned buttons-styles edits as diffs.
candidate_buttons_styles_show() { textpack_show "$BUTTONS_STYLES_PACK" "$BUTTONS_STYLES_REL" "$BUTTONS_TOKENS_REL" "${BUTTONS_STYLES_SITES[@]}"; }
# Hook check_site: runs the buttons-styles gate for the site $1.
candidate_buttons_styles_check_site() { stylepack_check_site "$BUTTONS_STYLES_PACK" buttons_styles_gate "$BUTTONS_STYLES_REL" "$BUTTONS_TOKENS_REL" "$1"; }
# Hook targets: prints each existing file the buttons-styles run will overwrite, one per line.
candidate_buttons_styles_targets() { textpack_targets "$BUTTONS_STYLES_REL" "${BUTTONS_STYLES_SITES[@]}"; }
# Hook summary: prints the count lines of the buttons-styles candidate.
candidate_buttons_styles_summary() { listing_summary "${#BUTTONS_STYLES_SITES[@]}"; }
# Hook write: copies the staged buttons-styles files into place and prints one line each.
candidate_buttons_styles_write() { textpack_write "$BUTTONS_STYLES_PACK" "$BUTTONS_STYLES_REL" "$BUTTONS_TOKENS_REL" "${BUTTONS_STYLES_SITES[@]}"; }
# Hook next: prints the step to run after the buttons-styles write.
candidate_buttons_styles_next() { textpack_next; }

# ---- candidate: header-styles

HEADER_STYLES_PACK="header-styles"
HEADER_STYLES_REL="src/styles/components/_header.scss"
HEADER_TOKENS_REL="src/styles/components/_header-tokens.scss"
HEADER_STYLES_SITES=(eidetus petlia)

# Runs the shared pack gate for the header-styles pack on the site given in $@.
header_styles_gate() { style_pack_gate "$HEADER_STYLES_REL" "$HEADER_TOKENS_REL" "$@"; }

# Hook describe: prints the one-line --list entry of the header-styles candidate.
candidate_header_styles_describe() { echo "the header-styles pack: shared _header.scss, each site's values in _header-tokens.scss"; }
# Hook sites: prints the sites in scope of the header-styles candidate, one per line.
candidate_header_styles_sites() { printf '%s\n' "${HEADER_STYLES_SITES[@]}"; }
# Hook state: reports whether the header-styles change is in place (0 when it is, 1 when none of it
# is).
candidate_header_styles_state() { textpack_state "$HEADER_STYLES_PACK" "$HEADER_STYLES_REL" "$HEADER_TOKENS_REL" "${HEADER_STYLES_SITES[@]}"; }
# Hook build: stages the files the header-styles candidate edits under SCRATCH.
candidate_header_styles_build() { textpack_build "$HEADER_STYLES_PACK" header_styles_gate "${HEADER_STYLES_SITES[@]}"; }
# Hook show: prints the planned header-styles edits as diffs.
candidate_header_styles_show() { textpack_show "$HEADER_STYLES_PACK" "$HEADER_STYLES_REL" "$HEADER_TOKENS_REL" "${HEADER_STYLES_SITES[@]}"; }
# Hook check_site: runs the header-styles gate for the site $1.
candidate_header_styles_check_site() { stylepack_check_site "$HEADER_STYLES_PACK" header_styles_gate "$HEADER_STYLES_REL" "$HEADER_TOKENS_REL" "$1"; }
# Hook targets: prints each existing file the header-styles run will overwrite, one per line.
candidate_header_styles_targets() { textpack_targets "$HEADER_STYLES_REL" "${HEADER_STYLES_SITES[@]}"; }
# Hook summary: prints the count lines of the header-styles candidate.
candidate_header_styles_summary() { listing_summary "${#HEADER_STYLES_SITES[@]}"; }
# Hook write: copies the staged header-styles files into place and prints one line each.
candidate_header_styles_write() { textpack_write "$HEADER_STYLES_PACK" "$HEADER_STYLES_REL" "$HEADER_TOKENS_REL" "${HEADER_STYLES_SITES[@]}"; }
# Hook next: prints the step to run after the header-styles write.
candidate_header_styles_next() { textpack_next; }

# ---- candidate: sections-styles

SECTIONS_STYLES_PACK="sections-styles"
SECTIONS_STYLES_REL="src/styles/components/_sections.scss"
SECTIONS_TOKENS_REL="src/styles/components/_sections-tokens.scss"
SECTIONS_STYLES_SITES=(eidetus petlia)

# Runs the shared pack gate for the sections-styles pack on the site given in $@.
sections_styles_gate() { style_pack_gate "$SECTIONS_STYLES_REL" "$SECTIONS_TOKENS_REL" "$@"; }

# Hook describe: prints the one-line --list entry of the sections-styles candidate.
candidate_sections_styles_describe() { echo "the sections-styles pack: shared _sections.scss, each site's values in _sections-tokens.scss"; }
# Hook sites: prints the sites in scope of the sections-styles candidate, one per line.
candidate_sections_styles_sites() { printf '%s\n' "${SECTIONS_STYLES_SITES[@]}"; }
# Hook state: reports whether the sections-styles change is in place (0 when it is, 1 when none of
# it is).
candidate_sections_styles_state() { textpack_state "$SECTIONS_STYLES_PACK" "$SECTIONS_STYLES_REL" "$SECTIONS_TOKENS_REL" "${SECTIONS_STYLES_SITES[@]}"; }
# Hook build: stages the files the sections-styles candidate edits under SCRATCH.
candidate_sections_styles_build() { textpack_build "$SECTIONS_STYLES_PACK" sections_styles_gate "${SECTIONS_STYLES_SITES[@]}"; }
# Hook show: prints the planned sections-styles edits as diffs.
candidate_sections_styles_show() { textpack_show "$SECTIONS_STYLES_PACK" "$SECTIONS_STYLES_REL" "$SECTIONS_TOKENS_REL" "${SECTIONS_STYLES_SITES[@]}"; }
# Hook check_site: runs the sections-styles gate for the site $1.
candidate_sections_styles_check_site() { stylepack_check_site "$SECTIONS_STYLES_PACK" sections_styles_gate "$SECTIONS_STYLES_REL" "$SECTIONS_TOKENS_REL" "$1"; }
# Hook targets: prints each existing file the sections-styles run will overwrite, one per line.
candidate_sections_styles_targets() { textpack_targets "$SECTIONS_STYLES_REL" "${SECTIONS_STYLES_SITES[@]}"; }
# Hook summary: prints the count lines of the sections-styles candidate.
candidate_sections_styles_summary() { listing_summary "${#SECTIONS_STYLES_SITES[@]}"; }
# Hook write: copies the staged sections-styles files into place and prints one line each.
candidate_sections_styles_write() { textpack_write "$SECTIONS_STYLES_PACK" "$SECTIONS_STYLES_REL" "$SECTIONS_TOKENS_REL" "${SECTIONS_STYLES_SITES[@]}"; }
# Hook next: prints the step to run after the sections-styles write.
candidate_sections_styles_next() { textpack_next; }

# ---- candidate: scroll-shared

SCROLL_PACK="scroll"
SCROLL_UTIL_OLD="src/utils/scroll.ts"
SCROLL_UTIL_NEW="src/utils/scrollToTop.ts"
SCROLL_HEADER_REL="src/components/Header.tsx"
SCROLL_SITES=(eidetus petlia health-protocol)

# Prints the Python program behind the scroll-shared gate and edit.
# "check SITE SITE_DIR PROFILE_DIR REL..." prints one OK line or one FAIL line
# per problem and ends with status 0 or 1; each REL is a file of the pack.
# "header SITE_DIR OUT" writes Header.tsx with the util import moved to
# utils/scrollToTop and prints FAIL and ends with status 1 when it cannot.
scroll_gate_source() {
    cat <<'PY'
import re
import sys
from pathlib import Path

UTIL_OLD = "src/utils/scroll.ts"
UTIL_NEW = "src/utils/scrollToTop.ts"
HEADER = "src/components/Header.tsx"
OLD_IMPORT = "'../utils/scroll'"
NEW_IMPORT = "'../utils/scrollToTop'"
HEADER_IMPORT_RE = re.compile(r"^import \{ scrollToTop \} from '\.\./utils/scroll';$", re.M)
ANY_IMPORT_RE = re.compile(r"""['"][^'"\n]*utils/scroll['"]""")
SOURCE_SUFFIXES = {".ts", ".tsx", ".js", ".jsx", ".mjs", ".cjs"}


def read(path):
    return path.read_text(encoding="utf-8")


def check(site, site_dir, profile_dir, rels):
    problems = []
    for rel in rels:
        if not (profile_dir / rel).is_file():
            print(f"FAIL  {site}: not found in the profile: {profile_dir / rel}")
            return 1
    others = [r for r in rels if r != UTIL_NEW]
    if UTIL_NEW not in rels:
        problems.append(f"the scroll pack does not list {UTIL_NEW}")
    for rel in others:
        path = site_dir / rel
        if not path.is_file():
            problems.append(f"{rel} is missing")
        elif read(path).replace(OLD_IMPORT, NEW_IMPORT) != read(profile_dir / rel):
            problems.append(f"{rel} differs from the pack's copy by more than the util import")
    old = site_dir / UTIL_OLD
    if not old.is_file():
        problems.append(f"{UTIL_OLD} is missing")
    elif read(old) != read(profile_dir / UTIL_NEW):
        problems.append(f"{UTIL_OLD} differs from the pack's {UTIL_NEW}")
    if (site_dir / UTIL_NEW).exists():
        problems.append(f"{UTIL_NEW} exists already")
    header = site_dir / HEADER
    if not header.is_file():
        problems.append(f"{HEADER} is missing")
    elif len(HEADER_IMPORT_RE.findall(read(header))) != 1:
        problems.append(f"{HEADER} does not hold exactly one line: import {{ scrollToTop }} from '../utils/scroll';")
    allowed = set(others) | {HEADER}
    src = site_dir / "src"
    for path in sorted(src.rglob("*")) if src.is_dir() else []:
        rel = path.relative_to(site_dir).as_posix()
        if path.is_file() and path.suffix in SOURCE_SUFFIXES and rel not in allowed and ANY_IMPORT_RE.search(read(path)):
            problems.append(f"{rel} imports utils/scroll; the run does not change it")
    if problems:
        for problem in problems:
            print(f"FAIL  {site}: {problem}")
        return 1
    print(f"OK    {site}: scroll files equal the pack's copy apart from the util path; only Header.tsx and the pack files import utils/scroll")
    return 0


def main():
    mode = sys.argv[1]
    if mode == "check":
        return check(sys.argv[2], Path(sys.argv[3]), Path(sys.argv[4]), sys.argv[5:])
    if mode == "header":
        text = read(Path(sys.argv[2]) / HEADER)
        if len(HEADER_IMPORT_RE.findall(text)) != 1:
            print(f"FAIL  {HEADER} does not hold exactly one line: import {{ scrollToTop }} from '../utils/scroll';")
            return 1
        Path(sys.argv[3]).write_text(HEADER_IMPORT_RE.sub("import { scrollToTop } from '../utils/scrollToTop';", text), encoding="utf-8")
        return 0
    sys.exit("unknown mode: " + mode)


sys.exit(main())
PY
}

# Hook describe: prints the one-line --list entry of the scroll-shared candidate.
candidate_scroll_shared_describe() {
    echo "the scroll pack: utils/scroll.ts becomes utils/scrollToTop.ts, ScrollToTop.tsx and useScrolledPast.ts from the pack"
}

# Hook sites: prints the sites in scope of the scroll-shared candidate, one per line.
candidate_scroll_shared_sites() {
    printf '%s\n' "${SCROLL_SITES[@]}"
}

# Returns 0 when the change is in place, 1 when none of it is, and exits the run
# with an error when only part of it is. Per site the parts are: the site lists
# the pack, utils/scroll.ts is gone, utils/scrollToTop.ts equals the pack's, and
# Header.tsx imports it. The other pack files are not counted: one with no util
# import equals the pack's copy before the change.
candidate_scroll_shared_state() {
    local site present=0 total=0 profile_dir
    for site in "${SCROLL_SITES[@]}"; do
        require_pack_site "$site" "$SCROLL_PACK"
        profile_dir="$(profile_dir_of "$site")"
        total=$(( total + 4 ))
        pack_listed "$site" "$SCROLL_PACK" && present=$(( present + 1 ))
        [[ ! -e "${PROJECTS_DIR}/${site}/${SCROLL_UTIL_OLD}" ]] && present=$(( present + 1 ))
        cmp -s -- "${profile_dir}/${SCROLL_UTIL_NEW}" "${PROJECTS_DIR}/${site}/${SCROLL_UTIL_NEW}" && present=$(( present + 1 ))
        grep -qF "import { scrollToTop } from '../utils/scrollToTop';" "${PROJECTS_DIR}/${site}/${SCROLL_HEADER_REL}" 2>/dev/null && present=$(( present + 1 ))
    done
    if (( present == total )); then
        return 0
    elif (( present == 0 )); then
        return 1
    fi
    die "the change is partly in place (${present} of ${total} parts); finish or undo it with git before running this"
}

# Stages each site's edited Header.tsx under SCRATCH and the config.sh that
# lists the sites.
candidate_scroll_shared_build() {
    local site line
    mkdir -p -- "${SCRATCH}/scroll"
    for site in "${SCROLL_SITES[@]}"; do
        if ! line="$(python3 -I -c "$(scroll_gate_source)" header "${PROJECTS_DIR}/${site}" "${SCRATCH}/scroll/${site}.Header.tsx")"; then
            echo "FAIL  ${site}: ${line#FAIL  }"
            EDIT_FAILURES=$(( EDIT_FAILURES + 1 ))
        fi
    done
    stage_pack_config "$SCROLL_PACK" "${SCROLL_SITES[@]}"
}

# Prints each site's planned Header.tsx change, the files to be written or
# deleted, and the config.sh change.
candidate_scroll_shared_show() {
    local site rel
    for site in "${SCROLL_SITES[@]}"; do
        [[ -f "${SCRATCH}/scroll/${site}.Header.tsx" ]] || continue
        diff -u --label "${site}/${SCROLL_HEADER_REL}" --label "${site}/${SCROLL_HEADER_REL} (planned)" -- \
            "${PROJECTS_DIR}/${site}/${SCROLL_HEADER_REL}" "${SCRATCH}/scroll/${site}.Header.tsx" || true
        while IFS= read -r rel; do
            if [[ "$rel" == "$SCROLL_UTIL_NEW" ]]; then
                echo "rename ${site}/${SCROLL_UTIL_OLD} -> ${site}/${SCROLL_UTIL_NEW}"
            else
                diff -u --label "${site}/${rel}" --label "${site}/${rel} (planned)" -- \
                    "${PROJECTS_DIR}/${site}/${rel}" "$(profile_dir_of "$site")/${rel}" || true
            fi
        done < <(pack_files_of "$(profile_dir_of "$site")" "$SCROLL_PACK")
        echo
    done
    show_pack_config
}

# Runs the gate for site $1 and adds one to GATE_PASSED or GATE_FAILURES.
candidate_scroll_shared_check_site() {
    local site="$1" ok=1 out rels=()
    mapfile -t rels < <(pack_files_of "$(profile_dir_of "$site")" "$SCROLL_PACK")
    if ! out="$(python3 -I -c "$(scroll_gate_source)" check "$site" "${PROJECTS_DIR}/${site}" "$(profile_dir_of "$site")" "${rels[@]}")"; then
        ok=0
    fi
    echo "$out"
    if (( ok )); then
        GATE_PASSED=$(( GATE_PASSED + 1 ))
    else
        GATE_FAILURES=$(( GATE_FAILURES + 1 ))
    fi
}

# Hook targets: prints each existing file the scroll-shared run will overwrite, one per line.
candidate_scroll_shared_targets() {
    local site rel
    for site in "${SCROLL_SITES[@]}"; do
        echo "${PROJECTS_DIR}/${site}/${SCROLL_HEADER_REL}"
        echo "${PROJECTS_DIR}/${site}/${SCROLL_UTIL_OLD}"
        while IFS= read -r rel; do
            [[ "$rel" == "$SCROLL_UTIL_NEW" ]] && continue
            echo "${PROJECTS_DIR}/${site}/${rel}"
        done < <(pack_files_of "$(profile_dir_of "$site")" "$SCROLL_PACK")
    done
    echo "${SCRIPT_DIR}/config.sh"
}

# Hook summary: prints the count lines of the scroll-shared candidate.
candidate_scroll_shared_summary() {
    listing_summary "${#SCROLL_SITES[@]}"
}

# Moves utils/scroll.ts to utils/scrollToTop.ts with the pack's text, writes the
# edited Header.tsx and the pack's other files, then config.sh. A site's
# previous files stay in git.
candidate_scroll_shared_write() {
    local site rel dir
    for site in "${SCROLL_SITES[@]}"; do
        dir="${PROJECTS_DIR}/${site}"
        [[ ! -e "${dir}/${SCROLL_UTIL_NEW}" ]] || die "appeared while running: ${dir}/${SCROLL_UTIL_NEW}"
        cp -- "$(profile_dir_of "$site")/${SCROLL_UTIL_NEW}" "${dir}/${SCROLL_UTIL_NEW}"
        echo "wrote ${dir}/${SCROLL_UTIL_NEW}"
        rm -- "${dir:?}/${SCROLL_UTIL_OLD:?}"
        echo "removed ${dir}/${SCROLL_UTIL_OLD}"
        cp -- "${SCRATCH}/scroll/${site}.Header.tsx" "${dir}/${SCROLL_HEADER_REL}"
        echo "wrote ${dir}/${SCROLL_HEADER_REL}"
        while IFS= read -r rel; do
            [[ "$rel" == "$SCROLL_UTIL_NEW" ]] && continue
            cp -- "$(profile_dir_of "$site")/${rel}" "${dir}/${rel}"
            echo "wrote ${dir}/${rel}"
        done < <(pack_files_of "$(profile_dir_of "$site")" "$SCROLL_PACK")
    done
    cp -- "${SCRATCH}/config.sh" "${SCRIPT_DIR}/config.sh"
    echo "wrote ${SCRIPT_DIR}/config.sh"
}

# Hook next: prints the step to run after the scroll-shared write.
candidate_scroll_shared_next() {
    echo "next: bash ${SCRIPT_DIR}/site.sh drift, then bash ${SCRIPT_DIR}/site.sh verify, then commit in each site named above and config.sh in the toolkit"
}

# ---- registry

CANDIDATES=(grid-wide-screen theme section layout footer scroll-shared header footer-styles buttons-styles header-styles sections-styles page-layout)
# registry end

# Runs hook $1 of the selected candidate with the remaining arguments.
candidate_call() {
    local hook="$1"
    shift
    "candidate_${CAND_ID}_${hook}" "$@"
}

# Ends the run with an error unless candidate $1 is registered and defines
# every hook; sets CAND_ID.
select_candidate() {
    local name="$1" known hook
    for known in "${CANDIDATES[@]}"; do
        [[ "$known" == "$name" ]] && CAND_ID="${name//-/_}"
    done
    [[ -n "$CAND_ID" ]] || die "unknown candidate: ${name} (known: ${CANDIDATES[*]})"
    for hook in "${HOOKS[@]}"; do
        declare -F "candidate_${CAND_ID}_${hook}" >/dev/null \
            || die "candidate ${name} defines no hook ${hook}"
    done
}

# Prints each candidate with its description.
list_candidates() {
    local name id
    for name in "${CANDIDATES[@]}"; do
        id="${name//-/_}"
        printf '%-20s %s\n' "$name" "$("candidate_${id}_describe")"
    done
}

# Runs the selected candidate: state check, build, diff, gate per site, target
# check, and the write.
run() {
    local site target
    echo "== $(date '+%Y-%m-%d %H:%M:%S') shared_apply.sh ${CANDIDATE} ($( (( DRY_RUN )) && echo dry run || echo apply ))"
    if candidate_call state; then
        echo "already in place: nothing to do"
        return 0
    fi
    candidate_call build
    if (( EDIT_FAILURES > 0 )); then
        echo "refusing: ${EDIT_FAILURES} edit anchor(s) missing"
        return 1
    fi
    candidate_call show
    while IFS= read -r site; do
        candidate_call check_site "$site"
    done < <(candidate_call sites)
    while IFS= read -r target; do
        check_target_committed "$target"
    done < <(candidate_call targets)
    echo
    echo "--- summary"
    candidate_call summary
    echo "uncommitted target files:    ${UNCOMMITTED_TARGETS}"
    if (( GATE_FAILURES + UNCOMMITTED_TARGETS > 0 )); then
        echo "refusing: resolve the lines above first"
        return 1
    fi
    if (( GATE_PASSED == 0 )); then
        echo "refusing: no site was compared"
        return 1
    fi
    if (( DRY_RUN )); then
        echo "[DRY RUN] would write the files named above; re-run with --apply"
        return 0
    fi
    candidate_call write
    candidate_call next
}

while (( $# > 0 )); do
    case "$1" in
        -a|--apply) DRY_RUN=0; shift ;;
        -l|--list) LIST_ONLY=1; shift ;;
        -s|--sass)
            (( $# >= 2 )) || die "--sass needs a path"
            SASS_BIN="$2"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        -*) usage >&2; die "unknown argument: $1" ;;
        *)
            [[ -z "$CANDIDATE" ]] || die "one candidate per run, got ${CANDIDATE} and $1"
            CANDIDATE="$1"; shift ;;
    esac
done

if (( LIST_ONLY )); then
    list_candidates
    exit 0
fi
if [[ -z "$CANDIDATE" ]]; then
    usage >&2
    die "name a candidate (see --list)"
fi
select_candidate "$CANDIDATE"

mkdir -p -- "$LOG_DIR"
LOCK_HASH="$(printf '%s' "$(cd "$TOOLKIT_ROOT" && pwd -P)" | sha256sum | cut -d' ' -f1)"
exec 9>"${LOG_DIR}/apply.${LOCK_HASH}.lock"
flock -n 9 || die "another shared_apply.sh run is active against ${TOOLKIT_ROOT}"
SCRATCH="$(mktemp -d)"
trap 'rm -rf -- "$SCRATCH"' EXIT

{ run; } 2>&1 | tee -a "$LOG_FILE"
