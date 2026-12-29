#!/usr/bin/env python3
"""Compares two compiled stylesheets and refuses differences a pack adoption may not make.

Usage:
  python3 css_guard.py --before FILE --after FILE --site NAME [--doc PROFILE.md]
  python3 css_guard.py --self-test

A site keeps its look when a pack replaces its styles. Allowed without a listing: any difference in
margin*, padding*, gap, row-gap and column-gap. Every other difference needs a row in the site's profile
doc, section "## 1.5 Pack adoption exceptions":

  | `selector { property }` | reason |

`selector` is the last selector of the rule, with any @media or @supports around it ignored. `*` stands for
every selector or every property, but not for both in one row. Exit 0 when every difference is allowed
or listed, 1 when one is not, 2 on a bad argument or a bad table.

Known limit: it compares which rules and declarations exist, not the order of rules in the file.
"""
import argparse
import re
import sys

if sys.version_info < (3, 10):
    sys.exit(f"ERROR: Python 3.10+ required (current: {sys.version.split()[0]})")

SECTION = '## 1.5 Pack adoption exceptions'
SPACING = re.compile(r'^(?:margin|padding)(?:-[a-z-]+)?$|^(?:gap|row-gap|column-gap)$')
CONTAINERS = ('@media', '@supports', '@layer', '@container', '@keyframes', '@-webkit-keyframes', '@-moz-keyframes')


# Returns TEXT with every run of whitespace collapsed to one space.
def squash(text):
    return ' '.join(text.split())


def parse_css(text):
    """{context tuple: {property: [values]}} of a compiled stylesheet.

    The context is the chain of heads that surrounds the declarations: ('@media (...)', '.a').
    Quotes and parentheses hide `;`, `{` and `}`.
    """
    text = re.sub(r'/\*.*?\*/', '', text, flags=re.S)
    rules = {}
    pos, n = 0, len(text)

    def record(ctx, stmt):
        """Adds one statement to the rules under the context CTX when it is a property declaration."""
        stmt = squash(stmt)
        if not stmt:
            return
        key = ctx or ('@top',)
        if ':' in stmt and not stmt.startswith('@'):
            prop, value = stmt.split(':', 1)
            prop = prop.strip()
            prop = prop if prop.startswith('--') else prop.lower()
            rules.setdefault(key, {}).setdefault(prop, []).append(squash(value))
        else:
            rules.setdefault(key, {}).setdefault('@statement', []).append(stmt)

    def block(ctx):
        """Reads one `{ }` block from the current position, treating quoted text as opaque."""
        nonlocal pos
        buf, depth, quote = '', 0, ''
        while pos < n:
            c = text[pos]
            if quote:
                buf += c
                if c == '\\' and pos + 1 < n:
                    buf += text[pos + 1]
                    pos += 2
                    continue
                if c == quote:
                    quote = ''
                pos += 1
                continue
            if c in '"\'':
                quote = c
            elif c == '(':
                depth += 1
            elif c == ')':
                depth -= 1
            elif depth <= 0 and c == '{':
                head = squash(buf)
                buf = ''
                pos += 1
                block(ctx + (head,))
                continue
            elif depth <= 0 and c == ';':
                record(ctx, buf)
                buf = ''
                pos += 1
                continue
            elif depth <= 0 and c == '}':
                record(ctx, buf)
                pos += 1
                return
            buf += c
            pos += 1
        record(ctx, buf)

    block(())
    return {k: v for k, v in rules.items() if v}


def differences(before, after):
    """[(context, property, old values, new values)] where the two stylesheets disagree."""
    found = []
    for key in sorted(set(before) | set(after)):
        old, new = before.get(key, {}), after.get(key, {})
        for prop in sorted(set(old) | set(new)):
            if old.get(prop) != new.get(prop):
                found.append((key, prop, old.get(prop), new.get(prop)))
    return found


# Returns the last selector of a rule context KEY; the @media or @supports around it is ignored.
def selector_of(key):
    return key[-1]


