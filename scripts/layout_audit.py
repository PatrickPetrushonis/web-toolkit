#!/usr/bin/env python3
"""Compare the layout and type a site renders before and after migration.

usage: layout_audit.py OLD_TREE NEW_TREE [PROFILE] [--tolerance PX] [--report FILE]
                       [--chrome PATH] [--no-sandbox] [--extra-widths N,N] [--facts]
                       [--probe SELECTOR] [--no-crawl]

OLD_TREE and NEW_TREE are project directories that each hold a built `dist/`
(the trees `color_audit.sh` builds under logs/color_audit/<site>/old and /new).
Each `dist/` is served from a local static server on its own port, at the base
path its `index.html` loads assets from, with the single-page fallback of a
client-routed site. Every route is opened at every width in a Chromium that
prefers reduced motion, and the two renderings are compared.

Compared, per route and width:
  type      computed font-family, font-size, font-weight, line-height, margins
            and paddings of every visible h1-h6, p, a, li, button and label,
            matched by where it sits (`bar` for a fixed or sticky bar at the top, else the nearest
            header, nav, main, footer or aside, else body),
            the tag and the first 40 characters of its text
  position  the x, y, width and height of those elements, within the tolerance
  #doc      scrollHeight, the space below the last text (bottomSpace), and whether the page
            scrolls sideways
  #fixed-top  whether the first text lies under a fixed or sticky bar at the top (covered),
            and where that bar ends (bottom)
  #header   the number of rows the links and buttons in `header` and in any fixed or sticky
            bar at the top of the page occupy
  #fonts    the font faces the page loaded or failed to load (family, weight, style)
  #wrap     the number of rows of each wrapping flex container

Not compared: anything that needs a scroll position or an interaction (a header
that appears on scroll, a modal, a carousel) and pixel-level rendering.

PROFILE (optional) is the site's style profile. Its section `## 0.18 Layout audit`
is a table whose first column holds a route in backticks (`/`, `/about`); with no
section the route is `/`. Its section `## 0.18 Layout audit exceptions` is a table
whose first column holds `item { property }` in backticks and whose second holds
the reason; `item { * }` covers every property of the item, and `* { property }` covers
that property of every item (`* { font-family }`). A row may end with ` @LOW-HIGH`
(`item { * } @768-1129`) to cover only those widths, inclusive. A listed difference is
reported as EXCEPTION and does not fail the audit.

Every route reachable by a link from a listed route, in either build, is audited as well (at most
40 routes); `--no-crawl` audits only the listed routes. The terminal names the routes found this way.

The widths are 375, 768, 1024 and 1280, plus each `$<name>-screen: Npx` value in the
new tree's `src/styles/utilities/_variables.scss` and one pixel less.

Exit status is 1 when a CHANGED or MISSING line is not an EXCEPTION.

The environment variable LAYOUT_AUDIT_TOLERANCE replaces --tolerance. A difference up to the
tolerance is not reported; LAYOUT_AUDIT_TOLERANCE=0 shows what the tolerance hides.
"""
import argparse
import http.server
import mimetypes
import os
import re
import sys
import threading
import urllib.parse
from pathlib import Path
from typing import NamedTuple

if sys.version_info < (3, 10):
    sys.exit(f"ERROR: Python 3.10+ required (current: {sys.version.split()[0]})")

BASE_WIDTHS = (375, 768, 1024, 1280)
HEIGHT = 900
TOLERANCE = 2
PER_PAGE_LINES = 15
CRAWL_LIMIT = 40
LINKS_JS = '() => [...document.querySelectorAll("a[href]")].map(a => a.href)'
ROUTES_HEADING = '## 0.18 Layout audit'
EXCEPTIONS_HEADING = '## 0.18 Layout audit exceptions'
TYPE_PROPS = (
    'font-family', 'font-size', 'font-weight', 'line-height',
    'margin-top', 'margin-right', 'margin-bottom', 'margin-left',
    'padding-top', 'padding-right', 'padding-bottom', 'padding-left',
    'letter-spacing', 'word-spacing', 'text-transform', 'text-align', 'font-style',
)

