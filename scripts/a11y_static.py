#!/usr/bin/env python3
# Scans one web site's source for markup, script and style patterns that map to WCAG 2.2 Level A
# and AA success criteria, and prints one tab-separated line per finding. Writes nothing.
#
#   a11y_static.py SITE_DIR
#
# SITE_DIR holds `src/`. The scan reads `src/`, `public/` and `index.html` (markup in .astro,
# .tsx, .jsx and .html files; scripts; .scss and .css styles; .md and .mdx content), skipping
# node_modules, dist and tool caches.
#
# Output lines (fields separated by a tab):
#   SITE      <name>  <files scanned>
#   FINDING   <rule>  <criterion and level>  <file:line>  <detail>
#   ABSENT    <rule>  <criterion and level>  <detail>      a site-wide fact that is missing
#   PRESENT   <rule>  <detail>                             a site-wide fact that holds
#   SUMMARY   <rule>  <count>
#
# Every FINDING is a candidate for review, not a verdict: the scan reads text, not the rendered
# page. Known limits: a control whose name comes from a component (`<Icon />` inside a button) is
# treated as named; an input whose id is built at run time (`id={field.id}`) is not matched to a
# label; a handler attached in another file is not seen, so `role="tab"` without arrow-key
# handling is judged across the whole site. The rendered audit (a11y_axe.py) covers what text
# cannot.
import sys

if sys.version_info < (3, 9):
    sys.exit(f'ERROR: Python 3.9+ required (current: {sys.version.split()[0]})')

import argparse
import os
import re
from dataclasses import dataclass, field
from pathlib import Path
from typing import List, NamedTuple

MARKUP_EXTS = ('.astro', '.tsx', '.jsx', '.html')
SCRIPT_EXTS = ('.astro', '.tsx', '.jsx', '.ts', '.js', '.mjs', '.html')
STYLE_EXTS = ('.scss', '.css')
CONTENT_EXTS = ('.md', '.mdx')
SKIP_DIRS = {'node_modules', 'dist', '.astro', '.git', '.wrangler', '.vscode', '.agents'}
TAG_START = re.compile(
    r'<(img|svg|a|button|input|select|textarea|iframe|video|audio|html|meta|table|marquee|blink'
    r'|div|span|li|p|section)(?=[\s/>])')
COMMENT_RE = re.compile(r'<!--.*?-->|/\*.*?\*/', re.S)
LINE_COMMENT_RE = re.compile(r'(?m)(^|\s)//.*$')
DETAIL_MAX = 110
PERSONAL_RE = re.compile(
    r'name|email|tel|phone|address|street|city|zip|postal|user|pass|org|company|birth|card', re.I)
CLICK_RE = re.compile(r'(?<![\w-])(onClick|onclick|@click|on:click|onMouseDown)(?![\w-])')
LANDMARKS = ('main', 'nav', 'header', 'footer')


class Finding(NamedTuple):
    """One candidate issue: the rule id, the criterion with its level, the place and a detail."""
    rule: str
    criterion: str
    where: str
    detail: str


class Tag(NamedTuple):
    """An opening tag: its name, the attribute text, that text with quoted and braced content
    blanked to underscores (same length), the offsets of the tag in the file, and the text up to
    its closing tag ('' for a self-closing tag)."""
    name: str
    attrs: str
    skeleton: str
    start: int
    end: int
    inner: str


@dataclass
class Signals:
    """Site-wide facts gathered while the files are read."""
    landmarks: dict = field(default_factory=lambda: {name: 0 for name in LANDMARKS})
    skip_link: bool = False
    focus_visible: bool = False
    reduced_motion: bool = False
    fixed_bars: List[str] = field(default_factory=list)
    scroll_padding: bool = False
    tab_roles: List[str] = field(default_factory=list)
    arrow_keys: bool = False
    files: int = 0


def die(message):
    """Prints `REFUSED: ` and the message to stderr and exits with status 1."""
    print('REFUSED: ' + message, file=sys.stderr)
    sys.exit(1)


def blank(match):
    """Replacement function: the matched text with every character but newlines made a space, so
    line numbers survive the removal of comments."""
    return re.sub(r'[^\n]', ' ', match.group(0))


def strip_comments(text, line_comments):
    """Returns the text with block comments (and, when asked, `//` comments) blanked."""
    text = COMMENT_RE.sub(blank, text)
    return LINE_COMMENT_RE.sub(blank, text) if line_comments else text


