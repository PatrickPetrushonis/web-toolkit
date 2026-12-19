#!/usr/bin/env bash
# lint.sh: Runs shellcheck against every .sh file under this directory and a syntax check against
# every .py file, installing shellcheck via apt first if it is not present.
#
# Usage:  ./scripts/lint.sh
#
# Exits non-zero when a file has a finding. Shellcheck reports warnings and errors only (-S warning):
# its style and info notes flag every dynamic `source` path and every function reached through a
# dispatcher, which this toolkit uses on purpose.

set -euo pipefail

if (( BASH_VERSINFO[0] < 4 )); then
    echo "ERROR: bash 4.0+ required (current: $BASH_VERSION)" >&2
    exit 1
fi

if ! command -v python3 &>/dev/null; then
    echo "ERROR: 'python3' not found on PATH" >&2
    exit 1
fi

if ! command -v shellcheck &>/dev/null; then
    echo "shellcheck not found, installing via apt..."
    sudo apt-get update -qq
    sudo apt-get install -y shellcheck
fi

echo "shellcheck $(shellcheck --version | grep version:)"
echo ""

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Virtual environments hold third-party scripts, not this repo's code; __pycache__ holds no sources.
mapfile -t SHELL_FILES < <(find "$SCRIPT_DIR" \( -name venv -o -name .venv -o -name env -o -name __pycache__ \) -prune -o -name '*.sh' -print | sort)
mapfile -t PYTHON_FILES < <(find "$SCRIPT_DIR" \( -name venv -o -name .venv -o -name env -o -name __pycache__ \) -prune -o -name '*.py' -print | sort)

echo "Checking ${#SHELL_FILES[@]} shell script(s) and ${#PYTHON_FILES[@]} Python script(s):"
printf '  %s\n' "${SHELL_FILES[@]}" "${PYTHON_FILES[@]}"
echo ""

FAILED=0
for f in "${SHELL_FILES[@]}"; do
    echo "=== $f ==="
    file_dir="$(dirname "$f")"
    file_base="$(basename "$f")"
    if ( cd "$file_dir" && shellcheck -x -S warning "$file_base" ); then
        echo "  clean"
    else
        FAILED=$(( FAILED + 1 ))
    fi
    echo ""
done

# ast.parse reads the source and writes nothing, unlike py_compile, which writes __pycache__.
for f in "${PYTHON_FILES[@]}"; do
    echo "=== $f ==="
    if python3 -I -c 'import ast, sys; ast.parse(open(sys.argv[1], encoding="utf-8").read(), sys.argv[1])' "$f"; then
        echo "  clean"
    else
        FAILED=$(( FAILED + 1 ))
    fi
    echo ""
done

echo "------------------------------------------"
TOTAL=$(( ${#SHELL_FILES[@]} + ${#PYTHON_FILES[@]} ))
if [[ $FAILED -eq 0 ]]; then
    echo "All $TOTAL scripts clean."
else
    echo "$FAILED of $TOTAL script(s) have findings; see above."
fi

exit "$FAILED"
