# shellcheck shell=bash
# shellcheck disable=SC2034  # every value is read by the script that sources this
# Sourced by site.sh; not executable.
# Expects SCRIPTS_DIR (the scripts/ directory) to be set by the caller.

TOOLKIT_ROOT="$(cd "${SCRIPTS_DIR}/.." && pwd)"
# The master config holds the profiles; WEB_MASTER_CONFIG points a run at a
# scratch copy instead.
MASTER_CONFIG="${WEB_MASTER_CONFIG:-${TOOLKIT_ROOT}/configs/base}"
# The directory that holds the projects: the one beside the toolkit.
PROJECTS_DIR="${WEB_PROJECTS_DIR:-$(cd "${TOOLKIT_ROOT}/.." && pwd)}"
# Full output of every per-project run, one file per project and command.
OUT_DIR="${WEB_OUT_DIR:-${TOOLKIT_ROOT}/logs/site}"
# How many refused differences css_guard.sh prints per project; 0 prints every one. WEB_CSS_GUARD_MAX_SHOWN
# overrides it for one run, and css_guard.sh --max-shown overrides both.
CSS_GUARD_MAX_SHOWN="${WEB_CSS_GUARD_MAX_SHOWN:-40}"

INIT_SH="${SCRIPTS_DIR}/site_init.sh"
UPDATE_SH="${SCRIPTS_DIR}/site_update.sh"
PREFLIGHT_SH="${SCRIPTS_DIR}/site_preflight.sh"
VERIFY_SH="${SCRIPTS_DIR}/site_verify.sh"
SERVE_SH="${SCRIPTS_DIR}/site_serve.sh"
PACK_CHECK_PY="${SCRIPTS_DIR}/pack_check.py"
INSPECT_SH="${SCRIPTS_DIR}/site_inspect.sh"
CSS_CHECK_SH="${SCRIPTS_DIR}/site_css_check.sh"
IMAGES_PY="${SCRIPTS_DIR}/site_images.py"

# The projects the commands visit, in this order, and the one profile each
# is managed under. A project belongs to exactly one profile.
PROJECTS=(
    alumni
    eidetus
    play-eidetus
    petlia
    nine-lives-ikigai
    pat.wil.pet
    expletive-studios
    patrick-petrushonis
    health-protocol
)
declare -A PROJECT_PROFILE=(
    [alumni]=vite-react-themed
    [eidetus]=vite-react-themed
    [play-eidetus]=vite-react-themed
    [petlia]=vite-react-themed
    [nine-lives-ikigai]=vite-react-themed
    [pat.wil.pet]=vite-react-themed
    [expletive-studios]=vite-react-themed
    [patrick-petrushonis]=astro-static
    [health-protocol]=vite-react-cloudflare
)

# The packs each project takes from its profile (the "packs" field of the
# profile's manifest.json): one space-separated string of pack names per
# project. A project that is absent here takes no pack.
declare -A PROJECT_PACKS=(
    [alumni]="theme scroll buttons-styles"
    [eidetus]="theme section layout footer scroll header footer-styles buttons-styles header-styles nav-styles sections-styles page-layout theme-toggle-styles"
    [petlia]="theme section layout footer scroll header footer-styles buttons-styles header-styles nav-styles sections-styles page-layout theme-toggle-styles"
    [play-eidetus]="theme layout footer scroll header footer-styles buttons-styles header-styles nav-styles page-layout theme-toggle-styles"
    [expletive-studios]="theme layout footer scroll header footer-styles buttons-styles header-styles nav-styles page-layout theme-toggle-styles"
    [nine-lives-ikigai]="theme layout footer scroll header footer-styles header-styles nav-styles page-layout theme-toggle-styles"
    [pat.wil.pet]="theme section layout footer scroll header footer-styles buttons-styles header-styles nav-styles sections-styles page-layout theme-toggle-styles"
    [health-protocol]="theme section layout footer scroll footer-styles buttons-styles sections-styles header-bar-styles theme-toggle-styles"
    [patrick-petrushonis]="header-bar-styles theme-toggle-styles footer footer-styles buttons-styles"
)

# Sets PACK_ARGS to "--pack NAME" for each pack of project $1.
project_pack_args() {
    local name="$1" pack
    PACK_ARGS=()
    # shellcheck disable=SC2086  # the value is a list of names, split on purpose
    for pack in ${PROJECT_PACKS[$name]:-}; do
        PACK_ARGS+=(--pack "$pack")
    done
}
