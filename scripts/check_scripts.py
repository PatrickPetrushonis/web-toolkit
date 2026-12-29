#!/usr/bin/env python3
# Checks every tracked shell and Python script in the repositories under ROOT against the rules of
# docs/style_guide_script.md of this repository that a program can decide, and reports one
# line per finding.
#
#   scripts/check_scripts.py [-r ROOT] [-q] [REPO ...]
#
#   -r   directory that holds the repositories (default: the parent of this repository)
#   -q   print the summary only
#   REPO a repository directory name under ROOT, or a path; default: every repository found
#
# A repository is a directory under ROOT, or one level below it, that holds .git. Tracked files
# come from git, so an untracked file is not read. Identical copies of a script are checked once
# and reported once. Nothing is written.
#
# A script records a documented exception in its first 30 lines:
#   # check_scripts: skip B4,B8 reason for the exception
# Exit status: 0 when no finding, 1 when at least one finding, 2 on a usage error.
#
# Rules:
#   S1 history phrase     S2 shebang and executable bit disagree     S3 syntax error
#   B1 bash shebang       B2 set -euo pipefail    B3 bash version check   B4 mv or mkdir without --
#   B5 bare counter       B6 exec > >(tee         B7 (( )) inside [[ ]]   B8 grep without || true
#   B9 function without a doc comment             B10 shellcheck warning or error
#   P1 python shebang     P2 version check        P3 unguarded geteuid    P4 subprocess call
#   P5 bare or broad except   P6 mutable default  P7 no __main__ guard   P8 no docstring
#   P9 unused import
#   O1 option with no short form                  W1 Python script with no Bash wrapper
#   X1 exception without a reason
# check_scripts: skip S1 HISTORY_RE holds the phrases the rule looks for
import argparse
import ast
import hashlib
import re
import shutil
import subprocess
import sys
from pathlib import Path
from typing import NamedTuple

if sys.version_info < (3, 9):
    sys.exit(f'ERROR: Python 3.9+ required (current: {sys.version.split()[0]})')

SITE = Path(__file__).resolve().parent.parent
SKIP_PARTS = ('node_modules/', 'venv/', '.venv/', '.agents/', 'dist/')
HISTORY_RE = re.compile(
    r'\b(previously|formerly|old implementation|was previously|has been changed|was changed'
    r'|replaces the previous)\b', re.I)
SKIP_RE = re.compile(r'^\s*#\s*check_scripts:\s*skip\s+([A-Z][A-Z0-9,]*)\s*(.*)')
FUNC_RE = re.compile(r'^\s*(?:function\s+)?([A-Za-z_]\w*)\s*\(\)\s*\{')
LABEL_RE = re.compile(r'^\s*(-{1,2}[A-Za-z][\w-]*(?:\s*\|\s*-{1,2}[A-Za-z][\w-]*)*)\)')
STATEMENT_RE = re.compile(r'(?:^|&&|\|\||;|\|)\s*(?:sudo\s+)?(mv|mkdir)\s(.*)')
SOURCED_RE = re.compile(r"[Ss]ourced by|[Ss]ource,? (?:don't|do not) run|not executable")
QUOTED_RE = re.compile(r'"(?:\\.|[^"\\])*"|\'[^\']*\'')


class Finding(NamedTuple):
    line: int
    rule: str
    text: str


class Script(NamedTuple):
    repo: Path
    rel: str
    mode: str


def die(message):
    """Prints message to stderr as a usage error and exits with status 2."""
    print('ERROR: ' + message, file=sys.stderr)
    sys.exit(2)


def run(command, cwd=None):
    """Returns (status, combined output) of command without raising."""
    done = subprocess.run(command, cwd=cwd, capture_output=True, text=True, check=False)
    return done.returncode, done.stdout + done.stderr


def repositories(root):
    """The repositories under root: directories holding .git at depth one or two."""
    found = []
    for path in sorted(root.glob('*/')) + sorted(root.glob('*/*/')):
        parts = path.relative_to(root).parts
        if (path / '.git').exists() and not any(p.rstrip('/') in parts for p in SKIP_PARTS):
            found.append(path)
    return found


def is_script(repo, rel, mode):
    """True for a tracked shell or Python script, or an executable file that opens with #!."""
    if mode == '160000' or any(part in rel for part in SKIP_PARTS):
        return False
    if rel.endswith(('.sh', '.bash', '.py')):
        return True
    path = repo / rel
    return mode == '100755' and path.is_file() and path.read_bytes()[:2] == b'#!'


