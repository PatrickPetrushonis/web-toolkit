#!/usr/bin/env bash
# Gathers WCAG 2.2 Level A and AA evidence for the web sites under ~/Documents/Scripts: each
# site's declared accessibility rules and exceptions (its style profile), the style checker's
# result, a static scan of the source (a11y_static.py) and, with -r, a rendered audit of the built
# site (a11y_axe.py). Reads the sites and writes only the log.
#
#   a11y_gather.sh [-s SITE] [-r] [-i] [-h]
#
#   -s SITE   audit one site by directory name (default: all nine)
#   -r        add the rendered audit; each site needs a dist/ from `npm run build`
#   -i        download axe-core into the cache, then exit
#   -h        show this help
#
# The log is written to web-toolkit/logs/a11y_gather_<UTC timestamp>.txt and the terminal gets
# its path and line count. The rendered audit runs under LAYOUT_PY (default
# ~/.venvs/layout_audit/bin/python, the environment layout_audit.py uses) and reads axe.min.js
# from A11Y_AXE_DIR (default ~/.cache/web-toolkit/axe-core). A11Y_BROWSER names a Chromium or
# Chrome binary to use in place of the one Playwright installed.
# No -e: runs every check and reports each; see summary.
set -uo pipefail

# Version/dependency guards BEFORE anything else runs
if (( BASH_VERSINFO[0] < 4 )); then
    echo "ERROR: bash 4.0+ required (current: $BASH_VERSION)" >&2
    exit 1
fi

require() { command -v "$1" &>/dev/null || { echo "ERROR: '$1' not found on PATH" >&2; exit 1; }; }
require python3
require git
require grep
require awk
require timeout

# The log is a file a normal user needs to own afterward.
if [[ $EUID -eq 0 ]]; then
    echo "ERROR: do not run this with sudo, it creates files a normal user needs to own." >&2
    exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOOLKIT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
SITES_ROOT="$(cd "$TOOLKIT_DIR/.." && pwd)"
LOG_DIR="$TOOLKIT_DIR/logs"
AXE_DIR="${A11Y_AXE_DIR:-$HOME/.cache/web-toolkit/axe-core}"
AXE_JS="$AXE_DIR/axe.min.js"
LAYOUT_PY="${LAYOUT_PY:-$HOME/.venvs/layout_audit/bin/python}"
SITES=(alumni eidetus play-eidetus petlia nine-lives-ikigai pat.wil.pet expletive-studios
       health-protocol patrick-petrushonis)
ONLY_SITE=""
RENDERED=0
INSTALL=0
SUMMARY_ROWS=()
# Packages and scripts in package.json that bear on accessibility checking.
PACKAGE_RE='"(axe-core|@axe-core/[^"]+|eslint-plugin-jsx-a11y|oxlint|eslint|pa11y|lighthouse'
PACKAGE_RE+='|@lhci/cli|jest-axe|vitest-axe|@astrojs/check|@playwright/test)"'
SCRIPT_RE='^\s*"(lint|check|type-check|test|a11y)[^"]*"\s*:'
PROFILE_PATH=""
CHECKER_ERRORS="n/a"

# Prints the usage text, which is this file's header comment.
usage() {
    sed -n '2,/^# No -e/p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//' | sed '$d'
}

# Downloads the axe-core package with npm, copies its axe.min.js to $AXE_JS and records the version
# in $AXE_DIR/version.txt. Returns 1 when any step fails.
install_axe() {
    local tmp tarball version
    require npm
    require tar
    mkdir -p -- "$AXE_DIR" || return 1
    tmp="$(mktemp -d)" || return 1
    # $tmp is local and gone when EXIT fires, so it is expanded now, not then.
    # shellcheck disable=SC2064
    trap "rm -rf -- '$tmp'" EXIT
    tarball="$(cd "$tmp" && npm pack axe-core --silent | tail -n 1)" ||
        { echo "ERROR: npm pack axe-core failed" >&2; return 1; }
    if [[ -z "$tarball" || ! -f "$tmp/$tarball" ]]; then
        echo "ERROR: npm pack produced no tarball" >&2
        return 1
    fi
    tar -xzf "$tmp/$tarball" -C "$tmp" || return 1
    if [[ ! -f "$tmp/package/axe.min.js" ]]; then
        echo "ERROR: the package holds no axe.min.js" >&2
        return 1
    fi
    mv -f -- "$tmp/package/axe.min.js" "$AXE_JS" || return 1
    version="$(grep -m1 '"version"' "$tmp/package/package.json" | grep -oE '[0-9][0-9.]*' || true)"
    printf '%s\n' "$version" > "$AXE_DIR/version.txt"
    echo "installed: $AXE_JS (axe-core $version)"
}