def source_files(site):
    """Returns the sorted files to scan under src/, public/ and the root index.html."""
    found = []
    for base in (site / 'src', site / 'public'):
        for current, dirs, names in os.walk(base):
            dirs[:] = [name for name in dirs if name not in SKIP_DIRS]
            found.extend(Path(current) / name for name in names)
    index = site / 'index.html'
    if index.is_file():
        found.append(index)
    return sorted(found)


def read_tag(text, start):
    """Reads the attributes of the tag whose name ends at `start`; returns (attrs, skeleton, end)
    with `end` just after the closing `>`, or None when the tag never closes. Quotes and `{ }`
    expressions are tracked so a `>` inside an arrow function or a string does not end the tag."""
    out, depth, quote, quote_top = [], 0, '', False
    i, size = start, len(text)
    while i < size:
        c = text[i]
        if quote:
            if c == '\\' and i + 1 < size:
                out.append('__')
                i += 2
                continue
            if c == quote:
                quote = ''
                out.append('"' if quote_top else '_')
            else:
                out.append('_')
        elif c in '"\'' or (c == '`' and depth > 0):
            quote, quote_top = c, depth == 0
            out.append('"' if quote_top else '_')
        elif c == '{':
            out.append('{' if depth == 0 else '_')
            depth += 1
        elif c == '}':
            depth = max(0, depth - 1)
            out.append('}' if depth == 0 else '_')
        elif c == '>' and depth == 0:
            return text[start:i], ''.join(out), i + 1
        else:
            out.append(c if depth == 0 else '_')
        i += 1
    return None


def find_tags(text):
    """Yields a Tag for every opening tag of a name in TAG_START."""
    for match in TAG_START.finditer(text):
        parsed = read_tag(text, match.end())
        if parsed is None:
            continue
        attrs, skeleton, end = parsed
        name = match.group(1)
        inner = ''
        if not attrs.rstrip().endswith('/'):
            closing = re.compile(rf'</{name}\s*>').search(text, end, end + 6000)
            if closing:
                inner = text[end:closing.start()]
        yield Tag(name, attrs, skeleton, match.start(), end, inner)


def has_attr(tag, *names):
    """True when the tag carries any of the attributes (case-insensitive, outside any value)."""
    return any(re.search(rf'(?<![\w:@.-]){re.escape(name)}(?![\w:-])', tag.skeleton, re.I)
               for name in names)


def attr_value(tag, name):
    """Returns the value of an attribute: the text of a quoted value, the `{...}` text of an
    expression, or '' for a bare attribute; None when the attribute is absent."""
    found = re.search(rf'(?<![\w:@.-]){re.escape(name)}(?![\w:-])(\s*=\s*)?', tag.skeleton, re.I)
    if not found:
        return None
    if not found.group(1):
        return ''
    i = found.end()
    lead = tag.attrs[i:i + 1]
    if lead in ('"', "'"):
        close = tag.attrs.find(lead, i + 1)
        return tag.attrs[i + 1:close] if close != -1 else None
    if lead == '{':
        return tag.attrs[i:]
    return re.split(r'\s', tag.attrs[i:], maxsplit=1)[0]


def is_dynamic(value):
    """True when an attribute value is an expression, not literal text."""
    return value is not None and value.startswith('{')


def inner_has_name(inner):
    """True when the text between a control's tags can name it: visible text, an image with
    alt text, or a component (which may supply the name)."""
    if re.search(r'<[A-Z]', inner):
        return True
    if re.search(r'<img\b[^>]*\balt\s*=\s*["\'{][^"\'}\s]', inner):
        return True
    return re.search(r'[A-Za-z0-9]', re.sub(r'<[^<>]*>', ' ', inner)) is not None


def inside_label(text, index):
    """True when the offset sits inside an open <label> element."""
    return text.rfind('<label', 0, index) > text.rfind('</label', 0, index)


def has_label_for(text, ident):
    """True when the file holds a label whose for or htmlFor equals the id."""
    return re.search(rf'(?:\bfor|\bhtmlFor)\s*=\s*["\']{re.escape(ident)}["\']', text) is not None


def where(path, site, text, index):
    """Returns `relative/path:line` for an offset in the file."""
    return f'{path.relative_to(site)}:{text.count(chr(10), 0, index) + 1}'