# Runs in the page. Returns the measurements compare_page() reads. Rows are
# clusters of tops: a top starts a new row when it is more than 8px below the
# first top of the current cluster.
MEASURE_JS = r"""
() => {
  const TYPE = %TYPE%;
  const norm = (s) => s.replace(/\s+/g, ' ').trim();
  const round = (n) => Math.round(n);
  const visible = (el) => {
    const r = el.getBoundingClientRect();
    if (r.width <= 0 || r.height <= 0) return false;
    const cs = getComputedStyle(el);
    return cs.visibility !== 'hidden' && cs.display !== 'none' && Number(cs.opacity) > 0;
  };
  const pinned = (cs) => cs.position === 'fixed' || cs.position === 'sticky';
  const inPinned = (el) => {
    for (let n = el; n && n !== document.documentElement; n = n.parentElement) {
      if (pinned(getComputedStyle(n))) return true;
    }
    return false;
  };
  const rows = (tops) => {
    const sorted = tops.slice().sort((a, b) => a - b);
    let count = 0;
    let start = null;
    for (const t of sorted) {
      if (start === null || t - start > 8) { count += 1; start = t; }
    }
    return count;
  };
  const describe = (el) => {
    const classes = Array.from(el.classList).join('.');
    return el.tagName.toLowerCase() + (classes ? '.' + classes : '');
  };

  const topBars = new Set();
  for (const el of document.querySelectorAll('body *')) {
    if (!pinned(getComputedStyle(el)) || !visible(el)) continue;
    if (Math.abs(el.getBoundingClientRect().top) <= 1) topBars.add(el);
  }
  const inTopBar = (el) => {
    for (let n = el; n; n = n.parentElement) if (topBars.has(n)) return true;
    return false;
  };

  const seen = {};
  const text = [];
  for (const el of document.querySelectorAll('h1,h2,h3,h4,h5,h6,p,a,li,button,label')) {
    if (!visible(el)) continue;
    const t = norm(el.textContent).slice(0, 40);
    if (!t) continue;
    const landmark = el.closest('header,nav,footer,aside,main');
    const where = inTopBar(el) ? 'bar' : (landmark ? landmark.tagName.toLowerCase() : 'body');
    const base = where + ' ' + el.tagName.toLowerCase() + ' "' + t + '"';
    seen[base] = (seen[base] || 0) + 1;
    const key = seen[base] > 1 ? base + ' #' + seen[base] : base;
    const r = el.getBoundingClientRect();
    const cs = getComputedStyle(el);
    const style = {};
    for (const p of TYPE) style[p] = cs.getPropertyValue(p);
    text.push({
      key,
      style,
      box: { x: round(r.left + scrollX), y: round(r.top + scrollY), w: round(r.width), h: round(r.height) },
      pinned: inPinned(el),
    });
  }

  let pinnedBottom = 0;
  for (const el of document.querySelectorAll('body *')) {
    if (!pinned(getComputedStyle(el)) || !visible(el)) continue;
    const r = el.getBoundingClientRect();
    if (Math.abs(r.top) <= 1) pinnedBottom = Math.max(pinnedBottom, round(r.bottom));
  }
  const free = text.filter((t) => !t.pinned).map((t) => t.box.y);
  const firstTop = free.length ? Math.min(...free) : null;

  const headerTops = [];
  const headerEls = new Set(document.querySelectorAll(
    'header a, header button, [role="banner"] a, [role="banner"] button'));
  for (const bar of topBars) for (const el of bar.querySelectorAll('a, button')) headerEls.add(el);
  for (const el of headerEls) {
    if (visible(el)) headerTops.push(el.getBoundingClientRect().top + scrollY);
  }

  const wrapSeen = {};
  const wraps = [];
  for (const el of document.querySelectorAll('body *')) {
    const cs = getComputedStyle(el);
    if (!/flex/.test(cs.display) || cs.flexWrap === 'nowrap') continue;
    const kids = Array.from(el.children).filter(visible);
    if (kids.length < 2) continue;
    const base = describe(el);
    wrapSeen[base] = (wrapSeen[base] || 0) + 1;
    const key = wrapSeen[base] > 1 ? base + ' #' + wrapSeen[base] : base;
    wraps.push({ key, rows: rows(kids.map((k) => k.getBoundingClientRect().top + scrollY)) });
  }

  const root = document.documentElement;
  return {
    doc: {
      scrollHeight: root.scrollHeight,
      scrollWidth: root.scrollWidth,
      overflowX: root.scrollWidth > window.innerWidth,
      lastBottom: text.length ? Math.max(...text.map((t) => t.box.y + t.box.h)) : 0,
    },
    fixed: { pinnedBottom, firstTop, covered: firstTop !== null && firstTop < pinnedBottom },
    headerRows: rows(headerTops),
    fonts: Array.from(document.fonts).filter((f) => f.status === 'loaded' || f.status === 'error')
      .map((f) => f.family.replace(/["']/g, '') + ' ' + f.weight + ' ' + f.style +
        (f.status === 'error' ? ' (failed to load)' : '')).sort(),
    wraps,
    text: text.map((t) => ({ key: t.key, style: t.style, box: t.box })),
  };
}
""".replace('%TYPE%', repr(list(TYPE_PROPS)))


