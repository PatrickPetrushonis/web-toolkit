#!/usr/bin/env python3
# Renders a built site in headless Chromium and audits it against WCAG 2.2 Level A and AA: the
# axe-core rule set for the A and AA tags, plus the checks axe does not make (keyboard order and
# focus visibility, focus hidden behind a fixed bar, reflow at 320 px, control sizes). Prints one
# tab-separated line per result and writes nothing to the site.
#
#   a11y_axe.py -d DIST -a AXE_JS [-p PROFILE] [-r ROUTES] [-e EXECUTABLE]
#
#   -d DIST        the built site (a directory holding index.html)
#   -a AXE_JS      the axe-core script (axe.min.js)
#   -p PROFILE     a style profile; its `## 0.18 Layout audit` table lists the routes to open
#   -r ROUTES      comma-separated routes, used in place of the profile's (default `/`)
#   -e EXECUTABLE  a Chromium or Chrome binary, used in place of the one Playwright installed
#
# DIST is served from 127.0.0.1 on a free port; a path with no file and no extension answers with
# index.html, the way a single-page site is served. Each route opens at 1280 and 375 px wide in
# the light and dark color schemes with reduced motion, then at 320 px wide for reflow.
#
# Output lines (fields separated by a tab):
#   ROUTE     <route> <status>                     a route that did not return 200
#   AXE       <route> <width> <scheme> <impact> <rule> <criteria> <nodes> <first selector>
#   AXE-REVIEW <route> <width> <scheme> <rule> <criteria> <nodes>      axe could not decide
#   KEYS      <route> <width> <stops> <first stops joined by " > ">
#   KEY-OBSCURED / KEY-NO-INDICATOR / KEY-HIDDEN / KEY-TRAP  <route> <width> <element> <detail>
#   KEY-IFRAME <route> <width> <element> <detail>   focus entered a frame; not followed
#   NODE      <AXE|AXE-REVIEW> <route> <width> <scheme> <rule> <selector> <axe data> <html>
#   REFLOW    <route> <scroll width> <client width> <elements past the edge>
#   TARGET-24 / TARGET-38  <route> <width> <count> <first controls with their size>
#   ASSET-FAIL <route> <width> <scheme> <count> <first URL>   a failed request: the scan is suspect
#   CONTRAST  <route> <width> <scheme> <fg> <bg> <ratio> <nodes> <first selector> <EXCEPTION|FAIL>
#             each text and background pair of a color-contrast violation, printed once; EXCEPTION is a
#             pair in the profile's table after its `**3.5.2**` paragraph (`| #fg | #bg | reason |`),
#             which is not counted as a violation
#   TOTAL     <pages> <violations> <needs review>
#
# Known limits: axe reads the page as rendered, so a menu that is closed, a dialog that is not open
# and a state behind a click are not audited; content inside iframes is not audited; the keyboard
# pass opens no menu. A focus indicator drawn as a background or border change is reported as
# KEY-NO-INDICATOR and needs a look. The 24 px list does not apply the spacing exception.
import sys

if sys.version_info < (3, 9):
    sys.exit(f'ERROR: Python 3.9+ required (current: {sys.version.split()[0]})')

import argparse
import os
import re
import threading
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import NamedTuple
from urllib.parse import urlsplit

try:
    from playwright.sync_api import Error as PlaywrightError
    from playwright.sync_api import TimeoutError as PlaywrightTimeout
    from playwright.sync_api import sync_playwright
except ImportError:
    sys.exit(f'REFUSED: playwright is not importable by {sys.executable}')

TAGS = ['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa', 'wcag22aa', 'best-practice']
VIEWPORTS = ((1280, 900), (375, 812))
SCHEMES = ('light', 'dark')
REFLOW_VIEWPORT = (320, 800)
MAX_TABS = 60
SEEN_NODES = set()
SEEN_PAIRS = set()
EXCEPTIONS = []
LIST_MAX = 6

LABEL_JS = """
const label = (e) => {
  let s = e.tagName.toLowerCase();
  if (e.id) s += '#' + e.id;
  const c = (e.getAttribute('class') || '').trim().split(/\\s+/).filter(Boolean).slice(0, 2);
  if (c.length) s += '.' + c.join('.');
  return s;
};
"""