def check_control(tag, spread, place):
    """Findings for a button, link, input, select or textarea: name, href and label."""
    found = []
    name = tag.name
    named_by_attr = has_attr(tag, 'aria-label', 'aria-labelledby', 'title')
    if name == 'a' and not has_attr(tag, 'href') and not spread and not has_attr(tag, 'tabindex'):
        found.append(Finding('link-href', '2.1.1 A', place, '<a> has no href, so the keyboard '
                             'cannot reach it'))
    elif name == 'a' and attr_value(tag, 'href') in ('#', ''):
        found.append(Finding('link-href', '2.1.1 A', place, '<a> has an empty or `#` href'))
    if name in ('button', 'a') and not spread and not named_by_attr:
        if (name == 'button' or has_attr(tag, 'href')) and not inner_has_name(tag.inner):
            found.append(Finding('control-name', '4.1.2 A', place,
                                 f'<{name}> has no text, aria-label or title'))
    return found


def check_input(tag, text, spread, place):
    """Findings for an input, select or textarea: label and autocomplete."""
    found = []
    kind = (attr_value(tag, 'type') or 'text').lower()
    if spread or kind in ('hidden', 'submit', 'button', 'reset', 'image'):
        return found
    if attr_value(tag, 'aria-hidden') == 'true':
        return found
    if not has_attr(tag, 'aria-label', 'aria-labelledby', 'title'):
        ident = attr_value(tag, 'id')
        if ident is None and not inside_label(text, tag.start):
            found.append(Finding('input-label', '3.3.2 A', place,
                                 f'<{tag.name}> has no id, aria-label or wrapping <label>'))
        elif ident and not is_dynamic(ident) and not has_label_for(text, ident):
            found.append(Finding('input-label', '3.3.2 A', place,
                                 f'no label for="{ident}" in this file'))
    field_name = attr_value(tag, 'name')
    choice = kind in ('radio', 'checkbox', 'range', 'file')
    personal = not choice and (kind in ('email', 'tel', 'password')
                               or is_dynamic(field_name)
                               or (field_name and PERSONAL_RE.search(field_name)))
    if tag.name == 'input' and personal and not has_attr(tag, 'autocomplete'):
        found.append(Finding('input-autocomplete', '1.3.5 AA', place,
                             'input collects personal data and sets no autocomplete'))
    return found


def check_media(tag, place):
    """Findings for video, audio, marquee and blink."""
    found = []
    if tag.name in ('marquee', 'blink'):
        found.append(Finding('moving-element', '2.2.2 A', place, f'<{tag.name}> moves or blinks'))
    if tag.name in ('video', 'audio') and has_attr(tag, 'autoplay'):
        found.append(Finding('media-autoplay', '1.4.2 A', place, f'<{tag.name}> autoplays'))
    silent = has_attr(tag, 'muted') and attr_value(tag, 'aria-hidden') == 'true'
    if tag.name == 'video' and '<track' not in tag.inner and not silent:
        found.append(Finding('media-captions', '1.2.2 A', place, '<video> has no <track>'))
    return found


def check_tag(tag, text, path, site):
    """Returns the Findings for one opening tag."""
    place = where(path, site, text, tag.start)
    spread = re.search(r'\{\s*\.\.\.', tag.attrs) is not None
    name = tag.name
    found = []
    if name == 'img' and not spread and not has_attr(tag, 'alt'):
        found.append(Finding('img-alt', '1.1.1 A', place, '<img> has no alt attribute'))
    elif name == 'svg' and not has_attr(tag, 'aria-hidden', 'role', 'aria-label',
                                        'aria-labelledby') and '<title' not in tag.inner:
        found.append(Finding('svg-name', '1.1.1 A', place,
                             'inline <svg> has no aria-hidden, role, label or <title>'))
    elif name == 'iframe' and not spread and not has_attr(tag, 'title', 'aria-label',
                                                          'aria-labelledby'):
        found.append(Finding('iframe-title', '4.1.2 A', place, '<iframe> has no title'))
    elif name in ('a', 'button'):
        found += check_control(tag, spread, place)
    elif name in ('input', 'select', 'textarea'):
        found += check_input(tag, text, spread, place)
    elif name in ('video', 'audio', 'marquee', 'blink'):
        found += check_media(tag, place)
    elif name == 'table' and '<th' not in tag.inner:
        found.append(Finding('table-header', '1.3.1 A', place, '<table> has no <th>'))
    elif name == 'html' and not has_attr(tag, 'lang'):
        found.append(Finding('html-lang', '3.1.1 A', place, '<html> has no lang'))
    elif name == 'meta' and 'viewport' in tag.attrs:
        content = attr_value(tag, 'content') or ''
        if re.search(r'user-scalable\s*=\s*(no|0)\b|maximum-scale\s*=\s*1(\.0)?\s*(,|$)', content,
                     re.I):
            found.append(Finding('viewport-zoom', '1.4.4 AA', place,
                                 f'viewport blocks zoom: {content}'))
    if name in ('div', 'span', 'li', 'p', 'img', 'svg', 'section') and CLICK_RE.search(
            tag.skeleton) and not spread:
        has = (('role', has_attr(tag, 'role')), ('tabindex', has_attr(tag, 'tabindex')))
        missing = [word for word, present in has if not present]
        if missing:
            found.append(Finding('click-handler', '2.1.1 A', place,
                                 f'<{name}> has a click handler and no {" or ".join(missing)}'))
    value = attr_value(tag, 'tabindex')
    number = re.fullmatch(r'\{?\s*(\d+)\s*\}?', value or '')
    if number and int(number.group(1)) > 0:
        found.append(Finding('tabindex-positive', '2.4.3 A', place,
                             f'tabindex {number.group(1)} overrides the tab order'))
    return found