def tracked_scripts(repo):
    """Returns the Script entries git tracks in repo."""
    status, out = run(['git', '-C', str(repo), 'ls-files', '-s', '-z'])
    scripts = []
    for entry in out.split('\0') if status == 0 else []:
        head, _, rel = entry.partition('\t')
        if head and is_script(repo, rel, head.split()[0]):
            scripts.append(Script(repo, rel, head.split()[0]))
    return scripts


def exceptions_of(lines, findings):
    """The rule ids a script excuses in its first 30 lines; an excuse with no reason is X1."""
    excused = set()
    for number, line in enumerate(lines[:30], 1):
        match = SKIP_RE.search(line)
        if match:
            excused.update(match.group(1).split(','))
            if not match.group(2).strip():
                findings.append(Finding(number, 'X1', 'exception has no reason'))
    return excused


def unquoted(line):
    """The line with every quoted string emptied, so a command inside a message is not read."""
    return QUOTED_RE.sub('""', line)


def option_findings(labels, line):
    """O1 findings for option label groups such as '-f|--force'; a group needs a short form."""
    return [Finding(line, 'O1', f'option {label} has no short form')
            for label in labels if all(part.startswith('--') for part in label.split('|'))]


def common_findings(lines, mode, sourced=False):
    """S1 and S2: history phrases and the shebang against the executable bit."""
    found = []
    for number, line in enumerate(lines, 1):
        if HISTORY_RE.search(line):
            found.append(Finding(number, 'S1', f'history phrase: {line.strip()[:80]}'))
    if sourced:
        if mode == '100755':
            found.append(Finding(1, 'S2', 'a sourced file is executable'))
        return found
    shebang = bool(lines) and lines[0].startswith('#!')
    if shebang and mode != '100755':
        found.append(Finding(1, 'S2', 'has a shebang but is not executable'))
    if not shebang and mode == '100755':
        found.append(Finding(1, 'S2', 'is executable but has no shebang'))
    return found


def bash_header(lines, sourced):
    """B1 to B3 for an executable Bash script."""
    found = []
    if lines[0] != '#!/usr/bin/env bash':
        found.append(Finding(1, 'B1', f'shebang is {lines[0]!r}'))
    if sourced:
        return found
    set_at = next((i for i, line in enumerate(lines) if line.startswith('set ')), len(lines))
    set_line = lines[set_at] if set_at < len(lines) else ''
    ok_set = set_line.startswith('set -euo pipefail') or (
        set_line.startswith('set -uo pipefail') and any('No -e' in x for x in lines[:set_at]))
    if not ok_set:
        found.append(Finding(1, 'B2', f'set line is {set_line!r}'))
    if not any('BASH_VERSINFO' in line for line in lines):
        found.append(Finding(1, 'B3', 'no bash version check'))
    return found


def bash_lines(lines):
    """B4 to B9: per-line and per-function checks of a Bash script."""
    found = []
    for number, line in enumerate(lines, 1):
        text = line.strip()
        if text.startswith('#'):
            continue
        plain = unquoted(line)
        hit = STATEMENT_RE.search(plain)
        if hit and ' -- ' not in ' ' + hit.group(2):
            found.append(Finding(number, 'B4', f'{hit.group(1)} without --: {text[:70]}'))
        if re.match(r'\s*\(\(\s*\w+\s*(\+\+|--)\s*\)\)\s*$', line):
            found.append(Finding(number, 'B5', f'bare counter statement: {text[:70]}'))
        if 'exec > >(tee' in line:
            found.append(Finding(number, 'B6', 'exec > >(tee ...) races the prompt'))
        if re.search(r'\[\[[^\]]*\(\(', plain):
            found.append(Finding(number, 'B7', f'(( )) inside [[ ]]: {text[:70]}'))
        more = ' ' + lines[number] if line.endswith('\\') and number < len(lines) else ''
        logical = line + more
        if re.search(r'=\s*"?\$\(\s*e?grep\b', line) and '||' not in logical and not re.match(
                r'\s*(if|while|until|local|declare)\b', line):
            found.append(Finding(number, 'B8', f'grep assignment without || true: {text[:60]}'))
        func = FUNC_RE.match(line)
        if func and '}' not in line.split('{', 1)[1]:
            before = next((p for p in reversed(lines[:number - 1]) if p.strip()), '')
            if not before.lstrip().startswith('#'):
                found.append(Finding(number, 'B9', f'function {func.group(1)} has no doc comment'))
    return found


def bash_options(lines):
    """O1 findings for the case labels of a Bash script."""
    found = []
    for number, line in enumerate(lines, 1):
        match = LABEL_RE.match(line)
        if match:
            found.extend(option_findings([match.group(1).replace(' ', '')], number))
    return found


