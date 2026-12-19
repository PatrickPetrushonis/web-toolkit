#!/usr/bin/env bash
# layout_review.sh SITE gather|verify [ORIGINAL_REF]
#
# gather  One read-only data round for a site's differences from its original
#         build. Writes logs/layout_review/SITE_gather.txt.
#         Needs a prior `bash site_migrate.sh SITE verify` (its log and
#         layout report are the input). Changes nothing.
# verify  Runs the site_migrate.sh verify gate, then prints what is left and, per residual
#         group, a DIAGNOSIS: the box change in words, the markup and the rules behind it.
#         Writes logs/layout_review/SITE_verify.txt.
#
#         LAYOUT_AUDIT_TOLERANCE=0 bash layout_review.sh SITE verify  shows the differences of up to
#         2px that the audit ignores by default (layout_audit.py reads the variable).
#         LAYOUT_AUDIT_PROBE='sel;sel' adds computed width, padding and margin of the first match of
#         each selector, in both builds, under PROBES (layout_audit.py reads the variable).
#
# accept  Writes the layout differences that remain at the default tolerance into the profile's
#         `## 0.18 Layout audit exceptions` table, one row per item and property with its width range
#         and the given reason, then runs the gate again. Only box and scrollHeight differences are
#         accepted (type differences and MISSING elements are refused unless a 5th argument `force`).
#         bash layout_review.sh SITE accept "REASON" [force]. This is the only mode that writes.
#
# grep    Every scss declaration (original and current) whose selector path or property
#         matches REGEX, and every tsx line that matches it. Writes
#         logs/layout_review/SITE_grep.txt and prints it.
#
# diff    The original ref against the working tree for the given paths
#         (git diff -U0), uncapped. Writes logs/layout_review/SITE_diff.txt and prints it.
#
# ORIGINAL_REF defaults to the `original ref:` line in logs/migrate/SITE_verify.log.

# No -e: runs every check and reports each; see summary.
set -uo pipefail

if (( BASH_VERSINFO[0] < 4 )); then
  echo "ERROR: bash 4.0+ required (current: $BASH_VERSION)" >&2
  exit 1
fi
if [[ $EUID -eq 0 ]]; then
  echo "ERROR: do not run this with sudo, it creates files a normal user needs to own." >&2
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

SITE="${1:-}"
MODE="${2:-}"
REGEX=""
REF_ARG="${3:-}"
REASON=""
FORCE=""
if [ "$MODE" = accept ]; then
  REASON="${3:-}"
  FORCE="${4:-}"
  REF_ARG=""
fi
if [ "$MODE" = grep ]; then
  REGEX="${3:-}"
  REF_ARG="${4:-}"
fi
if [ "$MODE" = diff ]; then
  REF_ARG=""
fi

if [ -z "$SITE" ] || { [ "$MODE" != gather ] && [ "$MODE" != verify ] && [ "$MODE" != grep ] && [ "$MODE" != diff ] && [ "$MODE" != accept ]; } \
   || { [ "$MODE" = grep ] && [ -z "$REGEX" ]; } || { [ "$MODE" = diff ] && [ -z "${3:-}" ]; } \
   || { [ "$MODE" = accept ] && [ -z "$REASON" ]; }; then
  echo "usage: bash layout_review.sh SITE gather|verify [ORIGINAL_REF]"
  echo "       bash layout_review.sh SITE grep REGEX [ORIGINAL_REF]"
  echo "       bash layout_review.sh SITE diff PATH [PATH...]"
  echo "       bash layout_review.sh SITE accept \"REASON\" [force]"
  exit 2
fi

ROOT="${SITES_ROOT:-$HOME/Documents/Scripts}"
REPO="$ROOT/$SITE"
TOOLKIT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
AUDIT="$TOOLKIT_ROOT/logs/color_audit/$SITE"
LOG="$TOOLKIT_ROOT/logs/migrate/${SITE}_verify.log"
REPORT="$AUDIT/layout_report.txt"
OUT="$TOOLKIT_ROOT/logs/layout_review/${SITE}_${MODE}.txt"
mkdir -p -- "$TOOLKIT_ROOT/logs/layout_review" || exit 1

if [ ! -d "$REPO/.git" ]; then
  echo "no git repo at $REPO"
  exit 2
fi

REF="$REF_ARG"
if [ -z "$REF" ] && [ -f "$LOG" ]; then
  REF="$(grep -m1 '^original ref:' "$LOG" | sed 's/^original ref: *//')"
fi
if [ -z "$REF" ]; then
  echo "original ref not found in $LOG; pass it as the third argument"
  exit 2
fi
if ! git -C "$REPO" rev-parse --verify -q "${REF}^{commit}" >/dev/null; then
  echo "ref $REF is not a commit in $REPO"
  exit 2
fi

PYF="$(mktemp /tmp/layout_review_py.XXXXXX)"
trap 'rm -f "$PYF"' EXIT

cat > "$PYF" <<'PYEOF'
import os
import re
import subprocess
import sys
from collections import Counter, OrderedDict

LINE = re.compile(r'^(CHANGED|MISSING|ADDED|EXCEPTION)\s+(\S*?)@(\d+)\s+(.*?)\s+\{ (.+?) \}\s*(.*)$')
KEEP_PROP = re.compile(
    r'^(font|line-height|letter-spacing|text-|margin|padding|position$|top$|left$|right$|bottom$|'
    r'transform|width$|min-|max-|height$|display$|flex|gap|justify|align|float|overflow|z-index|'
    r'white-space|word|vertical-align|list-style|box-sizing|border(-(top|bottom|left|right))?(-width)?$)')