# Prints the lines of every section of a Markdown file whose `## ` heading matches the awk regex,
# from the heading to the next `## ` heading. Prints nothing when no heading matches.
print_sections() {
    local file="$1" pattern="$2"
    awk -v pat="$pattern" '/^## /{ p = ($0 ~ pat) } p' "$file"
}

# Prints the branch, commit and uncommitted-file count of a site repository.
site_git() {
    local dir="$1" branch commit dirty
    branch="$(git -C "$dir" rev-parse --abbrev-ref HEAD 2>/dev/null)" || branch="unknown"
    commit="$(git -C "$dir" rev-parse --short HEAD 2>/dev/null)" || commit="unknown"
    dirty="$(git -C "$dir" status --short 2>/dev/null | wc -l)"
    echo "git: $branch $commit, $dirty uncommitted file(s)"
}

# Prints the accessibility tooling a site declares: package.json entries, lint scripts and the
# lint configuration files that mention jsx-a11y.
site_tooling() {
    local dir="$1" found config
    echo "--- tooling"
    if [[ -f "$dir/package.json" ]]; then
        found="$(grep -nE "$PACKAGE_RE" "$dir/package.json")" || true
        echo "${found:-(no accessibility or lint packages in package.json)}"
        found="$(grep -nE "$SCRIPT_RE" "$dir/package.json")" || true
        echo "${found:-(no lint, check or test scripts)}"
    else
        echo "(no package.json)"
    fi
    found=""
    for config in "$dir"/.oxlintrc.json "$dir"/oxlint.config.* "$dir"/eslint.config.* \
                  "$dir"/.eslintrc*; do
        [[ -f "$config" ]] || continue
        found+="$(basename "$config"): $(grep -c 'jsx-a11y' "$config") jsx-a11y line(s)"$'\n'
    done
    echo "${found:-(no oxlint or eslint configuration file)}"
}