def load_exceptions(path):
    """[(selector, property, reason)] from the doc's exception table; raises ValueError on a bad row."""
    if not path:
        return None
    try:
        text = open(path).read()
    except OSError:
        return None
    i = text.find(SECTION)
    if i < 0:
        return []
    rest = text[i + len(SECTION):]
    m = re.search(r'\n#{1,6} ', rest)
    body = rest[:m.start()] if m else rest
    rows = []
    for line in body.splitlines():
        m = re.match(r'^\|\s*`([^`]+)`\s*\|\s*(.*?)\s*\|\s*$', line)
        if not m:
            continue
        spec = re.match(r'^(.*?)\s*\{\s*([^{}]+?)\s*\}$', m.group(1).strip())
        if not spec:
            raise ValueError(f'exception row is not `selector {{ property }}`: {line.strip()}')
        selector, prop, reason = squash(spec.group(1)), spec.group(2).strip(), m.group(2)
        if not selector or not reason:
            raise ValueError(f'exception row needs a selector and a reason: {line.strip()}')
        if selector == '*' and prop == '*':
            raise ValueError(f'exception row would switch the guard off: {line.strip()}')
        rows.append((selector, prop, reason))
    return rows


# Returns True when an exception row covers the selector of KEY (or `*`) and PROP (or `*`).
def listed(exceptions, key, prop):
    return any(s in ('*', selector_of(key)) and p in ('*', prop) for s, p, _ in exceptions)


def show(key, prop, old, new):
    """Returns one report line: the context chain, the property, the old values and the new values."""
    where = ' > '.join(key)
    was = '; '.join(old) if old else 'absent'
    now = '; '.join(new) if new else 'absent'
    return f'{where} {{ {prop} }}: {was} -> {now}'


def judge(before_text, after_text, exceptions):
    """(refused, allowed, excepted) lists of differences."""
    refused, allowed, excepted = [], [], []
    for diff in differences(parse_css(before_text), parse_css(after_text)):
        key, prop = diff[0], diff[1]
        if SPACING.match(prop):
            allowed.append(diff)
        elif listed(exceptions or [], key, prop):
            excepted.append(diff)
        else:
            refused.append(diff)
    return refused, allowed, excepted


def run(before_path, after_path, site, doc, max_shown=0):
    """max_shown is the number of refused differences printed; 0 prints every one."""
    try:
        exceptions = load_exceptions(doc)
    except ValueError as exc:
        print(f'ERROR  {site}: {exc}')
        return 2
    before, after = open(before_path).read(), open(after_path).read()
    refused, allowed, excepted = judge(before, after, exceptions)
    note = 'no profile doc' if exceptions is None else f'{len(exceptions)} exception row(s)'
    if not (refused or allowed or excepted):
        print(f'SAME  {site}: compiled CSS has no difference ({note})')
        return 0
    shown = refused[:max_shown] if max_shown else refused
    for diff in shown:
        print('REFUSE  ' + show(*diff))
    if len(refused) > len(shown):
        print(f'REFUSE  ... and {len(refused) - len(shown)} more')
    if refused:
        print(f'DIFF  {site}: {len(refused)} difference(s) outside margin, padding and gap and not listed in '
              f'"{SECTION}" of the profile doc ({note}); allowed {len(allowed)}, listed {len(excepted)}')
        return 1
    print(f'OK  {site}: only allowed differences: {len(allowed)} in margin, padding or gap, {len(excepted)} listed '
          f'({note})')
    return 0