BASE_TAGS = {'html', 'body', 'input', 'select', 'textarea', 'button'}


def run(*args):
    p = subprocess.run(args, capture_output=True, text=True, errors='replace')
    return p.stdout


def read_report(path):
    rows = []
    try:
        with open(path, encoding='utf-8', errors='replace') as f:
            for ln in f:
                m = LINE.match(ln.rstrip('\n'))
                if m:
                    kind, route, w, item, prop, chg = m.groups()
                    rows.append((kind, route or '/', int(w), item, prop, chg.strip()))
    except OSError:
        pass
    return rows


def split_item(item):
    item = re.sub(r' #\d+$', '', item)
    m = re.match(r'^(\S+) (\S+) "(.*)"$', item)
    if m:
        return m.group(1), m.group(2), m.group(3)
    return '', item, ''


def fmt_widths(ws):
    ws = sorted(ws)
    if len(ws) > 6:
        return '%d..%d (%d widths)' % (ws[0], ws[-1], len(ws))
    return ','.join(map(str, ws))


def digest(path, cap):
    rows = read_report(path)
    if not rows:
        print('no layout report rows at ' + path)
        return
    kinds = Counter(r[0] for r in rows)
    print('rows by kind: ' + ', '.join('%s=%d' % kv for kv in kinds.items()))
    props = Counter(r[4] for r in rows if r[0] == 'CHANGED')
    print('CHANGED by property: ' + ', '.join('%s=%d' % kv for kv in props.most_common()))
    print('widths in report: ' + ','.join(str(w) for w in sorted({r[2] for r in rows})))
    groups = OrderedDict()
    for kind, route, w, item, prop, chg in rows:
        if kind not in ('CHANGED', 'MISSING', 'ADDED'):
            continue
        scope, tag, text = split_item(item)
        val = 'varies' if (kind == 'CHANGED' and prop == 'box') else chg
        key = (kind, route, scope, tag, prop, val)
        g = groups.setdefault(key, {'w': set(), 'texts': OrderedDict(), 'ex': chg, 'exw': {}, 'first': text})
        g['w'].add(w)
        g['texts'][text] = 1
        if val == 'varies' and w not in g['exw']:
            g['exw'][w] = chg if text == g['first'] else '(item "%s") %s' % (text[:14], chg)
    n = 0
    for (kind, route, scope, tag, prop, val), g in groups.items():
        texts = [t for t in g['texts'] if t]
        sample = ' | '.join('"%s"' % t[:28] for t in texts[:3])
        more = ' +%d more' % (len(texts) - 3) if len(texts) > 3 else ''
        change = g['ex'] if val == 'varies' else val
        if val == 'varies' and len(g['exw']) > 1:
            change = ' | '.join('%d: %s' % (w, g['exw'][w][:60]) for w in sorted(g['exw']))
        print('%-8s %s %s %s { %s }  widths %s  items %d %s%s  :: %s' % (
            kind, route, scope, tag, prop, fmt_widths(g['w']), len(texts), sample, more, change[:900]))
        n += 1
        if n >= cap:
            print('... %d more groups; see the report' % (len(groups) - n))
            break


def strip_comments(s):
    out = []
    i = 0
    n = len(s)
    q = None
    while i < n:
        c = s[i]
        if q:
            out.append(c)
            if c == '\\' and i + 1 < n:
                out.append(s[i + 1])
                i += 2
                continue
            if c == q:
                q = None
            i += 1
            continue
        if c in '"\'':
            q = c
            out.append(c)
            i += 1
            continue
        if c == '/' and i + 1 < n and s[i + 1] == '*':
            j = s.find('*/', i + 2)
            j = n if j < 0 else j + 2
            out.append('\n' * s.count('\n', i, j))
            i = j
            continue
        if c == '/' and i + 1 < n and s[i + 1] == '/' and (i == 0 or s[i - 1] in ' \t\n;{}'):
            j = s.find('\n', i)
            i = n if j < 0 else j
            continue
        out.append(c)
        i += 1
    return ''.join(out)


def parse(text):
    text = strip_comments(text)
    stack = []
    buf = []
    decls = []
    line = 1
    paren = 0
    q = None
    i = 0
    n = len(text)

    def add_decl():
        b = ''.join(buf).strip()
        buf.clear()
        if not b or b.startswith('@'):
            return
        k = b.find(':')
        if k < 0:
            return
        decls.append((line, tuple(stack), b[:k].strip(), ' '.join(b[k + 1:].split())))

    while i < n:
        c = text[i]
        if c == '\n':
            line += 1
        if q:
            buf.append(c)
            if c == '\\' and i + 1 < n:
                buf.append(text[i + 1])
                i += 2
                continue
            if c == q:
                q = None
            i += 1
            continue
        if c in '"\'':
            q = c
            buf.append(c)
            i += 1
            continue
        if c == '(':
            paren += 1
        elif c == ')':
            paren = max(0, paren - 1)
        if c == '#' and i + 1 < n and text[i + 1] == '{':
            j = i + 2
            d = 1
            while j < n and d:
                if text[j] == '{':
                    d += 1
                elif text[j] == '}':
                    d -= 1
                j += 1
            seg = text[i:j]
            buf.append(seg)
            line += seg.count('\n')
            i = j
            continue
        if paren == 0 and c == '{':
            stack.append(' '.join(''.join(buf).split()))
            buf.clear()
        elif paren == 0 and c == ';':
            add_decl()
        elif paren == 0 and c == '}':
            add_decl()
            if stack:
                stack.pop()
        else:
            buf.append(c)
        i += 1
    return decls