PROBE_JS = r"""
(sels) => sels.map((sel) => {
  if (sel.startsWith('--')) {
    return { sel, values: { value: getComputedStyle(document.documentElement).getPropertyValue(sel).trim() || 'unset' } };
  }
  const el = document.querySelector(sel);
  if (!el) return { sel, values: { found: 'no' } };
  const cs = getComputedStyle(el);
  const r = el.getBoundingClientRect();
  const values = {};
  for (const p of ['position', 'box-sizing', 'width', 'padding-top', 'padding-bottom', 'padding-left',
                   'padding-right', 'margin-top', 'margin-bottom', 'margin-left', 'margin-right']) {
    values[p] = cs.getPropertyValue(p);
  }
  values.top = Math.round(r.top + scrollY);
  values.height = Math.round(r.height);
  return { sel, values };
});
"""


class Finding(NamedTuple):
    """kind is CHANGED, MISSING, ADDED or EXCEPTION; where is `route@width`."""
    kind: str
    where: str
    item: str
    prop: str
    old: str
    new: str

    # Returns the report line: kind, location, item, property, old value and new value.
    def line(self) -> str:
        return f'{self.kind:<9} {self.where}  {self.item} {{ {self.prop} }}  {self.old} -> {self.new}'


def section_rows(lines: list[str], heading: str) -> list[tuple[str, str]]:
    """Rows of the table under `heading`: (first column without backticks, second column)."""
    out = []
    inside = False
    for line in lines:
        stripped = line.strip()
        if stripped.startswith('## '):
            inside = stripped == heading
            continue
        if inside and stripped.startswith('|'):
            cells = [c.replace('\\|', '|').strip() for c in re.split(r'(?<!\\)\|', stripped.strip('|'))]
            if cells[0].startswith('`') and cells[0].endswith('`'):
                out.append((cells[0].strip('`'), cells[1] if len(cells) > 1 else ''))
    return out


def load_profile(path: Path | None) -> tuple[list[str], dict[tuple[str, str], list[tuple[int, int]]]]:
    """Return (routes, exceptions). A missing file or section gives route `/` and none.

    exceptions maps (item, property) to the width ranges it covers; a row without `@LOW-HIGH` covers every width.
    """
    if path is None or not path.is_file():
        return ['/'], {}
    lines = path.read_text(encoding='utf-8').splitlines()
    routes = [r for r, _ in section_rows(lines, ROUTES_HEADING) if r.startswith('/')] or ['/']
    exceptions = {}
    for selector, _reason in section_rows(lines, EXCEPTIONS_HEADING):
        match = re.match(r'^(.*) \{ (.*) \}(?: @(\d+)-(\d+))?$', selector)
        if match:
            low, high = (int(match.group(3)), int(match.group(4))) if match.group(3) else (0, 10 ** 6)
            exceptions.setdefault((match.group(1), match.group(2)), []).append((low, high))
    return routes, exceptions


def read_widths(variables: Path) -> list[int]:
    """The base widths plus each `$<name>-screen` value in `variables` and one less."""
    widths = set(BASE_WIDTHS)
    if variables.is_file():
        for match in re.finditer(r'^\$[a-z-]+-screen:\s*(\d+)px', variables.read_text(encoding='utf-8'), re.M):
            value = int(match.group(1))
            widths.update((value, value - 1))
    return sorted(w for w in widths if w > 0)