# Prints the profile sections that declare accessibility rules and exceptions (contrast, the
# checker settings, control sizes, status text, expanding regions and tabs) and sets PROFILE_PATH
# to the profile when the site has exactly one, else to the empty string.
site_profile() {
    local dir="$1" profiles
    PROFILE_PATH=""
    echo "--- profile"
    shopt -s nullglob
    profiles=("$dir"/docs/style_profile_*.md)
    shopt -u nullglob
    if (( ${#profiles[@]} != 1 )); then
        echo "NOTE: ${#profiles[@]} style profiles in docs/; expected 1"
        return
    fi
    PROFILE_PATH="${profiles[0]}"
    echo "profile: ${PROFILE_PATH#"$dir"/}"
    print_sections "$PROFILE_PATH" '^## (3[.]5|11[.]|15[.]9)'
    echo "--- profile: mentions of unmet or exempt items"
    grep -nE 'Not met|exempt|Unknown' "$PROFILE_PATH" || echo "(none)"
}

# Runs the site's style checker and prints its errors, warnings and the count of its rules that
# cover images, motion and accessibility (8.3.1, 10.x, 11.x). Sets CHECKER_ERRORS.
site_checker() {
    local dir="$1" out errors covered
    CHECKER_ERRORS="n/a"
    echo "--- style checker"
    if [[ ! -f "$dir/scripts/check_styles.py" || -z "$PROFILE_PATH" ]]; then
        echo "NOTE: no scripts/check_styles.py or no single profile; skipped"
        return
    fi
    out="$(cd "$dir" && python3 scripts/check_styles.py --profile "$PROFILE_PATH" 2>&1)" || true
    grep -E '^(ERROR|WARN)|error\(s\)' <<< "$out" || true
    errors="$(grep -c '^ERROR' <<< "$out" || true)"
    covered="$(grep -cE '^\s+\[(8\.3\.1|10\.[0-9.]+|11\.[0-9.]+)\]' <<< "$out" || true)"
    CHECKER_ERRORS="$errors"
    echo "checker rules that cover 8.3.1, 10.x or 11.x: $covered"
}

# Runs the static scan and prints it; returns the FINDING count through STATIC_COUNT.
site_static() {
    local dir="$1" out
    echo "--- static scan"
    out="$(python3 -I "$SCRIPT_DIR/a11y_static.py" "$dir" 2>&1)" || true
    printf '%s\n' "$out"
    STATIC_COUNT="$(grep -c '^FINDING' <<< "$out" || true)"
}

# Runs the rendered audit and prints it; sets AXE_COUNT to the number of AXE lines, or to n/a
# when the audit cannot run.
site_rendered() {
    local dir="$1" out browser=()
    AXE_COUNT="n/a"
    echo "--- rendered audit"
    if [[ ! -f "$dir/dist/index.html" ]]; then
        echo "NOTE: no dist/index.html; run npm run build in $(basename "$dir") and run again"
        return
    fi
    if ! command -v "$LAYOUT_PY" &>/dev/null; then
        echo "NOTE: $LAYOUT_PY is not executable; set LAYOUT_PY to a Python with Playwright"
        return
    fi
    if [[ ! -f "$AXE_JS" ]]; then
        echo "NOTE: $AXE_JS is missing; run a11y_gather.sh -i"
        return
    fi
    [[ -n "${A11Y_BROWSER:-}" ]] && browser=(-e "$A11Y_BROWSER")
    local profile_args=()
    [[ -n "$PROFILE_PATH" ]] && profile_args=(-p "$PROFILE_PATH")
    out="$(timeout 600 "$LAYOUT_PY" -I "$SCRIPT_DIR/a11y_axe.py" -d "$dir/dist" -a "$AXE_JS" \
        ${profile_args[@]+"${profile_args[@]}"} ${browser[@]+"${browser[@]}"} 2>&1)"
    (( $? == 124 )) && echo "NOTE: the rendered audit timed out after 600 s"
    printf '%s\n' "$out"
    AXE_COUNT="$(grep -c '^AXE'$'\t' <<< "$out" || true)"
}

# Reports one site: git state, tooling, profile, checker, static scan and, with -r, the rendered
# audit; appends the site's counts to SUMMARY_ROWS.
site_report() {
    local name="$1" dir="$SITES_ROOT/$1"
    STATIC_COUNT="n/a"
    AXE_COUNT="n/a"
    CHECKER_ERRORS="n/a"
    echo
    echo "################ $name"
    if [[ ! -d "$dir/src" ]]; then
        echo "MISSING: $dir/src"
        SUMMARY_ROWS+=("$name|missing|missing|missing")
        return
    fi
    site_git "$dir"
    site_tooling "$dir"
    site_profile "$dir"
    site_checker "$dir"
    site_static "$dir"
    if (( RENDERED )); then
        site_rendered "$dir"
    fi
    SUMMARY_ROWS+=("$name|$CHECKER_ERRORS|$STATIC_COUNT|$AXE_COUNT")
}

# Prints the one-line-per-site table of counts.
print_summary() {
    local row name errors static axe
    echo
    echo "################ summary"
    printf '%-22s %-16s %-16s %s\n' site "checker errors" "static findings" "axe violations"
    for row in "${SUMMARY_ROWS[@]}"; do
        IFS='|' read -r name errors static axe <<< "$row"
        printf '%-22s %-16s %-16s %s\n' "$name" "$errors" "$static" "$axe"
    done
}

while getopts ':s:rih' opt; do
    case "$opt" in
        s) ONLY_SITE="$OPTARG" ;;
        r) RENDERED=1 ;;
        i) INSTALL=1 ;;
        h) usage; exit 0 ;;
        :) echo "ERROR: -$OPTARG needs an argument" >&2; exit 2 ;;
        *) echo "ERROR: unknown option -$OPTARG" >&2; usage >&2; exit 2 ;;
    esac
done

if (( INSTALL )); then
    install_axe
    exit $?
fi

targets=("${SITES[@]}")
if [[ -n "$ONLY_SITE" ]]; then
    match=0
    for name in "${SITES[@]}"; do
        [[ "$name" == "$ONLY_SITE" ]] && match=1
    done
    (( match )) || { echo "ERROR: -s takes one of: ${SITES[*]}" >&2; exit 2; }
    targets=("$ONLY_SITE")
fi

mkdir -p -- "$LOG_DIR" || exit 1
OUT="$LOG_DIR/a11y_gather_$(date -u +%Y%m%dT%H%M%SZ).txt"
{
    echo "a11y_gather: $(date -u +%Y-%m-%dT%H:%M:%SZ), standard WCAG 2.2 Level A and AA"
    echo "python3: $(python3 --version 2>&1); rendered audit: $RENDERED"
    echo "axe-core: $(cat "$AXE_DIR/version.txt" 2>/dev/null || echo 'not installed')"
    for name in "${targets[@]}"; do
        site_report "$name"
    done
    print_summary
} > "$OUT" 2>&1
printf '%s (%s lines)\n' "$OUT" "$(wc -l < "$OUT")"