def load_orig(repo, ref):
    out = {}
    for f in run('git', '-C', repo, 'ls-tree', '-r', '--name-only', ref, '--', 'src/styles').split('\n'):
        if f.endswith('.scss'):
            out[f] = run('git', '-C', repo, 'show', '%s:%s' % (ref, f))
    return out


def load_cur(repo):
    out = {}
    base = os.path.join(repo, 'src', 'styles')
    for d, _, fs in os.walk(base):
        for f in fs:
            if f.endswith('.scss'):
                p = os.path.join(d, f)
                with open(p, encoding='utf-8', errors='replace') as h:
                    out[os.path.relpath(p, repo)] = h.read()
    return out


def parse_all(files):
    decls = []
    for f, t in sorted(files.items()):
        for line, stack, prop, val in parse(t):
            decls.append((f, line, stack, prop, val))
    vars_ = {}
    for f, line, stack, prop, val in decls:
        if not stack and prop.startswith('$'):
            vars_[prop] = re.sub(r'\s*!default\s*$', '', val)
    return decls, vars_


def px(expr, vars_, depth=0):
    expr = expr.strip()
    m = re.fullmatch(r'(\d+(?:\.\d+)?)px', expr)
    if m:
        return float(m.group(1))
    if expr.startswith('$') and depth < 5 and expr in vars_:
        return px(vars_[expr], vars_, depth + 1)
    return None


def bp_of(el, vars_):
    m = re.match(r'@include\s+breakpoint\((.*)\)\s*$', el)
    if m:
        arg = m.group(1).split(',')[0].strip()
        return ('min', px(arg, vars_), arg)
    m = re.match(r'@media\s+(.*)$', el)
    if m:
        mm = re.search(r'(min|max)-width:\s*([^)\s]+)', m.group(1))
        if mm:
            return (mm.group(1), px(mm.group(2), vars_), mm.group(2))
        return ('media', None, m.group(1)[:40])
    return None


def last_selector(stack):
    for el in reversed(stack):
        if not el.startswith('@'):
            return el
    return None


def match_tag(sel, tags):
    for alt in sel.split(','):
        parts = [p for p in re.split(r'[\s>+~]+', alt.strip()) if p]
        if not parts:
            continue
        last = parts[-1]
        if last == '*':
            return True
        m = re.match(r'^([a-z][a-z0-9]*)(?![\w-])', last)
        if m and m.group(1) in tags:
            return True
    return False


def label(stack, vars_):
    out = []
    for el in stack:
        b = bp_of(el, vars_)
        if b:
            kind, v, raw = b
            out.append('@%s(%s%s)' % (kind, raw, '=%dpx' % v if v is not None else ''))
        elif el.startswith('@'):
            out.append('[%s]' % el[:36])
        else:
            out.append(el)
    return ' '.join(out)


def rules(repo, ref, report, widths_s):
    rows = read_report(report)
    tags = set(BASE_TAGS)
    for r in rows:
        scope, tag, text = split_item(r[3])
        if re.match(r'^[a-z][a-z0-9]*$', tag):
            tags.add(tag)
    audit_w = {int(x) for x in re.findall(r'\d+', widths_s)}
    print('tags taken from the layout report: ' + ' '.join(sorted(tags)))
    for name, files in (('ORIGINAL', load_orig(repo, ref)), ('CURRENT', load_cur(repo))):
        decls, vars_ = parse_all(files)
        print('\n-- %s: %d style files, %d declarations' % (name, len(files), len(decls)))
        use = Counter()
        raws = {}
        for f, line, stack, prop, val in decls:
            seen = set()
            for el in stack:
                b = bp_of(el, vars_)
                if b:
                    key = (b[0], b[1] if b[1] is not None else b[2])
                    if key not in seen:
                        use[key] += 1
                        seen.add(key)
                    raws.setdefault(key, set()).add(b[2])
        print('breakpoints used (rules that sit inside one):')
        for key in sorted(use, key=lambda k: (str(k[0]), str(k[1]))):
            kind, v = key
            tested = ''
            if isinstance(v, float):
                tested = ('  audit widths cover %d and %d' % (v - 1, v)
                          if (int(v) in audit_w and int(v) - 1 in audit_w)
                          else '  NOT TESTED: audit widths lack %d and/or %d' % (v - 1, v))
            vs = ('%dpx' % v) if isinstance(v, float) else v
            print('  %-5s %-12s %-28s rules=%d%s' % (kind, vs, ','.join(sorted(raws[key])), use[key], tested))
        print('variables (font, screen, space, grid, header, footer, nav, line, weight, tracking):')
        shown = 0
        for f, line, stack, prop, val in decls:
            if (not stack and prop.startswith('$')
                    and re.search(r'font|screen|space|grid|header|footer|nav|line|weight|track|letter', prop, re.I)):
                print('  %s:%d  %s: %s' % (f, line, prop, val[:100]))
                shown += 1
                if shown >= 80:
                    break
        print('rules whose last selector is one of the audited tags (layout and type properties only):')
        seen = set()
        n = 0
        for f, line, stack, prop, val in decls:
            if not KEEP_PROP.match(prop) or prop.startswith('$'):
                continue
            if any(el.startswith(('@mixin', '@function')) for el in stack):
                continue
            sel = last_selector(stack)
            if sel is None or not match_tag(sel, tags):
                continue
            entry = '%s:%d  %s { %s: %s }' % (f, line, label(stack, vars_), prop, val[:80])
            if entry in seen:
                continue
            seen.add(entry)
            print('  ' + entry)
            n += 1
            if n >= 450:
                print('  ... capped at 450 lines')
                break