def self_test():
    """Runs the built-in fixtures against the guard and prints how many passed."""
    import os
    import tempfile
    base = ('.a {\n  color: red;\n  margin: 4px;\n}\n@media (min-width: 10px) {\n  .a {\n    width: 1px;\n  }\n}\n'
            '.b {\n  background: url("data:image/svg+xml;utf8,<svg a=\'1\'>");\n}\n')
    cases = [
        ('identical', base, base, '', 0),
        ('whitespace only', base, base.replace('  ', '    '), '', 0),
        ('margin changed', base, base.replace('margin: 4px', 'margin: 8px'), '', 0),
        ('padding added', base, base.replace('.a {', '.a {\n  padding-left: 3px;', 1), '', 0),
        ('gap rule added', base, base + '.c {\n  row-gap: 2px;\n}\n', '', 0),
        ('color changed', base, base.replace('red', 'blue'), '', 1),
        ('property added', base, base.replace('color: red;', 'color: red;\n  top: 0;'), '', 1),
        ('rule removed', base, base.replace('.b {', '.z {'), '', 1),
        ('media rule changed', base, base.replace('width: 1px', 'width: 2px'), '', 1),
        ('rule added', base, base + '.c {\n  color: red;\n}\n', '', 1),
        ('semicolon in url kept whole', base, base.replace('utf8,<svg', 'utf8,<svg x'), '', 1),
        ('listed property', base, base.replace('red', 'blue'), '| `.a { color }` | pack token |\n', 0),
        ('listed selector', base, base.replace('red', 'blue').replace('1px', '2px'),
         '| `.a { * }` | pack rewrite |\n', 0),
        ('listed property everywhere', base, base.replace('red', 'blue'), '| `* { color }` | pack token |\n', 0),
        ('other property still refused', base, base.replace('red', 'blue').replace('width: 1px', 'width: 2px'),
         '| `.a { color }` | pack token |\n', 1),
        ('row for everything', base, base.replace('red', 'blue'), '| `* { * }` | everything |\n', 2),
        ('row without braces', base, base, '| `.a color` | x |\n', 2),
        ('row without reason', base, base, '| `.a { color }` |  |\n', 2),
    ]
    fails = 0
    with tempfile.TemporaryDirectory() as tmp:
        for name, old, new, table, want in cases:
            paths = {k: os.path.join(tmp, k) for k in ('before.css', 'after.css', 'doc.md')}
            open(paths['before.css'], 'w').write(old)
            open(paths['after.css'], 'w').write(new)
            open(paths['doc.md'], 'w').write(f'# Doc\n\n{SECTION}\n\n| Rule | Reason |\n|---|---|\n{table}\n## 2 Next\n')
            import contextlib
            import io
            with contextlib.redirect_stdout(io.StringIO()):
                got = run(paths['before.css'], paths['after.css'], 'fixture', paths['doc.md'])
            ok = got == want
            fails += not ok
            print(f'{"PASS" if ok else "FAIL"}  {name} (exit {got}, want {want})')
        open(paths['doc.md'], 'w').write('# Doc\n')
        import contextlib
        import io
        with contextlib.redirect_stdout(io.StringIO()):
            got = run(paths['before.css'], paths['after.css'], 'fixture', paths['doc.md'])
        print(f'{"PASS" if got == 0 else "FAIL"}  a doc without the section lists nothing (exit {got})')
        fails += got != 0
        with contextlib.redirect_stdout(io.StringIO()):
            got = run(paths['before.css'], paths['after.css'], 'fixture', os.path.join(tmp, 'missing.md'))
        print(f'{"PASS" if got == 0 else "FAIL"}  a missing doc lists nothing (exit {got})')
        fails += got != 0
        two = base.replace('red', 'blue').replace('width: 1px', 'width: 2px')
        open(paths['before.css'], 'w').write(base)
        open(paths['after.css'], 'w').write(two)
        for limit, want_more in ((0, False), (1, True), (5, False)):
            buf = io.StringIO()
            with contextlib.redirect_stdout(buf):
                run(paths['before.css'], paths['after.css'], 'fixture', None, limit)
            text = buf.getvalue()
            lines = [ln for ln in text.splitlines() if ln.startswith('REFUSE  ') and ' more' not in ln]
            ok = ('... and 1 more' in text) == want_more and len(lines) == (1 if limit == 1 else 2)
            print(f'{"PASS" if ok else "FAIL"}  max_shown {limit} prints the limit and the remainder line')
            fails += not ok
    print(f'\n{len(cases) + 5 - fails} of {len(cases) + 5} fixtures passed')
    return fails


def main():
    """Parses the command line and runs the guard or, with --self-test, the fixtures; the exit status is
    0, 1 or 2 as in the module docstring."""
    ap = argparse.ArgumentParser(description='Compiled CSS guard for pack adoption.')
    ap.add_argument('-b', '--before')
    ap.add_argument('-a', '--after')
    ap.add_argument('-s', '--site', default='site')
    ap.add_argument('-d', '--doc')
    ap.add_argument('-x', '--max-shown', type=int, default=0)
    ap.add_argument('-T', '--self-test', action='store_true')
    args = ap.parse_args()
    if args.self_test:
        sys.exit(1 if self_test() else 0)
    if not args.before or not args.after:
        ap.error('--before and --after are required')
    sys.exit(run(args.before, args.after, args.site, args.doc, args.max_shown))


if __name__ == '__main__':
    main()