def shellcheck_findings(path):
    """B10 findings: shellcheck warnings and errors, run from the script's own directory."""
    if not shutil.which('shellcheck'):
        return []
    _, out = run(['shellcheck', '-x', '-S', 'warning', '-f', 'gcc', path.name], cwd=path.parent)
    found = []
    for row in out.split('\n'):
        match = re.match(r'.*?:(\d+):\d+: (?:warning|error): (.*)', row)
        if match:
            found.append(Finding(int(match.group(1)), 'B10', match.group(2)[:100]))
    return found


def check_bash(path, lines, mode):
    """Every Bash finding of a script, including syntax and shellcheck."""
    header = ' '.join(line.lstrip('# ') for line in lines[:8] if line.startswith('#'))
    marked = bool(SOURCED_RE.search(header))
    found = common_findings(lines, mode, marked)
    if not lines[0].startswith('#!'):
        if not marked:
            found.append(Finding(1, 'B1', 'no shebang and no header comment saying it is sourced'))
    else:
        found.extend(bash_header(lines, marked))
    found.extend(bash_lines(lines))
    found.extend(bash_options(lines))
    status, out = run(['bash', '-n', str(path)])
    if status:
        found.append(Finding(1, 'S3', f'bash -n failed: {out.strip()[:100]}'))
    return found + shellcheck_findings(path)


def python_defects(tree, lines):
    """P3 to P6, P8 and P9 from the syntax tree of a Python script."""
    found = []
    imported, used = {}, set()
    for node in ast.walk(tree):
        if isinstance(node, (ast.Import, ast.ImportFrom)):
            if getattr(node, 'module', '') == '__future__':
                continue
            for alias in node.names:
                imported[(alias.asname or alias.name).split('.')[0]] = node.lineno
        elif isinstance(node, ast.Name):
            used.add(node.id)
        elif isinstance(node, ast.Call) and isinstance(node.func, ast.Attribute):
            if getattr(node.func.value, 'id', '') == 'subprocess':
                names = [k.arg for k in node.keywords]
                if node.func.attr == 'run' and 'check' not in names:
                    found.append(Finding(node.lineno, 'P4', 'subprocess.run has no check='))
                if 'shell' in names:
                    found.append(Finding(node.lineno, 'P4', 'subprocess call passes shell='))
        elif isinstance(node, ast.ExceptHandler):
            broad = node.type is None or getattr(node.type, 'id', '') in (
                'Exception', 'BaseException')
            reraises = any(isinstance(n, ast.Raise) and n.exc is None for n in ast.walk(node))
            if broad and not reraises:
                found.append(Finding(node.lineno, 'P5', 'bare or broad except'))
        elif isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)):
            defaults = node.args.defaults + [d for d in node.args.kw_defaults if d]
            if any(isinstance(d, (ast.List, ast.Dict, ast.Set)) for d in defaults):
                found.append(Finding(node.lineno, 'P6', f'{node.name} has a mutable default'))
            is_test_method = node.name.startswith('test_') or node.name in ('setUp', 'tearDown')
            if len(node.body) > 2 and ast.get_docstring(node) is None and not is_test_method:
                found.append(Finding(node.lineno, 'P8', f'{node.name} has no docstring'))
    found.extend(Finding(line, 'P9', f'{name} is imported and never used')
                 for name, line in imported.items()
                 if name not in used and 'noqa' not in lines[line - 1])
    found.extend(Finding(node.lineno, 'P3', 'geteuid is called without hasattr')
                 for node in ast.walk(tree)
                 if isinstance(node, ast.Call) and getattr(node.func, 'attr', '') == 'geteuid'
                 and 'hasattr' not in lines[node.lineno - 1])
    return found


def python_options(tree):
    """O1 findings: add_argument calls whose option strings are all long."""
    found = []
    for node in ast.walk(tree):
        if isinstance(node, ast.Call) and getattr(node.func, 'attr', '') == 'add_argument':
            names = [a.value for a in node.args if isinstance(a, ast.Constant)
                     and isinstance(a.value, str) and a.value.startswith('-')]
            if names and all(name.startswith('--') for name in names):
                found.append(Finding(node.lineno, 'O1', f'option {names[0]} has no short form'))
    return found


def is_test(rel):
    """True for a test module, which needs no wrapper or __main__ guard."""
    name = rel.rsplit('/', 1)[-1]
    return name.startswith('test_') or '/tests/' in '/' + rel