def texts(repo, ref, report):
    rows = read_report(report)
    seen = OrderedDict()
    for kind, route, w, item, prop, chg in rows:
        if kind in ('MISSING', 'ADDED'):
            scope, tag, text = split_item(item)
            if text.strip():
                seen[(kind, tag, text.strip())] = 1
    if not seen:
        print('no MISSING or ADDED elements in the report')
    for kind, tag, text in seen:
        print('%s %s "%s"' % (kind, tag, text))
        hits = (('original', run('git', '-C', repo, 'grep', '-n', '-F', '-e', text, ref, '--', 'src')),
                ('current', run('grep', '-rnF', '-e', text, os.path.join(repo, 'src'))))
        for lab, out in hits:
            lines = [x for x in out.split('\n') if x][:4]
            if not lines:
                print('  %s: no hit' % lab)
            for x in lines:
                x = x.replace(repo + '/', '')
                print('  %s: %s' % (lab, x[:170]))


def positioned(repo, ref, widths_s):
    """Rules behind the #fixed-top, #header and #wrap rows: fixed, sticky and absolute positions, and
    layout and type declarations of any selector that names a header or a nav."""
    audit_w = {int(x) for x in re.findall(r'\d+', widths_s)}
    for name, files in (('ORIGINAL', load_orig(repo, ref)), ('CURRENT', load_cur(repo))):
        decls, vars_ = parse_all(files)
        print('\n-- %s: positioned and header rules' % name)
        seen = set()
        n = 0
        for f, line, stack, prop, val in decls:
            if prop.startswith('$') or any(el.startswith(('@mixin', '@function')) for el in stack):
                continue
            sels = [el for el in stack if not el.startswith('@')]
            named = any(re.search(r'header|nav|fixed', el, re.I) for el in sels)
            pos = prop == 'position' and val.split()[0] in ('fixed', 'sticky', 'absolute')
            if not (pos or (named and KEEP_PROP.match(prop))):
                continue
            entry = '%s:%d  %s { %s: %s }' % (f, line, label(stack, vars_), prop, val[:80])
            if entry in seen:
                continue
            seen.add(entry)
            print('  ' + entry)
            n += 1
            if n >= 220:
                print('  ... capped at 220 lines')
                break


def grep_mode(repo, ref, rx_s):
    """Every scss declaration whose selector path or property matches rx_s, and every tsx line that
    matches it, in the original and in the current source."""
    rx = re.compile(rx_s, re.I)
    for name, files in (('ORIGINAL', load_orig(repo, ref)), ('CURRENT', load_cur(repo))):
        decls, vars_ = parse_all(files)
        print('\n-- %s: scss declarations matching /%s/' % (name, rx_s))
        seen = set()
        n = 0
        for f, line, stack, prop, val in decls:
            if any(el.startswith(('@mixin', '@function')) for el in stack):
                continue
            lab = label(stack, vars_)
            if not (rx.search(lab) or rx.search(prop)):
                continue
            entry = '%s:%d  %s { %s: %s }' % (f, line, lab, prop, val[:80])
            if entry in seen:
                continue
            seen.add(entry)
            print('  ' + entry)
            n += 1
            if n >= 400:
                print('  ... capped at 400 lines')
                break
        print('-- %s: tsx lines matching /%s/' % (name, rx_s))
        if name == 'ORIGINAL':
            out = run('git', '-C', repo, 'grep', '-nEi', '-e', rx_s, ref, '--', 'src/*.tsx')
        else:
            out = run('grep', '-rnEi', '--include=*.tsx', '-e', rx_s, os.path.join(repo, 'src'))
        lines = [x for x in out.split('\n') if x]
        for x in lines[:120]:
            x = x.replace(repo + '/', '')
            x = re.sub(r'^[0-9a-f]{40}\^?:', '', x)
            print('  ' + x[:170])
        if len(lines) > 120:
            print('  ... %d more lines' % (len(lines) - 120))


NUM = r'(-?\d+(?:\.\d+)?)'


def read_box(chg):
    return {m.group(1): (float(m.group(2)), float(m.group(3)))
            for m in re.finditer(r'\b([xywh]) ' + NUM + r'->' + NUM, chg)}


def classify(d):
    """Plain-language reading of one box change: {'x': (a, b), 'w': (a, b), ...}."""
    dx = d['x'][1] - d['x'][0] if 'x' in d else 0
    dw = d['w'][1] - d['w'][0] if 'w' in d else 0
    dh = d['h'][1] - d['h'][0] if 'h' in d else 0
    dy = d['y'][1] - d['y'][0] if 'y' in d else 0
    parts = []
    if dx or dw:
        left, right = dx, dx + dw
        if left == -right and left:
            parts.append('both edges move out by %d (side inset %s by %d each side)' % (
                abs(left), 'lost' if left < 0 else 'gained', abs(left)))
        else:
            parts.append('left edge %+d, right edge %+d (width %+d)' % (left, right, dw))
    if dh:
        parts.append('height %+d%s' % (dh, ' (follows the width change)' if (dx or dw) else
                                       ' at the same width: line count, line-height or padding'))
    if dy and not (dx or dw or dh):
        parts.append('moved %+d by content above' % dy)
    elif dy:
        parts.append('y %+d' % dy)
    return '; '.join(parts) or 'no x/y/w/h numbers'