AXE_JS_RUN = """async ([tags, excepted]) => {
  const result = await axe.run(document, {
    runOnly: {type: 'tag', values: tags},
    resultTypes: ['violations', 'incomplete'],
  });
  const dataOf = (n) => (n.any && n.any[0] && n.any[0].data) || {};
  const pairKey = (n) => String(dataOf(n).fgColor).toLowerCase() + '|'
    + String(dataOf(n).bgColor).toLowerCase();
  const detail = (n) => {
    const data = dataOf(n);
    const keep = ['fgColor', 'bgColor', 'contrastRatio', 'expectedContrastRatio', 'fontSize',
      'fontWeight', 'messageKey'];
    const pairs = keep.filter((k) => data[k] !== undefined && data[k] !== null)
      .map((k) => k + '=' + data[k]);
    return {
      target: n.target.join(' '),
      data: pairs.join(' '),
      html: (n.html || '').replace(/\\s+/g, ' ').slice(0, 110),
    };
  };
  const pairs = [];
  const pick = (list, violations) => list.map((rule) => {
    let nodes = rule.nodes;
    if (violations && rule.id === 'color-contrast') {
      const groups = {};
      rule.nodes.forEach((n) => {
        const key = pairKey(n);
        if (!groups[key]) {
          groups[key] = {pair: key, ratio: dataOf(n).contrastRatio, nodes: 0,
            first: n.target.join(' '), excepted: excepted.includes(key)};
        }
        groups[key].nodes += 1;
      });
      Object.values(groups).forEach((group) => pairs.push(group));
      nodes = rule.nodes.filter((n) => !excepted.includes(pairKey(n)));
    }
    return {
      id: rule.id,
      impact: rule.impact || '',
      tags: rule.tags,
      nodes: nodes.length,
      first: nodes.length ? nodes[0].target.join(' ') : '',
      detail: nodes.slice(0, 8).map(detail),
    };
  }).filter((rule) => rule.nodes > 0);
  return {violations: pick(result.violations, true), incomplete: pick(result.incomplete, false),
    pairs};
}"""

FOCUS_JS = "() => {" + LABEL_JS + """
  const el = document.activeElement;
  if (!el || el === document.body || el === document.documentElement) return null;
  window.__a11yIds = window.__a11yIds || new WeakMap();
  window.__a11yCount = window.__a11yCount || 0;
  if (!window.__a11yIds.has(el)) window.__a11yIds.set(el, window.__a11yCount++);
  const rect = el.getBoundingClientRect();
  const style = getComputedStyle(el);
  const bars = [...document.querySelectorAll('body *')].filter((e) => {
    const s = getComputedStyle(e);
    return (s.position === 'fixed' || s.position === 'sticky') && s.display !== 'none'
      && s.visibility !== 'hidden' && !e.contains(el) && !el.contains(e);
  });
  const points = [
    [rect.left + rect.width / 2, rect.top + rect.height / 2],
    [rect.left + 2, rect.top + 2], [rect.right - 2, rect.top + 2],
    [rect.left + 2, rect.bottom - 2], [rect.right - 2, rect.bottom - 2],
  ].filter(([x, y]) => x >= 0 && y >= 0 && x < innerWidth && y < innerHeight);
  const covered = points.filter(([x, y]) => {
    const top = document.elementFromPoint(x, y);
    return top && bars.some((b) => b === top || b.contains(top));
  }).length;
  return {
    idx: window.__a11yIds.get(el),
    name: label(el),
    text: (el.getAttribute('aria-label') || el.innerText || el.getAttribute('alt') || '')
      .trim().slice(0, 30),
    hidden: rect.width === 0 || rect.height === 0 || style.opacity === '0'
      || style.visibility === 'hidden',
    indicator: (style.outlineStyle !== 'none' && parseFloat(style.outlineWidth) > 0)
      || style.boxShadow !== 'none',
    sibling: (() => {
      const next = el.nextElementSibling;
      if (!next) return false;
      const s = getComputedStyle(next);
      return (s.outlineStyle !== 'none' && parseFloat(s.outlineWidth) > 0)
        || s.boxShadow !== 'none';
    })(),
    points: points.length,
    covered,
  };
}"""