def asset_base(dist: Path) -> str:
    """The path prefix `dist/index.html` loads its assets from, `/` when it cannot tell."""
    index = dist / 'index.html'
    if not index.is_file():
        return '/'
    match = re.search(r'(?:src|href)="([^"]*?)assets/', index.read_text(encoding='utf-8'))
    if not match or match.group(1).startswith(('http:', 'https:', '//')):
        return '/'
    prefix = match.group(1)
    if prefix.startswith('.'):
        return '/'
    return prefix if prefix.startswith('/') else '/' + prefix


class Server:
    """Serves `dist` at `base` on a free local port, with the single-page fallback."""

    def __init__(self, dist: Path, base: str):
        """Starts serving DIST at BASE on a free local port, in a background thread."""
        root = dist.resolve()
        prefix = base if base.endswith('/') else base + '/'

        class Handler(http.server.BaseHTTPRequestHandler):
            # Silences the request log.
            def log_message(self, *_args):
                pass

            def do_GET(self):
                """Serves the file under BASE, else the single-page fallback; a path outside BASE gets a
                404."""
                path = urllib.parse.unquote(urllib.parse.urlsplit(self.path).path)
                if not path.startswith(prefix):
                    self.send_error(404)
                    return
                target = (root / path[len(prefix):]).resolve()
                if root not in target.parents and target != root:
                    self.send_error(403)
                    return
                if target.is_dir():
                    target = target / 'index.html'
                if not target.is_file():
                    target = root / 'index.html'
                data = target.read_bytes()
                self.send_response(200)
                self.send_header('Content-Type', mimetypes.guess_type(target.name)[0] or 'application/octet-stream')
                self.send_header('Content-Length', str(len(data)))
                self.end_headers()
                self.wfile.write(data)

        self.base = prefix
        self.httpd = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Handler)
        self.thread = threading.Thread(target=self.httpd.serve_forever, daemon=True)
        self.thread.start()

    # Returns the local URL of ROUTE.
    def url(self, route: str) -> str:
        return f'http://127.0.0.1:{self.httpd.server_address[1]}{self.base}{route.lstrip("/")}'

    def route(self, href: str) -> str | None:
        """The route a link on a page served here points to, or None for an outside link or a file."""
        parts = urllib.parse.urlsplit(href)
        if parts.netloc != f'127.0.0.1:{self.httpd.server_address[1]}':
            return None
        path = urllib.parse.unquote(parts.path)
        if not path.startswith(self.base):
            return None
        rest = path[len(self.base):].strip('/')
        if rest and '.' in rest.rsplit('/', 1)[-1] and not rest.endswith('.html'):
            return None
        return '/' + rest

    # Stops the server.
    def close(self) -> None:
        self.httpd.shutdown()
        self.httpd.server_close()


def settle(page) -> None:
    """Wait for fonts, then until the count of text elements is the same on two polls 100ms apart."""
    page.evaluate('document.fonts.ready.then(() => true)')
    last = -1
    for _ in range(50):
        count = page.evaluate('document.querySelectorAll("h1,h2,h3,h4,h5,h6,p,a,li,button,label").length')
        if count and count == last:
            return
        last = count
        page.wait_for_timeout(100)


def measure(browser, url: str, width: int, probes: list[str] | None = None) -> dict:
    """Open `url` at `width` and return the MEASURE_JS result, with PROBE_JS results under `probe`."""
    context = browser.new_context(
        viewport={'width': width, 'height': HEIGHT}, reduced_motion='reduce', device_scale_factor=1)
    try:
        page = context.new_page()
        page.goto(url, wait_until='load', timeout=30000)
        settle(page)
        data = page.evaluate(MEASURE_JS)
        if probes:
            data['probe'] = page.evaluate(PROBE_JS, probes)
        return data
    finally:
        context.close()