def text_key(text):
    m = re.split(r"['\"&<>{}]", text)[0].strip()
    if len(m) < 8:
        m = text.strip()[:14]
    if len(m) > 24:
        m = m[:24].rsplit(' ', 1)[0]
    return m


def classes_of(line):
    out = []
    for m in re.finditer(r'className=(?:"([^"]*)"|\{`([^`]*)`\}|\{([^}]*)\})', line):
        if m.group(3) is not None:
            out += re.findall(r"'([^']*)'", m.group(3))
        else:
            out += (re.sub(r'\$\{[^}]*\}', ' ', m.group(1) or m.group(2) or '')).split()
    return [c for c in out if re.fullmatch(r'[A-Za-z_][\w-]*', c)]


def chain(lines, idx):
    recs = []
    cur = len(lines[idx]) - len(lines[idx].lstrip())
    i = idx
    while i >= 0 and len(recs) < 8:
        ln = lines[i]
        if ln.strip():
            ind = len(ln) - len(ln.lstrip())
            if i == idx or ind < cur:
                tags = re.findall(r'<([A-Za-z][\w.]*)', ln)
                cl = classes_of(ln)
                st = 'style=' in ln
                if cl or st:
                    recs.append((tags[-1] if tags else '?', cl, st))
                cur = min(cur, ind)
        i -= 1
    return list(reversed(recs))


INLINE = ('strong', 'b', 'em', 'i', 'a', 'span', 'br', 'small', 'code', 'mark', 'sup', 'sub', 'u', 'abbr')


def element_block(lines, idx, tag):
    start = idx
    while start > 0 and idx - start < 12 and not re.search(r'<%s\b' % re.escape(tag), lines[start]):
        start -= 1
    if not re.search(r'<%s\b' % re.escape(tag), lines[start]):
        start = idx
    end = idx
    while end < len(lines) - 1 and end - idx < 12 and not re.search(r'</%s>' % re.escape(tag), lines[end]):
        end += 1
    block = lines[start:end + 1]
    inline = sorted(set(re.findall(r'<(%s)\b' % '|'.join(INLINE), '\n'.join(block[1:] if tag in INLINE else block))))
    return block[:10], inline


def markup_hits(repo, ref, key, side, tag):
    """[(path, lineno, line, chain, block, inline, key_used)] for the first two lines containing key;
    a shorter key (fewer words) is tried when none matches."""
    words = key.split()
    keys = [key] + [' '.join(words[:n]) for n in range(len(words) - 1, 0, -1) if len(' '.join(words[:n])) >= 6]
    for k in keys:
        if side == 'original':
            out = run('git', '-C', repo, 'grep', '-n', '-F', '-e', k, ref, '--', 'src/*.tsx')
            rx = re.compile(r'^[^:]*:(.+?):(\d+):(.*)$')
        else:
            out = run('grep', '-rnF', '--include=*.tsx', '-e', k, os.path.join(repo, 'src'))
            rx = re.compile(r'^(.+?):(\d+):(.*)$')
        found = [x for x in out.split('\n') if x][:2]
        if not found:
            continue
        hits = []
        for ln in found:
            m = rx.match(ln)
            if not m:
                continue
            path, no, body = m.group(1), int(m.group(2)), m.group(3)
            if side == 'original':
                src = run('git', '-C', repo, 'show', '%s:%s' % (ref, path))
            else:
                with open(path, encoding='utf-8', errors='replace') as h:
                    src = h.read()
                path = os.path.relpath(path, repo)
            lines = src.split('\n')
            block, inline = element_block(lines, no - 1, tag)
            hits.append((path, no, body.strip(), chain(lines, no - 1), block, inline, k))
        return hits
    return []


def class_rx(c):
    pat = re.sub(r'\d+', '\x00', re.escape(c)).replace('\x00', r'(?:\d+|#\{[^}]*\})')
    return re.compile(r'\.' + pat + r'(?![\w-])')