REFLOW_JS = "() => {" + LABEL_JS + """
  const doc = document.documentElement;
  const wide = [...document.querySelectorAll('body *')].filter((e) => {
    const r = e.getBoundingClientRect();
    return r.width > 0 && r.right > doc.clientWidth + 1;
  }).slice(0, 5).map(label);
  return {scroll: doc.scrollWidth, client: doc.clientWidth, wide};
}"""

TARGETS_JS = "() => {" + LABEL_JS + """
  const picked = document.querySelectorAll(
    'a[href], button, input:not([type=hidden]), select, textarea, [role=button], [role=tab],'
    + ' summary');
  return [...picked].filter((e) => {
    const r = e.getBoundingClientRect();
    const s = getComputedStyle(e);
    return r.width > 0 && r.height > 0 && s.visibility !== 'hidden'
      && !(e.tagName === 'A' && s.display === 'inline');
  }).map((e) => {
    const r = e.getBoundingClientRect();
    return {name: label(e), w: Math.round(r.width), h: Math.round(r.height)};
  }).filter((x) => x.w < 38 || x.h < 38);
}"""


class Stop(NamedTuple):
    """The element holding keyboard focus after a Tab press, as the page reports it; `idx` numbers
    each distinct element in the order focus first reaches it."""
    idx: int
    name: str
    text: str
    hidden: bool
    indicator: bool
    sibling: bool
    points: int
    covered: int


def die(message):
    """Prints `REFUSED: ` and the message to stderr and exits with status 1."""
    print('REFUSED: ' + message, file=sys.stderr)
    sys.exit(1)


def emit(*fields):
    """Prints one tab-separated result line."""
    print('\t'.join(str(item) for item in fields))


class SpaHandler(SimpleHTTPRequestHandler):
    """Serves a directory; a missing path with no extension answers with index.html."""

    def translate_path(self, path):
        """Returns the file for a URL path, or index.html for a missing extension-less path."""
        resolved = super().translate_path(path)
        if not os.path.exists(resolved) and '.' not in Path(urlsplit(path).path).name:
            return str(Path(self.directory) / 'index.html')
        return resolved

    def log_message(self, *args):
        """Keeps the request log out of the report."""


def profile_routes(profile):
    """Returns the routes in the profile's `## 0.18 Layout audit` table, in order."""
    text = profile.read_text(encoding='utf-8')
    heading = re.search(r'(?m)^## 0\.18 Layout audit\s*$', text)
    if not heading:
        return []
    rest = text[heading.end():]
    following = re.search(r'(?m)^## ', rest)
    block = rest[:following.start()] if following else rest
    seen = []
    for route in re.findall(r'(?m)^\|\s*`(/[^`]*)`', block):
        if route not in seen:
            seen.append(route)
    return seen


def profile_exceptions(profile):
    """Returns the `fg|bg` keys of the contrast pairs a profile accepts: the rows of the table after
    its `**3.5.2**` paragraph, each `| #fg | #bg | reason |`, with the colors in lowercase."""
    if not profile or not profile.is_file():
        return []
    text = profile.read_text(encoding='utf-8')
    start = re.search(r'(?m)^\*\*3\.5\.2\*\*', text)
    if not start:
        return []
    rest = text[start.end():]
    following = re.search(r'(?m)^#{2,3} ', rest)
    block = rest[:following.start()] if following else rest
    keys = []
    for fg, bg in re.findall(
            r'(?m)^\|\s*`?(#[0-9a-fA-F]{6})`?\s*\|\s*`?(#[0-9a-fA-F]{6})`?\s*\|', block):
        key = fg.lower() + '|' + bg.lower()
        if key not in keys:
            keys.append(key)
    return keys


def criteria(tags):
    """Returns the success criteria numbers in an axe tag list: `wcag143` becomes `1.4.3`."""
    found = []
    for tag in tags:
        match = re.fullmatch(r'wcag(\d)(\d)(\d{1,2})', tag)
        if match:
            found.append('.'.join(match.groups()))
    return ','.join(found) or ('best-practice' if 'best-practice' in tags else '-')


def watch_requests(page, failed):
    """Records every response of 400 or more and every failed request into `failed`."""
    page.on('response', lambda r: failed.append(r.url) if r.status >= 400 else None)
    page.on('requestfailed', lambda r: failed.append(r.url))


