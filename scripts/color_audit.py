#!/usr/bin/env python3
"""Compare the colors a site renders before and after migration.

usage: color_audit.py ORIGINAL_CSS NEW_CSS [light|dark] [PROFILE] [ORIGINAL_SRC]

ORIGINAL_CSS and NEW_CSS are built stylesheets (dist/assets/*.css). The last
argument is the theme the new site shows by default (DEFAULT_THEME); custom
properties from the theme blocks are resolved for it. Prints, per selector and
property, every color that differs, and every original selector whose colors
the new stylesheet no longer sets. Exit status is 1 when anything differs.

ORIGINAL_SRC (optional) is the original tree. A selector whose class, element,
or attribute value appears in none of its markup is reported as DEAD and does
not fail the audit: the original page never rendered it.

PROFILE (optional) is the site's style profile. Its section
`## 3.6 Color audit exceptions` is a table whose first column holds
`selector { property }` in backticks and whose second column holds the reason;
a listed difference is reported as EXCEPTION and does not fail the audit.
`selector { * }` covers every property of the selector.

The profile's section `## 3.6 Color remap` is a table whose first column holds
an original color and whose second column holds its new value, each as a hex
value in backticks. Every occurrence of the original color in ORIGINAL_CSS,
with its alpha, is read as the new value before the two stylesheets are
compared, so a palette change the person approved is listed once and not once
per declaration.
"""
import re
import sys

if sys.version_info < (3, 10):
    sys.exit(f"ERROR: Python 3.10+ required (current: {sys.version.split()[0]})")

NAMED = {'white': '#ffffff', 'black': '#000000', 'transparent': 'transparent'}
COLOR_PROPS = (
    'color', 'background', 'background-color', 'background-image', 'border',
    'border-color', 'border-top', 'border-right', 'border-bottom', 'border-left',
    'border-top-color', 'border-right-color', 'border-bottom-color',
    'border-left-color', 'outline', 'outline-color', 'box-shadow', 'fill',
    'stroke', 'text-decoration-color', 'caret-color', 'accent-color', 'text-shadow',
)
BACKGROUND = ('background', 'background-color', 'background-image')
HEX = re.compile(r'#[0-9a-fA-F]{3,8}\b')
FUNC = re.compile(r'(?:rgba?|hsla?)\([^)]*\)')
WORD = re.compile(r'\b(?:white|black|transparent)\b')


RUNTIME = re.compile(r'^(tingle|owl|is-|active|selected|visible)')


def markup_text(root):
    """Returns the text of every markup and script file under ROOT, skipping node_modules, dist, .git and
    styles."""
    import os
    chunks = []
    for base, dirs, files in os.walk(root):
        dirs[:] = [d for d in dirs if d not in ('node_modules', 'dist', '.git', 'styles')]
        for name in files:
            if name.endswith(('.tsx', '.ts', '.jsx', '.js', '.html', '.json')) and name != 'package-lock.json':
                try:
                    chunks.append(open(os.path.join(base, name), encoding='utf-8').read())
                except (OSError, UnicodeDecodeError):
                    pass
    text = '\n'.join(chunks)
    # commented-out markup is not rendered
    return re.sub(r'<!--.*?-->|/\*.*?\*/', '', text, flags=re.S)


def is_dead(selector, text):
    """True when the selector names a class, element, or attribute value that no markup holds."""
    if not text:
        return False
    for cls in re.findall(r'\.([A-Za-z_][\w-]*)', selector):
        if RUNTIME.match(cls):
            continue
        if re.search(r'(?<![\w-])%s(?![\w-])' % re.escape(cls), text):
            continue
        stem = re.sub(r'(--?)[^-]*$', r'\1', cls)
        if stem != cls and re.search(r'(?<![\w-])%s\$\{' % re.escape(stem), text):
            continue
        return True
    for val in re.findall(r'\[class[\^*$~|]?=["\']?([\w-]+)', selector):
        if val not in text:
            return True
    for val in re.findall(r'\[type=["\']?([\w-]+)', selector):
        if ('"%s"' % val) not in text and ("'%s'" % val) not in text:
            return True
    for tag in re.findall(r'(?:^|[\s>+~])(hr|blockquote|select|textarea|table|dl|ol)\b', selector):
        if ('<%s' % tag) not in text:
            return True
    m = re.search(r'#([\w-]+)', selector)
    if m and m.group(1) not in text:
        return True
    return False


# Returns CSS with its /* */ comments removed.
def strip_comments(css):
    return re.sub(r'/\*.*?\*/', '', css, flags=re.S)


def parse(css, context=''):
    """Yield (context, selector, declarations dict) for every style rule."""
    css = strip_comments(css)
    i, n, out = 0, len(css), []
    while i < n:
        j = css.find('{', i)
        if j < 0:
            break
        head = css[i:j].strip()
        depth, k = 1, j + 1
        while k < n and depth:
            depth += {'{': 1, '}': -1}.get(css[k], 0)
            k += 1
        body = css[j + 1:k - 1]
        if head.startswith('@'):
            if head.startswith(('@media', '@supports', '@layer')):
                out.extend(parse(body, (context + ' ' + head).strip()))
        else:
            decls = {}
            for part in re.split(r';(?![^(]*\))', body):
                if ':' in part:
                    prop, _, value = part.partition(':')
                    decls[prop.strip().lower()] = value.strip()
            for sel in head.split(','):
                out.append((context, re.sub(r'\s+', ' ', sel.strip()), decls))
        i = k
    return out