def diagnose(repo, ref, report, cap_groups=8):
    rows = [r for r in read_report(report) if r[0] == 'CHANGED' and r[4] != 'scrollHeight']
    if not rows:
        print('no CHANGED rows other than scrollHeight')
        return
    groups = OrderedDict()
    for kind, route, w, item, prop, chg in rows:
        scope, tag, text = split_item(item)
        groups.setdefault((route, scope, tag, prop), []).append((w, text, chg))
    sides = {}
    for name, files in (('original', load_orig(repo, ref)), ('current', load_cur(repo))):
        sides[name] = parse_all(files)
    shown = set()
    for gi, ((route, scope, tag, prop), recs) in enumerate(groups.items()):
        if gi >= cap_groups:
            print('\n... %d more groups not diagnosed' % (len(groups) - gi))
            break
        print('\n### %s %s %s { %s }' % (route, scope, tag, prop))
        if prop == 'box':
            seen_w = set()
            for w, text, chg in sorted(recs, key=lambda r: r[0]):
                if w in seen_w:
                    continue
                seen_w.add(w)
                d = read_box(chg)
                print('  READ %5d: %s%s' % (w, classify(d) if d else chg[:80],
                                           '' if text == recs[0][1] else '   (item "%s")' % text[:14]))
        else:
            for w, text, chg in recs[:3]:
                print('  %5d: %s' % (w, chg[:100]))
        if prop == 'box':
            by_item = OrderedDict()
            for w, text, chg in recs:
                by_item.setdefault(text, {}).setdefault(w, chg)
            print('  ALL ITEMS (deltas by width; x/w/h/y):')
            for text, per in list(by_item.items())[:14]:
                cells = []
                for w in sorted(per):
                    d = read_box(per[w])
                    cells.append('%d:%s' % (w, ' '.join('%s%+g' % (k, d[k][1] - d[k][0]) for k in 'xwhy'
                                                         if k in d and d[k][1] != d[k][0]) or ('raw: ' + per[w].strip()[:44])))
                print('    "%s"  %s' % (text[:30], ' | '.join(cells)))
            if len(by_item) > 14:
                print('    ... %d more items' % (len(by_item) - 14))
        texts = []
        for w, text, chg in recs:
            if text.strip() and text not in texts:
                texts.append(text)
        classes = OrderedDict()
        inline_tags = OrderedDict()
        for text in texts[:2]:
            key = text_key(text)
            print('  item "%s"' % text[:40])
            for side in ('original', 'current'):
                hits = markup_hits(repo, ref, key, side, tag)
                if not hits:
                    print('    %s: no markup hit for "%s"' % (side, key))
                for path, no, body, ch, block, inline, used in hits:
                    print('    %s %s:%d  %s' % (side, path, no, body[:90]))
                    print('      ancestors: ' + (' > '.join('%s%s%s' % (t, ('.' + '.'.join(c)) if c else '', ' [style]' if st else '')
                                                           for t, c, st in ch) or 'none'))
                    if inline:
                        print('      inline elements inside <%s>: %s' % (tag, ' '.join(inline)))
                    for bl in block[:8]:
                        print('        | ' + bl.strip()[:120])
                    for t in inline:
                        inline_tags[t] = 1
                    for t, c, st in ch:
                        for cl in c:
                            classes[cl] = 1
        crx = [class_rx(c) for c in classes]
        for name in ('original', 'current'):
            decls, vars_ = sides[name]
            out = []
            for f, line, stack, p, val in decls:
                if p.startswith('$') or not KEEP_PROP.match(p):
                    continue
                if any(el.startswith(('@mixin', '@function')) for el in stack):
                    continue
                sels = [el for el in stack if not el.startswith('@')]
                if not sels:
                    continue
                joined = ' '.join(sels)
                bare = (match_tag(sels[-1], {tag} | set(inline_tags)) and not re.search(r'[.#\[]', sels[-1])
                        and sels[-1].strip() != '*')
                root = (match_tag(sels[-1], {'html', 'body'}) or sels[-1].strip() in ('*', ':root')) \
                    and re.match(r'(font|line-height|letter-spacing|text-|word|white-space|hyphens)', p)
                if bare or root or any(rx.search(joined) for rx in crx):
                    out.append('%s:%d  %s { %s: %s }' % (f, line, label(stack, vars_), p, val[:80]))
            new = [e for e in OrderedDict.fromkeys(out) if (name, e) not in shown]
            print('  %s rules for <%s>, its inline elements, the classes above and html/body type (%d, %d already shown):' % (
                name.upper(), tag, len(new), len(set(out)) - len(new)))
            for e in new[:40]:
                shown.add((name, e))
                print('    ' + e)
            if len(new) > 40:
                print('    ... %d more' % (len(new) - 40))


def probes(report):
    """Probe values that differ between the old and new build, from the PROBE lines of the report."""
    rows = OrderedDict()
    try:
        with open(report, encoding='utf-8', errors='replace') as f:
            for ln in f:
                if not ln.startswith('PROBE'):
                    continue
                parts = re.split(r'\s{2,}', ln.strip(), maxsplit=4)
                if len(parts) < 5:
                    continue
                _, where, side, sel, vals = parts
                d = OrderedDict()
                for kv in vals.split(', '):
                    k, _, v = kv.partition(' ')
                    d[k] = v
                rows.setdefault(sel, OrderedDict()).setdefault(where, {})[side] = d
    except OSError:
        pass
    if not rows:
        print('no PROBE lines in ' + report)
        return
    for sel, wheres in rows.items():
        out = []
        same = 0
        for where, sides in sorted(wheres.items(), key=lambda kv: int(re.search(r'@(\d+)', kv[0]).group(1))):
            o, n = sides.get('old'), sides.get('new')
            if o is None or n is None:
                out.append((where, ['only in ' + ('old' if o else 'new')]))
                continue
            diffs = ['%s %s->%s' % (k, o.get(k), n.get(k)) for k in o if o.get(k) != n.get(k)]
            diffs += ['%s ->%s' % (k, n[k]) for k in n if k not in o]
            if diffs:
                out.append((where, diffs))
            else:
                same += 1
        print('%s   (identical at %d of %d widths)' % (sel, same, len(wheres)))
        for where, diffs in out:
            print('    %-8s %s' % (where.lstrip('/'), ', '.join(diffs)))