def run_axe(page, route, width, scheme, axe_js):
    """Runs axe on the loaded page and prints its violations and its undecided rules; returns
    (violation rules, undecided rules). A color-contrast node whose text and background colors
    are a pair the profile accepts is not a violation; each pair is printed once as CONTRAST."""
    page.add_script_tag(path=str(axe_js))
    result = page.evaluate(AXE_JS_RUN, [TAGS, EXCEPTIONS])
    for pair in result['pairs']:
        state = 'EXCEPTION' if pair['excepted'] else 'FAIL'
        key = (pair['pair'], state)
        if key in SEEN_PAIRS:
            continue
        SEEN_PAIRS.add(key)
        fg, bg = pair['pair'].split('|')
        emit('CONTRAST', route, width, scheme, fg, bg, pair['ratio'], pair['nodes'], pair['first'],
             state)
    for kind, label in (('violations', 'AXE'), ('incomplete', 'AXE-REVIEW')):
        for item in result[kind]:
            if kind == 'violations':
                emit('AXE', route, width, scheme, item['impact'], item['id'],
                     criteria(item['tags']), item['nodes'], item['first'])
            else:
                emit('AXE-REVIEW', route, width, scheme, item['id'], criteria(item['tags']),
                     item['nodes'])
            for node in item['detail']:
                key = (label, item['id'], node['target'], node['data'], scheme)
                if key in SEEN_NODES:
                    continue
                SEEN_NODES.add(key)
                emit('NODE', label, route, width, scheme, item['id'], node['target'], node['data'],
                     node['html'])
    return len(result['violations']), len(result['incomplete'])


def read_stop(page):
    """Returns the Stop for the focused element, or None when focus is on the document."""
    raw = page.evaluate(FOCUS_JS)
    return Stop(**raw) if raw else None


def run_keys(page, route, width):
    """Presses Tab through the page, prints the order and the focus problems it finds."""
    stops, repeats = [], 0
    for _ in range(MAX_TABS):
        page.keyboard.press('Tab')
        stop = read_stop(page)
        if stop is None:
            break
        if stops and stop.idx == stops[-1].idx:
            repeats += 1
            if repeats >= 2:
                if stop.name.startswith('iframe'):
                    emit('KEY-IFRAME', route, width, stop.name, 'focus entered a frame; the path '
                         'past it is not followed')
                else:
                    emit('KEY-TRAP', route, width, stop.name,
                         'focus stays on one element after Tab')
                break
            continue
        repeats = 0
        if any(stop.idx == earlier.idx for earlier in stops):
            break
        stops.append(stop)
        who = f'{stop.name} "{stop.text}"'
        if stop.name.startswith('iframe'):
            emit('KEY-IFRAME', route, width, who, 'focus entered a frame; the path past it is not '
                 'followed')
            break
        if stop.hidden:
            emit('KEY-HIDDEN', route, width, who, 'focused element has no size or is transparent; '
                 'next sibling shows an indicator: ' + ('yes' if stop.sibling else 'no'))
        elif stop.points and stop.covered == stop.points:
            emit('KEY-OBSCURED', route, width, who, 'a fixed or sticky element covers every '
                 'sampled point (2.4.11)')
        elif not stop.indicator:
            emit('KEY-NO-INDICATOR', route, width, who, 'no outline or shadow on focus')
    emit('KEYS', route, width, len(stops), ' > '.join(item.name for item in stops[:LIST_MAX * 3]))


def run_targets(page, route, width):
    """Prints the controls under 24 px and under 38 px in either dimension."""
    small = page.evaluate(TARGETS_JS)
    for limit, tag in ((24, 'TARGET-24'), (38, 'TARGET-38')):
        under = [item for item in small if item['w'] < limit or item['h'] < limit]
        if under:
            shown = '; '.join(f"{item['name']} {item['w']}x{item['h']}"
                              for item in under[:LIST_MAX])
            emit(tag, route, width, len(under), shown)