def theme_vars(rules, default):
    """Custom properties in effect for the default theme."""
    values = {}
    keep = []
    for ctx, sel, decls in rules:
        if 'prefers-color-scheme' in ctx:
            continue
        if sel == ':root':
            keep.append((0, decls))
        elif re.fullmatch(r":root\[data-theme=['\"]?%s['\"]?\]" % default, sel):
            keep.append((1, decls))
    for _, decls in sorted(keep, key=lambda pair: pair[0]):
        for prop, value in decls.items():
            if prop.startswith('--'):
                values[prop] = value
    return values


def normalize_color(text):
    """Returns a color (hex, named or a color function) in the canonical form fmt() writes."""
    text = text.strip().lower()
    if text in NAMED:
        return NAMED[text]
    if text.startswith('#'):
        h = text[1:]
        if len(h) in (3, 4):
            h = ''.join(c * 2 for c in h)
        r, g, b = (int(h[x:x + 2], 16) for x in (0, 2, 4))
        a = int(h[6:8], 16) / 255 if len(h) == 8 else 1
        return fmt(r, g, b, a)
    m = re.fullmatch(r'rgba?\(([^)]*)\)', text)
    if m:
        nums = [x for x in re.split(r'[\s,/]+', m.group(1).strip()) if x]
        vals = []
        for x in nums[:3]:
            vals.append(float(x[:-1]) * 2.55 if x.endswith('%') else float(x))
        a = 1.0
        if len(nums) > 3:
            a = float(nums[3][:-1]) / 100 if nums[3].endswith('%') else float(nums[3])
        return fmt(*vals, a)
    return text


# Returns R, G and B (0 to 255) as #rrggbb, followed by @alpha when A is below 0.995.
def fmt(r, g, b, a):
    s = '#%02x%02x%02x' % (round(r), round(g), round(b))
    return s if a >= 0.995 else '%s@%.2f' % (s, a)


def colors_in(value, variables):
    """Returns the sorted, distinct canonical colors in a declaration VALUE, after resolving var(--name)
    from VARIABLES (up to five levels deep)."""
    for _ in range(5):
        value = re.sub(r'var\((--[\w-]+)(?:\s*,[^)]*)?\)',
                       lambda m: variables.get(m.group(1), m.group(0)), value)
    found = [normalize_color(x) for x in HEX.findall(value) + FUNC.findall(value) + WORD.findall(value)]
    return sorted(set(found))


def collect(path, default):
    """Reads the stylesheet at PATH and returns the colors each selector sets, by property, with the
    custom properties of the DEFAULT theme resolved (no theme when DEFAULT is None)."""
    rules = parse(open(path, encoding='utf-8').read())
    variables = theme_vars(rules, default) if default else {}
    table = {}
    other = '[data-theme=%s]' % ('light' if default == 'dark' else 'dark')
    for ctx, sel, decls in rules:
        if 'prefers-color-scheme' in ctx:
            continue
        if default:
            sel = re.sub(r":root\[data-theme=['\"]?%s['\"]?\]\s*" % default, '', sel)
            if other.replace('[', '\\[') and re.search(r"data-theme=['\"]?%s" % ('light' if default == 'dark' else 'dark'), sel):
                continue
            if sel in (':root', ''):
                continue
        for prop, value in decls.items():
            if prop in COLOR_PROPS:
                cols = colors_in(value, variables)
                if cols:
                    table[(ctx, sel, prop)] = cols
    return table


def load_exceptions(path):
    """Rows of the profile's 3.6 table as {key: reason}."""
    try:
        text = open(path, encoding='utf-8').read()
    except OSError:
        return {}
    m = re.search(r'^## 3\.6 Color audit exceptions\s*$(.*?)(?=^## |\Z)', text, re.S | re.M)
    rows = {}
    if m:
        for row in re.finditer(r'^\|\s*`([^`]+)`\s*\|\s*(.*?)\s*\|?\s*$', m.group(1), re.M):
            rows[re.sub(r'\s+', ' ', row.group(1)).strip()] = row.group(2)
    return rows


def load_remap(path):
    """Rows of the profile's `## 3.6 Color remap` table as {original color: new color}."""
    try:
        text = open(path, encoding='utf-8').read()
    except OSError:
        return {}
    m = re.search(r'^## 3\.6 Color remap\s*$(.*?)(?=^## |\Z)', text, re.S | re.M)
    rows = {}
    if m:
        pair = r'^\|\s*`(#[0-9a-fA-F]{3,8})`\s*\|\s*`(#[0-9a-fA-F]{3,8})`\s*\|'
        for row in re.finditer(pair, m.group(1), re.M):
            old, new = normalize_color(row.group(1)), normalize_color(row.group(2))
            if rows.get(old, new) != new:
                sys.exit('3.6 Color remap lists %s with two different values' % old)
            rows[old] = new
    return rows