def discover(browser, servers: list, routes: list[str]) -> list[str]:
    """`routes` plus every route reachable by links from them in either build (at most CRAWL_LIMIT)."""
    found = list(routes)
    seen = set(routes)
    queue = list(routes)
    while queue:
        route = queue.pop(0)
        for server in servers:
            context = browser.new_context(viewport={'width': 1280, 'height': HEIGHT}, reduced_motion='reduce')
            try:
                page = context.new_page()
                page.goto(server.url(route), wait_until='load', timeout=30000)
                settle(page)
                hrefs = page.evaluate(LINKS_JS)
            finally:
                context.close()
            for href in hrefs:
                target = server.route(href)
                if target is not None and target not in seen and len(found) < CRAWL_LIMIT:
                    seen.add(target)
                    found.append(target)
                    queue.append(target)
    return found


def compare_page(old: dict, new: dict, where: str, tol: int) -> list[Finding]:
    """Findings (kind CHANGED, MISSING or ADDED) for one route at one width."""
    found = []
    old_text = {t['key']: t for t in old['text']}
    new_text = {t['key']: t for t in new['text']}
    # Elements are visited top to bottom. An element's y is reported only when it moved by a
    # different amount than the element before it, so a change that pushes the rest of the
    # page down is reported once, at the element where it starts. Elements in a fixed bar sit
    # outside the page flow: each is compared on its own and does not set the shift.
    shift = 0
    for key, o in sorted(old_text.items(), key=lambda kv: (kv[1]['box']['y'], kv[1]['box']['x'])):
        n = new_text.get(key)
        if n is None:
            found.append(Finding('MISSING', where, key, '*', 'present', 'absent'))
            continue
        for prop in TYPE_PROPS:
            if o['style'][prop] != n['style'][prop]:
                found.append(Finding('CHANGED', where, key, prop, o['style'][prop], n['style'][prop]))
        moved = [f'{c} {o["box"][c]}->{n["box"][c]}' for c in ('x', 'w', 'h')
                 if abs(o['box'][c] - n['box'][c]) > tol]
        dy = n['box']['y'] - o['box']['y']
        in_bar = key.startswith('bar ')
        if abs(dy - (0 if in_bar else shift)) > tol:
            moved.append(f'y {o["box"]["y"]}->{n["box"]["y"]}')
            if not in_bar:
                shift = dy
        if moved:
            found.append(Finding('CHANGED', where, key, 'box', '', ', '.join(moved)))
    for key in new_text:
        if key not in old_text:
            found.append(Finding('ADDED', where, key, '*', 'absent', 'present'))

    if abs(old['doc']['scrollHeight'] - new['doc']['scrollHeight']) > tol:
        found.append(Finding('CHANGED', where, '#doc', 'scrollHeight',
                             str(old['doc']['scrollHeight']), str(new['doc']['scrollHeight'])))
    old_space = old['doc']['scrollHeight'] - old['doc']['lastBottom']
    new_space = new['doc']['scrollHeight'] - new['doc']['lastBottom']
    # A page shorter than the viewport reports the viewport height, so the space is meaningful
    # only when both pages scroll.
    scrolls = min(old['doc']['scrollHeight'], new['doc']['scrollHeight']) > HEIGHT
    if scrolls and abs(old_space - new_space) > tol:
        found.append(Finding('CHANGED', where, '#doc', 'bottomSpace', str(old_space), str(new_space)))
    if old['doc']['overflowX'] != new['doc']['overflowX']:
        found.append(Finding('CHANGED', where, '#doc', 'overflowX',
                             str(old['doc']['overflowX']), str(new['doc']['overflowX'])))
    if old['fixed']['covered'] != new['fixed']['covered']:
        o, n = old['fixed'], new['fixed']
        found.append(Finding(
            'CHANGED', where, '#fixed-top', 'covered', str(o['covered']),
            f"{n['covered']} (first text at {n['firstTop']}, bar bottom at {n['pinnedBottom']})"))
    if abs(old['fixed']['pinnedBottom'] - new['fixed']['pinnedBottom']) > tol:
        found.append(Finding('CHANGED', where, '#fixed-top', 'bottom',
                             str(old['fixed']['pinnedBottom']), str(new['fixed']['pinnedBottom'])))
    if old['headerRows'] != new['headerRows']:
        found.append(Finding('CHANGED', where, '#header', 'rows', str(old['headerRows']), str(new['headerRows'])))
    if old['fonts'] != new['fonts']:
        found.append(Finding('CHANGED', where, '#fonts', 'loaded', '; '.join(old['fonts']) or 'none',
                             '; '.join(new['fonts']) or 'none'))
    old_wraps = {w['key']: w['rows'] for w in old['wraps']}
    for w in new['wraps']:
        if w['key'] in old_wraps and old_wraps[w['key']] != w['rows']:
            found.append(Finding('CHANGED', where, '#wrap ' + w['key'], 'rows',
                                 str(old_wraps[w['key']]), str(w['rows'])))
    return found