def scan_markup(path, site, text, signals):
    """Returns the Findings of one markup file and records the site-wide signals it holds."""
    found = []
    for tag in find_tags(text):
        found += check_tag(tag, text, path, site)
    for landmark in LANDMARKS:
        signals.landmarks[landmark] += len(re.findall(rf'<{landmark}[\s>]', text))
    if re.search(r'href\s*=\s*["\']#(main|content|skip)|skip[- ]to|skip-link|skip_link', text,
                 re.I):
        signals.skip_link = True
    if '<html' in text and '<title' not in text:
        found.append(Finding('doc-title', '2.4.2 A', where(path, site, text, text.find('<html')),
                             '<html> document has no <title>'))
    forms = re.findall(r'<form\b[^>]*>', text)
    native = bool(forms) and all(re.search(r'\baction\s*=', f) and 'onSubmit' not in f for f in forms)
    if forms and not native and not re.search(
            r'aria-live|role\s*=\s*["\'](status|alert)|aria-invalid', text):
        found.append(Finding('form-status', '4.1.3 AA', where(path, site, text, text.find('<form')),
                             'form file has no aria-live, role=status/alert or aria-invalid'))
    return found


def scan_script(path, site, text, signals):
    """Returns the Findings of one script (or script-bearing) file and records tab-role signals."""
    found = []
    code = strip_comments(text, True)
    smooth = re.search(r'behavior\s*:\s*[\'"]smooth[\'"]', code)
    if smooth and 'prefers-reduced-motion' not in code:
        found.append(Finding('smooth-scroll', 'guide 10.4', where(path, site, code, smooth.start()),
                             'smooth scrolling in a file that never reads prefers-reduced-motion'))
    for match in re.finditer(r'requestAnimationFrame|setInterval', code):
        found.append(Finding('timed-motion', '2.2.2 A', where(path, site, code, match.start()),
                             f'{match.group(0)}: confirm moving content over 5 s can be paused'))
        break
    pointer = re.search(r'mousemove|pointermove|touchmove|mousedown', code)
    if pointer and not re.search(r'keydown|keyup|keypress|onKeyDown', code):
        found.append(Finding('pointer-only', '2.1.1 A', where(path, site, code, pointer.start()),
                             f'{pointer.group(0)} handler and no key handler in this file'))
    drag = re.search(r'draggable|dragstart|onDrag|ondrag', code)
    if drag:
        found.append(Finding('drag-handler', '2.5.7 AA', where(path, site, code, drag.start()),
                             f'{drag.group(0)}: confirm a single-pointer alternative exists'))
    if re.search(r'role\s*[=:]\s*[{]?[\'"]tab[\'"]', code):
        signals.tab_roles.append(str(path.relative_to(site)))
    if re.search(r'Arrow(Left|Right|Up|Down)', code):
        signals.arrow_keys = True
    return found


def scan_style(path, site, text, signals):
    """Returns the Findings of one stylesheet and records focus, motion and fixed-bar signals."""
    found = []
    code = strip_comments(text, path.suffix == '.scss')
    if ':focus-visible' in code:
        signals.focus_visible = True
    if 'prefers-reduced-motion' in code:
        signals.reduced_motion = True
    if re.search(r'scroll-padding|scroll-margin', code):
        signals.scroll_padding = True
    for match in re.finditer(r'position\s*:\s*(fixed|sticky)', code):
        signals.fixed_bars.append(where(path, site, code, match.start()))
    for match in re.finditer(r'\boutline\s*:\s*(none|0)\b|outline-width\s*:\s*0\b|'
                             r'outline-style\s*:\s*none', code):
        selector = code[code.rfind('}', 0, match.start()) + 1:code.rfind('{', 0, match.start())]
        if ':not(:focus-visible)' in selector:
            continue
        found.append(Finding('outline-removed', '2.4.7 AA', where(path, site, code, match.start()),
                             f'{match.group(0)} in `{" ".join(selector.split())[:60]}`'))
    for match in re.finditer(r'(line-height|letter-spacing|word-spacing)\s*:[^;{}]*!important',
                             code):
        found.append(Finding('text-spacing-important', '1.4.12 AA',
                             where(path, site, code, match.start()),
                             f'{match.group(1)} is !important, so a user style sheet cannot '
                             'override it'))
    return found