def audit_page(context, base, route, width, scheme, axe_js, extras):
    """Opens one route and audits it; returns (violations, undecided). `extras` adds the keyboard
    and control-size checks."""
    page = context.new_page()
    failed = []
    watch_requests(page, failed)
    try:
        response = page.goto(base + route, wait_until='load', timeout=30000)
        try:
            page.wait_for_load_state('networkidle', timeout=5000)
        except PlaywrightTimeout:
            # A page that keeps a connection open never goes idle; the audit continues on
            # the loaded page.
            pass
        if response is not None and response.status != 200:
            emit('ROUTE', route, response.status)
        counts = run_axe(page, route, width, scheme, axe_js)
        if extras:
            run_keys(page, route, width)
            run_targets(page, route, width)
        if failed:
            emit('ASSET-FAIL', route, width, scheme, len(failed), failed[0])
        return counts
    except PlaywrightError as error:
        emit('PAGE-ERROR', route, width, scheme, str(error).splitlines()[0][:120])
        return 0, 0
    finally:
        page.close()


def audit_reflow(browser, base, route):
    """Opens the route at 320 px wide and prints a REFLOW line when it scrolls sideways."""
    width, height = REFLOW_VIEWPORT
    context = browser.new_context(viewport={'width': width, 'height': height},
                                  reduced_motion='reduce')
    page = context.new_page()
    try:
        page.goto(base + route, wait_until='load', timeout=30000)
        found = page.evaluate(REFLOW_JS)
        if found['scroll'] > found['client'] + 1:
            emit('REFLOW', route, found['scroll'], found['client'], ', '.join(found['wide']))
    except PlaywrightError as error:
        emit('PAGE-ERROR', route, width, 'reflow', str(error).splitlines()[0][:120])
    finally:
        context.close()


def parse_args():
    """Returns the parsed arguments with dist, axe and profile as resolved paths and routes as a
    list; stops on a missing file."""
    parser = argparse.ArgumentParser(
        description='Audit a built site against WCAG 2.2 A and AA in headless Chromium.')
    parser.add_argument('-d', dest='dist', type=Path, required=True, metavar='DIST',
                        help='the built site, a directory holding index.html')
    parser.add_argument('-a', dest='axe', type=Path, required=True, metavar='AXE_JS',
                        help='the axe-core script (axe.min.js)')
    parser.add_argument('-p', dest='profile', type=Path, metavar='PROFILE',
                        help='a style profile whose Layout audit table lists the routes')
    parser.add_argument('-r', dest='routes', metavar='ROUTES',
                        help='comma-separated routes (default: the profile\'s, else /)')
    parser.add_argument('-e', dest='executable', type=Path, metavar='EXECUTABLE',
                        help='a Chromium or Chrome binary')
    args = parser.parse_args()
    args.dist = args.dist.expanduser().resolve()
    args.axe = args.axe.expanduser().resolve()
    if not (args.dist / 'index.html').is_file():
        die(f'{args.dist} holds no index.html')
    if not args.axe.is_file():
        die(f'{args.axe} is not a file')
    if args.routes:
        args.routes = [item.strip() for item in args.routes.split(',') if item.strip()]
    elif args.profile and args.profile.is_file():
        args.routes = profile_routes(args.profile.expanduser().resolve()) or ['/']
    else:
        args.routes = ['/']
    return args


def main():
    """Serves the build, audits every route in every viewport and scheme, prints the report;
    returns 0."""
    args = parse_args()
    EXCEPTIONS[:] = profile_exceptions(args.profile)
    server = ThreadingHTTPServer(('127.0.0.1', 0), partial(SpaHandler, directory=str(args.dist)))
    base = f'http://127.0.0.1:{server.server_address[1]}'
    threading.Thread(target=server.serve_forever, daemon=True).start()
    pages, violations, undecided = 0, 0, 0
    try:
        with sync_playwright() as playwright:
            launch = {'executable_path': str(args.executable)} if args.executable else {}
            try:
                browser = playwright.chromium.launch(**launch)
            except PlaywrightError as error:
                die(f'cannot start Chromium: {str(error).splitlines()[0][:160]}')
            try:
                for scheme in SCHEMES:
                    for width, height in VIEWPORTS:
                        context = browser.new_context(
                            viewport={'width': width, 'height': height}, color_scheme=scheme,
                            reduced_motion='reduce')
                        for route in args.routes:
                            found, review = audit_page(context, base, route, width, scheme,
                                                       args.axe, scheme == 'light')
                            pages += 1
                            violations += found
                            undecided += review
                        context.close()
                for route in args.routes:
                    audit_reflow(browser, base, route)
            finally:
                browser.close()
    finally:
        server.shutdown()
    emit('TOTAL', pages, violations, undecided)
    return 0


if __name__ == '__main__':
    sys.exit(main())