def check_python(lines, mode, rel):
    """Every Python finding of a script that parses; S3 when it does not."""
    text = '\n'.join(lines)
    try:
        tree = ast.parse(text)
    except SyntaxError as error:
        return [Finding(error.lineno or 1, 'S3', f'syntax error: {error.msg}')], False
    found = common_findings(lines, mode)
    executable = mode == '100755'
    guarded = "__name__ == '__main__'" in text or '__name__ == "__main__"' in text
    if executable and lines[0] != '#!/usr/bin/env python3' and lines[0].startswith('#!'):
        found.append(Finding(1, 'P1', f'shebang is {lines[0]!r}'))
    if (executable or guarded) and 'sys.version_info' not in text:
        found.append(Finding(1, 'P2', 'no version check against sys.version_info'))
    if executable and not guarded and not is_test(rel):
        found.append(Finding(1, 'P7', 'executable with no __main__ guard'))
    found.extend(python_defects(tree, lines))
    found.extend(python_options(tree))
    cli = 'add_argument' in text or 'sys.argv' in text
    return found, executable and guarded and cli and not is_test(rel)


def check_script(script):
    """Returns (findings, needs_wrapper) of one script; W1 is decided per copy by the caller."""
    path = script.repo / script.rel
    lines = path.read_text(encoding='utf-8', errors='replace').split('\n')
    lines = lines[:-1] if lines and lines[-1] == '' else lines
    needs_wrapper = False
    if not lines:
        return [Finding(1, 'S3', 'empty file')], False
    if script.rel.endswith('.py') or 'python' in lines[0]:
        found, needs_wrapper = check_python(lines, script.mode, script.rel)
    else:
        found = check_bash(path, lines, script.mode)
    excused = exceptions_of(lines, found)
    kept = sorted((f for f in found if f.rule not in excused), key=lambda f: (f.line, f.rule))
    return kept, needs_wrapper and 'W1' not in excused


def parse_args():
    """Returns the arguments with root as an absolute Path."""
    parser = argparse.ArgumentParser(description='Check against docs/style_guide_script.md.')
    parser.add_argument('-r', '--root', type=Path, default=SITE.parent,
                        help='directory that holds the repositories (default: the parent of '
                             'this repository)')
    parser.add_argument('-q', '--quiet', action='store_true', help='print the summary only')
    parser.add_argument('repos', nargs='*', metavar='REPO', help='repositories to check')
    args = parser.parse_args()
    args.root = args.root.expanduser().resolve()
    if not args.root.is_dir():
        die(f'{args.root} is not a directory')
    return args


def label_of(repo, root):
    """The repository's path below root, or its full path when it lies elsewhere."""
    return repo.relative_to(root) if root in repo.parents else repo


def select(args):
    """The repositories to check: those named, or every one found under root."""
    if not args.repos:
        return repositories(args.root)
    chosen = []
    for name in args.repos:
        path = Path(name).expanduser()
        path = (path if path.is_absolute() or path.exists() else args.root / name).resolve()
        if not (path / '.git').exists():
            die(f'{path} is not a repository')
        chosen.append(path)
    return chosen


def main():
    """Prints the findings of every script and a summary; returns 1 when there are findings."""
    args = parse_args()
    repos = select(args)
    groups, wrappers = {}, {}
    for repo in repos:
        scripts = tracked_scripts(repo)
        wrappers[repo] = {s.rel: (repo / s.rel).read_text(errors='replace')
                          for s in scripts if s.rel.endswith('.sh')}
        for script in scripts:
            key = hashlib.sha256((repo / script.rel).read_bytes()).hexdigest() + script.mode
            groups.setdefault(key, []).append(script)
    counts, total = {}, 0
    for members in sorted(groups.values(), key=lambda g: (str(g[0].repo), g[0].rel)):
        first = members[0]
        findings, needs_wrapper = check_script(first)
        label = f'{label_of(first.repo, args.root)}/{first.rel}'
        copies = f' (and {len(members) - 1} identical copies)' if len(members) > 1 else ''
        for finding in findings:
            counts[finding.rule] = counts.get(finding.rule, 0) + 1
            total += 1
            if not args.quiet:
                print(f'{label}:{finding.line}: {finding.rule} {finding.text}{copies}')
        for member in members if needs_wrapper else []:
            if not any(Path(member.rel).name in body for body in wrappers[member.repo].values()):
                counts['W1'] = counts.get('W1', 0) + 1
                total += 1
                if not args.quiet:
                    print(f'{label_of(member.repo, args.root)}/{member.rel}:1: W1 no Bash '
                          f'wrapper in this repository names this script')
    print(f'scripts: {len(groups)} distinct in {len(repos)} repositories')
    for rule in sorted(counts):
        print(f'  {rule}: {counts[rule]}')
    print(f'findings: {total}')
    return 1 if total else 0


if __name__ == '__main__':
    sys.exit(main())