def scan_content(path, site, text):
    """Returns the Findings of one Markdown file: images with empty alt text."""
    return [Finding('md-image-alt', '1.1.1 A', where(path, site, text, match.start()),
                    'Markdown image with empty alt text; confirm it is decorative')
            for match in re.finditer(r'!\[\s*\]\(', text)]


def site_findings(signals):
    """Returns (absent, present) lines for the site-wide signals."""
    absent, present = [], []
    for landmark in LANDMARKS:
        count = signals.landmarks[landmark]
        (present if count else absent).append(
            ('landmark-' + landmark, f'{count} <{landmark}> element(s) in markup files'
             if count else f'no <{landmark}> element in any markup file', '1.3.1 A'))
    checks = (
        ('skip-link', signals.skip_link, '2.4.1 A', 'a skip link', 'no skip link found'),
        ('focus-visible', signals.focus_visible, '2.4.7 AA', ':focus-visible rule exists',
         'no :focus-visible rule in any stylesheet'),
        ('reduced-motion', signals.reduced_motion, 'guide 10.2',
         'prefers-reduced-motion rule exists', 'no prefers-reduced-motion rule'),
    )
    for rule, ok, criterion, good, bad in checks:
        (present if ok else absent).append((rule, good if ok else bad, criterion))
    if signals.fixed_bars and not signals.scroll_padding:
        absent.append(('scroll-padding', f'{len(signals.fixed_bars)} fixed or sticky rule(s), '
                       f'first {signals.fixed_bars[0]}, and no scroll-padding or scroll-margin',
                       '2.4.11 AA'))
    if signals.tab_roles and not signals.arrow_keys:
        absent.append(('tab-arrow-keys', 'role="tab" in ' + ', '.join(signals.tab_roles[:3])
                       + ' and no ArrowLeft/ArrowRight handling anywhere in src', 'ARIA tabs'))
    return absent, present


def parse_args():
    """Returns the parsed arguments: the resolved site directory."""
    parser = argparse.ArgumentParser(
        description='Scan a site\'s source for WCAG 2.2 A and AA candidates. Writes nothing.')
    parser.add_argument('site', metavar='SITE_DIR', type=Path, help='the site repository')
    return parser.parse_args()


def main():
    """Scans the site and prints the report; returns 0, or stops with REFUSED when SITE_DIR has
    no src/ directory."""
    args = parse_args()
    site = args.site.expanduser().resolve()
    if not (site / 'src').is_dir():
        die(f'{site} has no src/ directory')
    signals = Signals()
    findings = []
    files = source_files(site)
    for path in files:
        suffix = path.suffix.lower()
        if suffix not in MARKUP_EXTS + SCRIPT_EXTS + STYLE_EXTS + CONTENT_EXTS:
            continue
        text = path.read_text(encoding='utf-8', errors='replace')
        signals.files += 1
        if suffix in MARKUP_EXTS:
            findings += scan_markup(path, site, strip_comments(text, False), signals)
        if suffix in SCRIPT_EXTS:
            findings += scan_script(path, site, text, signals)
        if suffix in STYLE_EXTS:
            findings += scan_style(path, site, text, signals)
        if suffix in CONTENT_EXTS:
            findings += scan_content(path, site, text)
    absent, present = site_findings(signals)
    print(f'SITE\t{site.name}\t{signals.files} files')
    for item in findings:
        print(f'FINDING\t{item.rule}\t{item.criterion}\t{item.where}\t{item.detail[:DETAIL_MAX]}')
    for rule, detail, criterion in absent:
        print(f'ABSENT\t{rule}\t{criterion}\t{detail[:DETAIL_MAX]}')
    for rule, detail, _ in present:
        print(f'PRESENT\t{rule}\t{detail[:DETAIL_MAX]}')
    counts = {}
    for item in findings:
        counts[item.rule] = counts.get(item.rule, 0) + 1
    for rule in sorted(counts):
        print(f'SUMMARY\t{rule}\t{counts[rule]}')
    return 0


if __name__ == '__main__':
    sys.exit(main())