def apply_remap(table, remap):
    """The table with every remapped color replaced by its new value, alpha kept."""
    if not remap:
        return table
    out = {}
    for key, cols in table.items():
        out[key] = sorted({remap.get(c.partition('@')[0], c.partition('@')[0]) + c.partition('@')[1] + c.partition('@')[2]
                           for c in cols})
    return out


def shown(table, key):
    """The colors a rule paints: background longhands unioned, transparent dropped."""
    ctx, sel, prop = key
    props = BACKGROUND if prop in BACKGROUND else (prop,)
    cols = {c for p in props for c in table.get((ctx, sel, p), [])}
    return sorted(c for c in cols if not c.endswith('@0.00'))


# Returns the reason listed for SEL and PROP, or for every property of SEL (`*`), else a false
# value.
def excused(excuses, sel, prop):
    return excuses.get('%s { %s }' % (sel, prop)) or excuses.get('%s { * }' % sel)


def main():
    """Compares the colors of two stylesheets (ORIGINAL_CSS NEW_CSS [THEME] [PROFILE] [ORIGINAL_SRC]);
    exits 1 when anything differs."""
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    default = sys.argv[3] if len(sys.argv) > 3 else 'dark'
    excuses = load_exceptions(sys.argv[4]) if len(sys.argv) > 4 else {}
    text = markup_text(sys.argv[5]) if len(sys.argv) > 5 else ''
    orig = collect(sys.argv[1], None)
    if len(sys.argv) > 4:
        orig = apply_remap(orig, load_remap(sys.argv[4]))
    new = collect(sys.argv[2], default)
    changed, missing = [], []
    new_by_sel = {}
    for (ctx, sel, prop), cols in new.items():
        new_by_sel.setdefault((ctx, sel), {})[prop] = cols
    for (ctx, sel, prop), cols in sorted(orig.items()):
        got = new.get((ctx, sel, prop))
        if prop in BACKGROUND:
            # the shorthand and its longhands render the same layers, on both sides
            union = sorted({c for p in BACKGROUND for c in new.get((ctx, sel, p), [])})
            got = union or None
            cols = sorted({c for p in BACKGROUND for c in orig.get((ctx, sel, p), [])})
        # a fully transparent color paints nothing: it overrides an earlier color
        # (it stays in the table for that) but is not a color of the rule
        cols = [c for c in cols if not c.endswith('@0.00')]
        got = [c for c in got if not c.endswith('@0.00')] if got is not None else None
        if not cols:
            continue
        if not got:
            missing.append((ctx, sel, prop, cols))
        elif got != cols:
            changed.append((ctx, sel, prop, cols, got))
    allowed = 0
    kept_changed, kept_missing = [], []
    for item in changed:
        why = excused(excuses, item[1], item[2])
        if why:
            allowed += 1
            print('EXCEPTION %s { %s }: %s' % (item[1], item[2], why))
        else:
            kept_changed.append(item)
    for item in missing:
        why = excused(excuses, item[1], item[2])
        if why:
            allowed += 1
            print('EXCEPTION %s { %s }: %s' % (item[1], item[2], why))
        else:
            kept_missing.append(item)
    changed, missing = kept_changed, kept_missing
    dead, moved, still_missing = [], [], []
    for item in missing:
        ctx, sel, prop, cols = item
        last = re.split(r'[\s>+~]+', sel.strip())[-1]
        if is_dead(sel, text):
            dead.append(item)
        elif any(k[0] == ctx and k[2] == prop and re.split(r'[\s>+~]+', k[1].strip())[-1] == last
                 and shown(new, k) == cols for k, v in new.items()):
            moved.append(item)
        else:
            still_missing.append(item)
    missing = still_missing
    for ctx, sel, prop, cols in moved:
        print('MOVED   %s { %s }  same colors on the same element in a different rule' % (sel, prop))
    for ctx, sel, prop, cols in dead:
        print('DEAD    %s { %s }  not rendered by the original markup' % (sel, prop))
    for ctx, sel, prop, was, now in changed:
        print('CHANGED %s%s { %s }  was %s  now %s' % (ctx + ' ' if ctx else '', sel, prop, ' '.join(was), ' '.join(now)))
    for ctx, sel, prop, was in missing:
        twin = sorted({k[1] for k, v in new.items() if k[2] == prop and v == was})[:3]
        hint = ('  same colors on: ' + ', '.join(twin)) if twin else ''
        print('MISSING %s%s { %s }  was %s%s' % (ctx + ' ' if ctx else '', sel, prop, ' '.join(was), hint))
    print('\n%d changed, %d missing, %d listed as exceptions, %d moved, %d dead, %d original color declarations checked'
          % (len(changed), len(missing), allowed, len(moved), len(dead), len(orig)))
    sys.exit(1 if changed or missing else 0)


if __name__ == '__main__':
    main()