def accept(repo, profile, report, reason, force):
    """Append the CHANGED box and scrollHeight rows of the report to the profile's exceptions table."""
    rows = [r for r in read_report(report) if r[0] in ('CHANGED', 'MISSING')]
    if not rows:
        print('nothing to accept: no CHANGED or MISSING rows in the report')
        return 0
    other = [r for r in rows if r[0] == 'MISSING' or r[4] not in ('box', 'scrollHeight')]
    if other and not force:
        print('NOT ACCEPTED: %d rows are not box or scrollHeight differences; fix those, or pass force:' % len(other))
        for kind, route, w, item, prop, chg in other[:20]:
            print('  %s %s@%d %s { %s } %s' % (kind, route, w, item, prop, chg[:70]))
        return 3
    groups = OrderedDict()
    for kind, route, w, item, prop, chg in rows:
        g = groups.setdefault((item, prop), {'w': set(), 'max': 0.0})
        g['w'].add(w)
        for a, b in re.findall(r'(-?\d+(?:\.\d+)?)\s*->\s*(-?\d+(?:\.\d+)?)', chg):
            g['max'] = max(g['max'], abs(float(b) - float(a)))
    with open(profile, encoding='utf-8') as h:
        lines = h.read().split('\n')
    start = None
    for i, ln in enumerate(lines):
        if ln.strip() == '## 0.18 Layout audit exceptions':
            start = i
            break
    if start is None:
        print('ABORT: no "## 0.18 Layout audit exceptions" section in ' + profile)
        return 4
    end = len(lines)
    for i in range(start + 1, len(lines)):
        if lines[i].strip().startswith('## '):
            end = i
            break
    table = [i for i in range(start + 1, end) if lines[i].strip().startswith('|')]
    if not table:
        print('ABORT: the exceptions section has no table in ' + profile)
        return 4
    existing = {ln.strip().strip('|').split('|')[0].strip().strip('`') for ln in lines[start + 1:end]
                if ln.strip().startswith('|')}
    reason = reason.replace('|', '/').strip()
    new_rows = []
    print('ACCEPTED (item { property } @widths: largest change in px):')
    for (item, prop), g in groups.items():
        cell = '%s { %s } @%d-%d' % (item, prop, min(g['w']), max(g['w']))
        print('  %-70s %s' % (cell[:70], ('%g' % g['max'])))
        if cell not in existing:
            new_rows.append('| `%s` | %s |' % (cell, reason))
    lines[table[-1] + 1:table[-1] + 1] = new_rows
    with open(profile, 'w', encoding='utf-8') as h:
        h.write('\n'.join(lines))
    print('added %d rows to %s' % (len(new_rows), profile))
    return 0


cmd = sys.argv[1]
if cmd == 'digest':
    digest(sys.argv[2], int(sys.argv[3]))
elif cmd == 'rules':
    rules(sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5])
elif cmd == 'texts':
    texts(sys.argv[2], sys.argv[3], sys.argv[4])
elif cmd == 'grep':
    grep_mode(sys.argv[2], sys.argv[3], sys.argv[4])
elif cmd == 'accept':
    sys.exit(accept(sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5], len(sys.argv) > 6 and sys.argv[6] == 'force'))
elif cmd == 'probes':
    probes(sys.argv[2])
elif cmd == 'diagnose':
    diagnose(sys.argv[2], sys.argv[3], sys.argv[4])
elif cmd == 'positioned':
    positioned(sys.argv[2], sys.argv[3], sys.argv[4])
PYEOF

# Runs the embedded Python helper with the arguments given.
py() { python3 -I "$PYF" "$@"; }
# Prints $1 as a section heading.
sec() { printf '\n===== %s =====\n' "$1"; }
# Runs git in the site repository.
g() { git -C "$REPO" "$@"; }

WIDTHS=""
[ -f "$LOG" ] && WIDTHS="$(grep -m1 '^widths:' "$LOG" | sed 's/^widths: *//')"

PROFILE="$(ls "$REPO"/docs/style_profile_*.md 2>/dev/null | head -1)"