def apply_exceptions(found: list[Finding], exceptions: dict[tuple[str, str], list[tuple[int, int]]]) -> list[Finding]:
    """Reclassify a CHANGED or MISSING finding that `exceptions` covers, at its width, as EXCEPTION."""
    out = []
    for f in found:
        width = int(f.where.rsplit('@', 1)[1])
        ranges = (exceptions.get((f.item, f.prop), []) + exceptions.get((f.item, '*'), [])
                  + exceptions.get(('*', f.prop), []))
        listed = any(low <= width <= high for low, high in ranges)
        out.append(f._replace(kind='EXCEPTION') if f.kind in ('CHANGED', 'MISSING') and listed else f)
    return out


def audit(old_tree: Path, new_tree: Path, routes: list[str], widths: list[int],
          exceptions: dict[tuple[str, str], list[tuple[int, int]]], tol: int, launch: dict,
          facts: list | None = None, probes: list[str] | None = None, crawl: bool = False) -> list[Finding]:
    """Render both builds at every route and width and return every finding.

    When `facts` is a list, each (where, old, new) measurement pair is appended to it. `probes`
    are CSS selectors (or `--custom-property` names) whose computed values are read into each
    measurement under `probe`. With `crawl`, `routes` is extended in place with every route the
    links of the listed routes reach in either build.
    """
    from playwright.sync_api import sync_playwright

    servers = [Server(tree / 'dist', asset_base(tree / 'dist')) for tree in (old_tree, new_tree)]
    found: list[Finding] = []
    try:
        with sync_playwright() as p:
            browser = p.chromium.launch(**launch)
            try:
                if crawl:
                    routes[:] = discover(browser, servers, routes)
                for width in widths:
                    for route in routes:
                        old = measure(browser, servers[0].url(route), width, probes)
                        new = measure(browser, servers[1].url(route), width, probes)
                        found += compare_page(old, new, f'{route}@{width}', tol)
                        if facts is not None:
                            facts.append((f'{route}@{width}', old, new))
            finally:
                browser.close()
    finally:
        for server in servers:
            server.close()
    return apply_exceptions(found, exceptions)


def fact_line(side: str, where: str, page: dict) -> str:
    """One line of the measurements the invariants read, for `--facts`."""
    f, d = page['fixed'], page['doc']
    return (f'FACTS     {where}  {side}  bar bottom {f["pinnedBottom"]}, first text {f["firstTop"]}, '
            f'covered {f["covered"]}, header rows {page["headerRows"]}, scrollHeight {d["scrollHeight"]}, '
            f'last text bottom {d["lastBottom"]}')


def probe_lines(side: str, where: str, page: dict) -> list[str]:
    """One line per probed selector, for `--probe`."""
    return [f'PROBE     {where}  {side}  {p["sel"]}  ' + ', '.join(f'{k} {v}' for k, v in p['values'].items())
            for p in page.get('probe', [])]