# Prints the review gather: git state, gate result, layout digest, diagnosis, missing and added
# elements, rules, source diff and file trees.
gather() {
  sec "META"
  echo "site: $SITE"
  echo "repo: $REPO"
  echo "original ref: $REF"
  echo "audit widths: ${WIDTHS:-unknown (no widths line in $LOG)}"
  echo "profile: ${PROFILE:-none}"
  echo "-- git log"
  g log --oneline -5
  echo "-- git status --short"
  g status --short
  [ -f "$LOG" ] || echo "WARNING: $LOG missing; run: bash $SCRIPT_DIR/site_migrate.sh $SITE verify"
  [ -f "$REPORT" ] || echo "WARNING: $REPORT missing; the layout digest below is empty"

  sec "GATE RESULT (from $LOG)"
  [ -f "$LOG" ] && grep -E '^(== result|[0-9]+ error|WARN|ERROR|CHANGED|MISSING|[0-9]+ changed|changed [0-9]+)' "$LOG" | grep -vE '^(CHANGED|MISSING) +/@' | head -40

  sec "LAYOUT DIGEST (groups of the same change across items and widths)"
  py digest "$REPORT" 400

  sec "DIAGNOSIS (per residual group: what changed, the markup, the rules behind it)"
  py diagnose "$REPO" "$REF" "$REPORT"

  sec "MISSING AND ADDED ELEMENTS: where their text is in the original and the current source"
  py texts "$REPO" "$REF" "$REPORT"

  sec "BREAKPOINTS, TOKENS AND RULES (original and current)"
  py rules "$REPO" "$REF" "$REPORT" "$WIDTHS"

  sec "POSITIONED AND HEADER RULES (behind #fixed-top, #header and #wrap)"
  py positioned "$REPO" "$REF" "$WIDTHS"

  sec "MARKUP AND SCRIPT DIFF (original ref against the working tree, src/*.tsx and src/*.ts)"
  g diff --stat "$REF" -- 'src/*.tsx' 'src/*.ts' | tail -n 60
  for f in $(g diff --name-only "$REF" -- 'src/*.tsx' 'src/*.ts'); do
    echo "--- $f"
    g diff --no-color -U0 "$REF" -- "$f" | head -n 120
  done

  sec "FILE TREES"
  echo "-- original src"
  g ls-tree -r --name-only "$REF" -- src
  echo "-- current src"
  (cd "$REPO" && find src -type f | sort)

  sec "PROFILE HEADINGS"
  if [ -n "$PROFILE" ]; then
    grep -n '^## ' "$PROFILE"
    echo "-- layout sections in this profile"
    awk '/^## 0\.18 Layout audit/{p=1; print; next} /^## /{p=0} p' "$PROFILE"
  fi
  REFPROFILE="$(grep -l '^## 0.18 Layout audit exceptions' "$ROOT"/*/docs/style_profile_*.md 2>/dev/null | grep -v "/$SITE/" | head -1)"
  if [ -n "$REFPROFILE" ]; then
    echo "-- format reference: $REFPROFILE"
    awk '/^## 0\.18 Layout audit/{p=1; print; next} /^## /{p=0} p' "$REFPROFILE"
  fi

  sec "SCREEN TOKENS ACROSS THE SITES"
  grep -rnE '^\$[a-z-]*screen:' "$ROOT"/*/src/styles/utilities/_variables.scss 2>/dev/null

  sec "TOOLS"
  sha256sum "$SCRIPT_DIR/layout_audit.py" "$SCRIPT_DIR/site_migrate.sh" "$SCRIPT_DIR/layout_review.sh" 2>/dev/null
  echo "-- extra widths in site_migrate.sh"
  grep -nE 'extra-widths|EXTRA_WIDTHS' "$SCRIPT_DIR/site_migrate.sh" 2>/dev/null
}

# Runs site_migrate.sh SITE verify and prints the gate result and what is left in the layout report.
verify() {
  VOUT="$TOOLKIT_ROOT/logs/layout_review/${SITE}_verify.out"
  bash "$SCRIPT_DIR/site_migrate.sh" "$SITE" verify > "$VOUT" 2>&1
  RC=$?
  sec "GATE"
  echo "site_migrate.sh exit code: $RC"
  grep -E '^(== result|[0-9]+ error|WARN|ERROR|[0-9]+ changed|changed [0-9]+|log:)' "$VOUT" | head -40
  sec "WHAT IS LEFT IN THE LAYOUT REPORT"
  py digest "$REPORT" 80
  if grep -q '^PROBE' "$REPORT" 2>/dev/null; then
    sec "PROBES (values that differ, old build -> new build; set LAYOUT_AUDIT_PROBE='selector;selector')"
    py probes "$REPORT"
  fi
  sec "DIAGNOSIS (per residual group: what changed, the markup, the rules behind it)"
  py diagnose "$REPO" "$REF" "$REPORT"
  sec "MISSING AND ADDED ELEMENTS"
  py texts "$REPO" "$REF" "$REPORT"
  if grep -qE '^(CHANGED|MISSING) +[^ ]+ +#(fixed-top|header|wrap)' "$REPORT" 2>/dev/null; then
    sec "POSITIONED AND HEADER RULES (a #fixed-top, #header or #wrap row is left)"
    py positioned "$REPO" "$REF" "$WIDTHS"
  fi
  sec "WORKING TREE"
  g status --short
  g diff --stat
}

# Runs the gate, records the remaining differences in the style profile with REASON, runs the gate
# again and prints both results; returns the accept step's status when it fails.
accept() {
  [ -n "$PROFILE" ] || { echo "no docs/style_profile_*.md in $REPO"; return 2; }
  VOUT="$TOOLKIT_ROOT/logs/layout_review/${SITE}_accept.out"
  env -u LAYOUT_AUDIT_TOLERANCE -u LAYOUT_AUDIT_PROBE bash "$SCRIPT_DIR/site_migrate.sh" "$SITE" verify > "$VOUT" 2>&1
  sec "BEFORE (default tolerance)"
  grep -E '^(== result|[0-9]+ error|ERROR|[0-9]+ changed|changed [0-9]+)' "$VOUT" | head -20
  sec "ACCEPT"
  py accept "$REPO" "$PROFILE" "$REPORT" "$REASON" $FORCE
  ACC=$?
  [ "$ACC" -eq 0 ] || return "$ACC"
  env -u LAYOUT_AUDIT_TOLERANCE -u LAYOUT_AUDIT_PROBE bash "$SCRIPT_DIR/site_migrate.sh" "$SITE" verify > "$VOUT" 2>&1
  RC=$?
  sec "AFTER"
  echo "site_migrate.sh exit code: $RC"
  grep -E '^(== result|[0-9]+ error|WARN|ERROR|[0-9]+ changed|changed [0-9]+|log:)' "$VOUT" | head -40
  sec "WORKING TREE"
  g status --short
}

if [ "$MODE" = diff ]; then
  { sec "DIFF original ref $REF against the working tree: ${*:3}"; g diff --no-color -U0 "$REF" -- "${@:3}"; } 2>&1 | tee "$OUT"
  echo
  echo "wrote $OUT"
elif [ "$MODE" = accept ]; then
  accept 2>&1 | tee "$OUT"
  echo
  echo "wrote $OUT"
elif [ "$MODE" = grep ]; then
  { sec "GREP /$REGEX/ (original ref $REF)"; py grep "$REPO" "$REF" "$REGEX"; } 2>&1 | tee "$OUT"
  echo
  echo "wrote $OUT"
elif [ "$MODE" = gather ]; then
  gather > "$OUT" 2>&1
  echo "wrote $OUT ($(wc -l < "$OUT") lines)"
else
  verify 2>&1 | tee "$OUT"
  echo
  echo "wrote $OUT"
fi