def render(found: list[Finding], widths: list[int], routes: list[str],
           discovered: list[str] | None = None) -> tuple[str, str]:
    """Return (terminal text, full report). The terminal text caps each page at PER_PAGE_LINES lines."""
    shown = [f for f in found if f.kind != 'ADDED']
    listed = [f for f in shown if f.kind != 'EXCEPTION']
    counts = {k: sum(1 for f in found if f.kind == k) for k in ('CHANGED', 'MISSING', 'ADDED', 'EXCEPTION')}
    head = [f'widths: {", ".join(str(w) for w in widths)}', f'routes: {", ".join(routes)}']
    if discovered:
        head.append(f'found by following links, not in the profile: {", ".join(discovered)}')
    full = head + [f.line() for f in shown]
    short = list(head)
    per_page: dict[str, int] = {}
    for f in listed:
        per_page[f.where] = per_page.get(f.where, 0) + 1
        if per_page[f.where] <= PER_PAGE_LINES:
            short.append(f.line())
        elif per_page[f.where] == PER_PAGE_LINES + 1:
            short.append(f'          {f.where}  more lines in the report')
    tail = [f'exceptions are listed in the report only', f'changed {counts["CHANGED"]}, missing {counts["MISSING"]}, '
            f'added {counts["ADDED"]} (not listed), exceptions {counts["EXCEPTION"]}']
    return '\n'.join(short + tail), '\n'.join(full + tail) + '\n'


def main(argv: list[str]) -> int:
    """Parses ARGV and runs the audit; returns 0 when no unlisted difference remains and 1 on a
    difference or a missing precondition."""
    parser = argparse.ArgumentParser(description='Layout and type audit (see the module docstring).')
    parser.add_argument('old_tree', type=Path)
    parser.add_argument('new_tree', type=Path)
    parser.add_argument('profile', type=Path, nargs='?')
    parser.add_argument('-t', '--tolerance', type=int, default=TOLERANCE)
    parser.add_argument('-r', '--report', type=Path)
    parser.add_argument('-c', '--chrome', help='path to a Chrome or Chromium binary; default is the one Playwright installed')
    parser.add_argument('-S', '--no-sandbox', action='store_true')
    parser.add_argument('-p', '--probe', action='append', default=[], metavar='SELECTOR',
                        help='print computed padding, margin, position, top and height of the first match '
                             '(or the value of a --custom-property on the root); repeatable')
    parser.add_argument('-C', '--no-crawl', action='store_true', help='audit only the routes the profile lists')
    parser.add_argument('-F', '--facts', action='store_true', help='print the measurements the invariants read')
    parser.add_argument('-w', '--extra-widths', default='', help='comma-separated widths added to the list')
    args = parser.parse_args(argv)
    if 'LAYOUT_AUDIT_TOLERANCE' in os.environ:
        args.tolerance = int(os.environ['LAYOUT_AUDIT_TOLERANCE'])

    for tree in (args.old_tree, args.new_tree):
        if not (tree / 'dist' / 'index.html').is_file():
            print(f'ABORT: {tree}/dist/index.html is missing; run the color audit first')
            return 1
    try:
        import playwright  # noqa: F401
    except ImportError:
        print('ABORT: the playwright package is not importable by this interpreter')
        return 1

    routes, exceptions = load_profile(args.profile)
    listed = list(routes)
    widths = read_widths(args.new_tree / 'src' / 'styles' / 'utilities' / '_variables.scss')
    widths = sorted(set(widths) | {int(w) for w in args.extra_widths.split(',') if w.strip()})
    launch: dict = {}
    if args.chrome:
        launch['executable_path'] = args.chrome
    if args.no_sandbox:
        launch['args'] = ['--no-sandbox']
    if os.environ.get('LAYOUT_AUDIT_PROBE'):
        args.probe += [s.strip() for s in os.environ['LAYOUT_AUDIT_PROBE'].split(';') if s.strip()]
    facts: list | None = [] if (args.facts or args.probe) else None
    found = audit(args.old_tree, args.new_tree, routes, widths, exceptions, args.tolerance, launch, facts,
                  args.probe, crawl=not args.no_crawl)
    terminal, full = render(found, widths, routes, [r for r in routes if r not in listed])
    if facts:
        lines = []
        for where, old, new in facts:
            for side, page in (('old', old), ('new', new)):
                if args.facts:
                    lines.append(fact_line(side, where, page))
                lines += probe_lines(side, where, page)
        terminal += '\n' + '\n'.join(lines)
        full += '\n'.join(lines) + '\n'
    print(terminal)
    report = args.report or args.new_tree.parent / 'layout_report.txt'
    report.write_text(full, encoding='utf-8')
    print(f'report: {report}')
    return 1 if any(f.kind in ('CHANGED', 'MISSING') for f in found) else 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
