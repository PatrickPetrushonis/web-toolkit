#!/usr/bin/env python3
"""Comparison and report helper for shell_audit.sh.

Reads the `src` tree of each site from a tar archive of the site's committed
HEAD (`<scratch>/<site>.tar`, written by `git archive`) and writes three
outputs. The archive is read in memory; nothing is extracted to disk, and a
symlink in it is skipped and counted.

  shell_audit.md     the report
  shell_groups.tsv   one row per variant of each compared file
  shell_diffs/*.diff the diff of each variant against its group's reference

A "shell" file is a header, footer, layout, navigation or section component, a
layout hook, or a style partial for one of those. Files are grouped by kind and
base name, not by path, because the sites keep them in different directories.

Within a group the reference is the variant held by the most sites. Ties go to
the variant with the fewest changed lines to the other variants in total, then
to the one whose first site name sorts first. A group with 3 or more variants
has a table of the changed lines between every pair, and one section lists the
pairs within NEAR_PAIR changed lines. Each other variant gets one class against
the reference:

  identical        same bytes after line-ending and trailing-whitespace
                   normalization
  comment-only     equal once comments are removed
  format-only      equal after comments and literals are masked, with the same
                   literals; only indentation, blank lines or the letter case
                   of a hex color differ
  content-only     TypeScript, TSX and Astro: equal once string literals and
                   JSX text are masked. The literals that differ are listed;
                   they are the candidates for props or a site config.
  color-only       SCSS: equal once `color()` calls, rgb/hsl calls and hex
                   colors are masked. The colors that differ are listed.
  value-only       SCSS: equal once colors, strings and numbers are masked
  structural       anything else

The report also reads each site's `$color-map` (which keys exist, which keys
hold equal values under different names), every `color(key, shade)` reference
the shell style files use, resolved in each site's map, a set of Sass tokens,
the `main.scss` `@use` lists, the stylesheet imports in code, and the style
directory trees.

Limits:
  - Comment removal treats `//` outside a string as a comment, so JSX text that
    contains `//` loses the rest of its line.
  - JSX text masking treats text between `>` and `<` that holds a letter or a
    digit as content. A comparison `a > b ... <` on one line is masked too.
  - Sass token declarations are read one line each; a declaration that spans
    lines is not listed.
  - Map values are compared as written. A value that is a Sass variable or a
    function call is compared by its text, not by the color it resolves to.
  - The report holds no timestamp, so a second run over the same commits is
    byte-identical.
"""
import argparse
import difflib
import json
import os
import re
import sys
import tarfile
from pathlib import Path
from typing import NamedTuple

if sys.version_info < (3, 10):
    sys.exit(f"ERROR: Python 3.10+ required (current: {sys.version.split()[0]})")

MAX_FILE_BYTES = 2_000_000
INLINE_DIFF_LIMIT = 30     # variants within this many changed lines are shown in the report
DIFF_FILE_CAP = 400        # lines kept in a diff file
PAIR_CAP = 40              # differing literals listed per variant
NEAR_PAIR = 15             # variant pairs within this many changed lines are listed together
CELL_CAP = 90              # characters of a literal shown in a table or list
TEXT_EXT = (".ts", ".tsx", ".jsx", ".js", ".astro", ".scss", ".css")
STYLE_EXT = (".scss", ".css")

COMPONENT_ROLES = (
    ("header", re.compile(r"^(Header|Nav\w*|Menu\w*|Hamburger\w*|useHeaderReveal)\.(tsx|ts|jsx|astro)$")),
    ("footer", re.compile(r"^Footer\.(tsx|jsx|astro)$")),
    ("layout", re.compile(r"^(Layout|App|useElementHeight)\.(tsx|ts|jsx|astro)$")),
    ("section", re.compile(r"^PageSection\.(tsx|jsx|astro)$")),
)
STYLE_ROLE = re.compile(
    r"^_?(header|footer|nav[\w-]*|sections?|page|layout|buttons|theme-toggle|app-root|hamburger[\w-]*)\.scss$"
)

SQ = r"'(?:\\.|[^'\\\n])*'"
DQ = r"\"(?:\\.|[^\"\\\n])*\""
BT = r"`(?:\\.|[^`\\])*`"
COMMENT_TS = re.compile("(" + "|".join((SQ, DQ, BT)) + r")|//[^\n]*|/\*.*?\*/", re.S)
COMMENT_SCSS = re.compile("(" + "|".join((SQ, DQ)) + r")|//[^\n]*|/\*.*?\*/", re.S)
TS_MASK = re.compile("(" + "|".join((SQ, DQ, BT)) + ")|(?<!=)>([^<>{}]*[A-Za-z0-9][^<>{}]*)<")
COLOR_PART = (
    r"\bcolor\([^()]*\)"
    r"|\b(?:rgba?|hsla?)\((?:[^()]|\bcolor\([^()]*\))*\)"
    r"|#[0-9a-fA-F]{3,8}(?![\w-])"
)
SCSS_COLOR_MASK = re.compile("(" + COLOR_PART + ")")
SCSS_VALUE_MASK = re.compile(
    "(" + COLOR_PART + "|" + SQ + "|" + DQ + r"|(?<![\w$#-])\d*\.?\d+[a-z%]*" + ")"
)

TOKEN_NAMES = ("footer-height", "header-height", "button-return-top", "section-top", "font-family")
TOKEN_PATTERNS = (re.compile(r"^space-[\w-]+$"), re.compile(r"^[\w-]+-screen$"))
TOKEN_DECL = re.compile(r"^\s*\$([\w-]+)\s*:\s*(.+?)\s*;", re.M)
MIXINS_WANTED = ("lift-on-hover",)
MIXIN_DECL = re.compile(r"@mixin\s+([\w-]+)")
USE_DECL = re.compile(r"@(?:use|forward|import)\s+['\"]([^'\"]+)['\"]")
STYLE_IMPORT = re.compile(r"^\s*import\s+['\"]([^'\"]+\.s?css)['\"]", re.M)
HEX_COLOR = re.compile(r"#[0-9a-fA-F]{3,8}(?![\w-])")
COLOR_REF = re.compile(r"\bcolor\(\s*([\w-]+)\s*,\s*([\w-]+)\s*\)")
COLOR_MAP_START = re.compile(r"\$color-map\s*:\s*\(")

FEATURES = (
    ("imports Header", re.compile(r"import\s+[^;\n]*\bHeader\b")),
    ("imports Footer", re.compile(r"import\s+[^;\n]*\bFooter\b")),
    ("renders Header", re.compile(r"<Header\b")),
    ("renders Footer", re.compile(r"<Footer\b")),
    ("main-container", re.compile(r"main-container")),
    ("main-content", re.compile(r"main-content")),
    ("main element", re.compile(r"<main\b")),
    ("style element", re.compile(r"<style\b")),
    ("useElementHeight", re.compile(r"useElementHeight")),
    ("offsetHeight", re.compile(r"offsetHeight")),
    ("contentRect", re.compile(r"contentRect")),
    ("footer height", re.compile(r"footer-height|footerHeight")),
    ("ThemeToggle", re.compile(r"ThemeToggle")),
    ("ScrollToTop", re.compile(r"ScrollToTop")),
)


class Site(NamedTuple):
    name: str
    head: str
    profile: str


class Member(NamedTuple):
    site: str
    path: str
    text: str


class Variant(NamedTuple):
    members: tuple[Member, ...]

    # Returns the sorted names of the sites that hold this variant.
    @property
    def sites(self) -> tuple[str, ...]:
        return tuple(sorted({m.site for m in self.members}))

    # Returns the text of this variant, which its first member holds.
    @property
    def text(self) -> str:
        return self.members[0].text


class Counters:
    """Counts with one meaning each; printed by main."""
    def __init__(self) -> None:
        """Starts every count at zero."""
        self.sites = 0
        self.files = 0
        self.skipped_binary = 0
        self.skipped_links = 0
        self.skipped_large = 0
        self.groups = 0
        self.identical_groups = 0
        self.variants = 0


def normalize(text: str) -> str:
    """Line endings to LF, trailing whitespace and trailing blank lines removed."""
    lines = [line.rstrip() for line in text.replace("\r\n", "\n").replace("\r", "\n").split("\n")]
    while lines and not lines[-1]:
        lines.pop()
    return "\n".join(lines) + ("\n" if lines else "")


# Returns `scss` for a stylesheet path and `ts` for any other.
def kind_of_ext(path: str) -> str:
    return "scss" if path.endswith(STYLE_EXT) else "ts"


def read_sites(path: Path) -> list[Site]:
    """Read the sites file: name, head and profile per line, tab separated."""
    sites = []
    for line in path.read_text(encoding="utf-8").splitlines():
        if line.strip():
            name, head, profile = line.split("\t")
            sites.append(Site(name, head, profile))
    return sorted(sites)


def load_tree(archive: Path, counters: Counters) -> dict[str, str]:
    """Read every text source under `src/` from a site's tar archive. Keys are
    paths relative to the site root. Entries that are not regular files (a
    symlink, a directory), other extensions, files over MAX_FILE_BYTES and
    files that are not UTF-8 are skipped; links, large files and non-UTF-8
    files are counted."""
    tree: dict[str, str] = {}
    with tarfile.open(archive) as tar:
        for member in sorted(tar.getmembers(), key=lambda m: m.name):
            if not member.name.startswith("src/") or not member.name.endswith(TEXT_EXT):
                if member.issym() or member.islnk():
                    counters.skipped_links += 1
                continue
            if not member.isreg():
                counters.skipped_links += 1
                continue
            if member.size > MAX_FILE_BYTES:
                counters.skipped_large += 1
                continue
            data = tar.extractfile(member)
            if data is None:
                continue
            try:
                text = data.read().decode("utf-8")
            except UnicodeDecodeError:
                counters.skipped_binary += 1
                continue
            tree[member.name] = normalize(text)
            counters.files += 1
    return tree


def shell_key(path: str) -> tuple[str, str, str] | None:
    """Return (kind, role, base name) when the path is a shell file, else None."""
    name = path.rsplit("/", 1)[-1]
    if path.startswith("src/styles/") and STYLE_ROLE.match(name):
        return ("style", "style", name)
    for role, pattern in COMPONENT_ROLES:
        if pattern.match(name) and not path.startswith("src/styles/"):
            return ("component", role, name)
    return None


def squash(text: str) -> str:
    """Remove the indentation, trailing whitespace and blank lines of every line."""
    return "\n".join(line.strip() for line in text.split("\n") if line.strip())


def strip_comments(kind: str, text: str) -> str:
    """Remove comments, then indentation, trailing whitespace and blank lines."""
    pattern = COMMENT_SCSS if kind == "scss" else COMMENT_TS
    return squash(pattern.sub(lambda m: m.group(1) or "", text))


def mask_ts(text: str) -> tuple[str, list[str]]:
    """Replace string literals and JSX text with markers. Returns the masked
    text and the replaced literals in order."""
    tokens: list[str] = []

    def repl(match: re.Match) -> str:
        """Records the match in `tokens` and returns its placeholder."""
        if match.group(1) is not None:
            tokens.append(match.group(1))
            return "§s"
        tokens.append(" ".join(match.group(2).split()))
        return ">§t<"

    return TS_MASK.sub(repl, text), tokens


def mask_scss(pattern: re.Pattern, text: str) -> tuple[str, list[str]]:
    """Replace each match of the pattern with a marker. Returns the masked text
    and the replaced values in order."""
    tokens: list[str] = []

    # Records the match, with its hex colors lowercased, in `tokens` and returns its placeholder.
    def repl(match: re.Match) -> str:
        tokens.append(HEX_COLOR.sub(lambda h: h.group(0).lower(), match.group(1)))
        return "§"

    return pattern.sub(repl, text), tokens


class Verdict(NamedTuple):
    label: str
    pairs: tuple[tuple[str, str], ...]   # differing literals, reference first


# Returns the (reference, other) pairs, position by position, that are not equal.
def differing(reference: list[str], other: list[str]) -> tuple[tuple[str, str], ...]:
    return tuple((a, b) for a, b in zip(reference, other) if a != b)


def classify(kind: str, reference: str, other: str) -> Verdict:
    """Classify a variant against the reference (see the module docstring)."""
    if reference == other:
        return Verdict("identical", ())
    if squash(reference) == squash(other):
        return Verdict("format-only", ())
    ref_nc = strip_comments(kind, reference)
    oth_nc = strip_comments(kind, other)
    if ref_nc == oth_nc:
        return Verdict("comment-only", ())
    if kind == "ts":
        ref_skel, ref_tokens = mask_ts(ref_nc)
        oth_skel, oth_tokens = mask_ts(oth_nc)
        if ref_skel == oth_skel:
            pairs = differing(ref_tokens, oth_tokens)
            return Verdict("content-only" if pairs else "format-only", pairs)
        return Verdict("structural", ())
    ref_skel, ref_tokens = mask_scss(SCSS_COLOR_MASK, ref_nc)
    oth_skel, oth_tokens = mask_scss(SCSS_COLOR_MASK, oth_nc)
    if ref_skel == oth_skel:
        pairs = differing(ref_tokens, oth_tokens)
        if pairs:
            return Verdict("color-only", pairs)
    ref_skel, ref_tokens = mask_scss(SCSS_VALUE_MASK, ref_nc)
    oth_skel, oth_tokens = mask_scss(SCSS_VALUE_MASK, oth_nc)
    if ref_skel == oth_skel:
        pairs = differing(ref_tokens, oth_tokens)
        return Verdict("value-only" if pairs else "format-only", pairs)
    return Verdict("structural", ())


def changed_lines(reference: str, other: str) -> int:
    """Count added and removed lines between two texts."""
    diff = difflib.unified_diff(reference.splitlines(), other.splitlines(), lineterm="", n=0)
    return sum(1 for line in diff if line[:1] in "+-" and line[:3] not in ("+++", "---"))


def cell(text: str, cap: int = CELL_CAP) -> str:
    """One line of text for a table cell or list item, markdown-safe."""
    flat = " ".join(text.split()).replace("|", "\\|").replace("`", "'")
    return flat if len(flat) <= cap else flat[: cap - 1] + "…"


class Group(NamedTuple):
    kind: str
    role: str
    name: str
    variants: tuple[Variant, ...]    # reference first


class Compared(NamedTuple):
    number: int          # 0 is the reference
    variant: Variant
    changed: int
    verdict: Verdict
    diff_name: str       # file under shell_diffs/, empty for the reference
    diff_text: str


def build_groups(trees: dict[str, dict[str, str]]) -> list[Group]:
    """Group the shell files of all sites by kind, role and base name."""
    held: dict[tuple[str, str, str], list[Member]] = {}
    for site in sorted(trees):
        for path, text in trees[site].items():
            key = shell_key(path)
            if key is not None:
                held.setdefault(key, []).append(Member(site, path, text))
    groups = []
    for key in sorted(held):
        by_text: dict[str, list[Member]] = {}
        for member in held[key]:
            by_text.setdefault(member.text, []).append(member)
        variants = [Variant(tuple(sorted(ms))) for ms in by_text.values()]
        variants.sort(key=lambda v: (-len(v.sites), v.sites[0], v.members[0].path))
        groups.append(Group(key[0], key[1], key[2], tuple(variants)))
    return groups


# Returns PARTS with every run of characters outside letters, digits, `.`, `_` and `-` replaced by
# `_`, joined by `__`, for use in a file name.
def slug(*parts: str) -> str:
    return "__".join(re.sub(r"[^\w.-]+", "_", p) for p in parts)


def pair_matrix(variants: tuple[Variant, ...]) -> list[list[int]]:
    """Changed lines between every pair of variants."""
    size = len(variants)
    matrix = [[0] * size for _ in range(size)]
    for i in range(size):
        for j in range(i + 1, size):
            matrix[i][j] = matrix[j][i] = changed_lines(variants[i].text, variants[j].text)
    return matrix


def order_variants(group: Group) -> tuple[Group, list[list[int]]]:
    """Put the reference first, then the other variants nearest first.

    The reference is the variant held by the most sites; ties go to the variant
    with the smallest total of changed lines to the others, then to the one
    whose first site name sorts first. Returns the reordered group and the
    pair matrix in the new order.
    """
    variants = group.variants
    matrix = pair_matrix(variants)
    most = max(len(v.sites) for v in variants)
    ref = min((i for i, v in enumerate(variants) if len(v.sites) == most),
              key=lambda i: (sum(matrix[i]), variants[i].sites[0]))
    rest = sorted((i for i in range(len(variants)) if i != ref),
                  key=lambda i: (matrix[ref][i], -len(variants[i].sites), variants[i].sites[0]))
    order = [ref] + rest
    return (group._replace(variants=tuple(variants[i] for i in order)),
            [[matrix[a][b] for b in order] for a in order])


def compare(group: Group) -> list[Compared]:
    """Compare each variant of a group with its reference."""
    reference = group.variants[0]
    ext = "scss" if group.kind == "style" else kind_of_ext(group.name)
    results = [Compared(0, reference, 0, Verdict("reference", ()), "", "")]
    for number, variant in enumerate(group.variants[1:], start=1):
        diff = list(difflib.unified_diff(
            reference.text.splitlines(), variant.text.splitlines(), lineterm="", n=1,
            fromfile="reference: " + ",".join(reference.sites),
            tofile="variant: " + ",".join(variant.sites),
        ))
        full = diff
        if len(diff) > DIFF_FILE_CAP:
            full = diff[:DIFF_FILE_CAP] + [f"... truncated at {DIFF_FILE_CAP} lines"]
        results.append(Compared(
            number, variant, changed_lines(reference.text, variant.text),
            classify(ext, reference.text, variant.text),
            slug(group.kind, group.role, group.name, variant.sites[0]) + ".diff",
            "\n".join(full) + "\n",
        ))
    return results


def render_matrix(matrix: list[list[int]]) -> list[str]:
    """Markdown table of the changed lines between every pair of variants."""
    size = len(matrix)
    lines = ["Changed lines between variants:", "",
             "| | " + " | ".join(f"v{i}" for i in range(size)) + " |", "|---|" + "---|" * size]
    for i in range(size):
        lines.append(f"| v{i} | " + " | ".join("" if i == j else str(matrix[i][j]) for j in range(size)) + " |")
    return lines + [""]


def render_near_pairs(entries: list[tuple[Group, list[list[int]]]]) -> list[str]:
    """Markdown table of the variant pairs within NEAR_PAIR changed lines."""
    rows = []
    for group, matrix in entries:
        ext = "scss" if group.kind == "style" else kind_of_ext(group.name)
        for i in range(len(group.variants)):
            for j in range(i + 1, len(group.variants)):
                if matrix[i][j] <= NEAR_PAIR:
                    a, b = group.variants[i], group.variants[j]
                    rows.append((matrix[i][j], group.name, ", ".join(a.sites), ", ".join(b.sites),
                                 classify(ext, a.text, b.text).label))
    lines = [f"Pairs of variants within {NEAR_PAIR} changed lines of each other, nearest first. "
             "The class describes the second site against the first.", ""]
    if not rows:
        return lines + ["none", ""]
    lines += ["| file | site A | site B | changed lines | class |", "|---|---|---|---|---|"]
    for changed, name, a, b, label in sorted(rows):
        lines.append(f"| `{name}` | {a} | {b} | {changed} | {label} |")
    return lines + [""]


def render_group(group: Group, results: list[Compared], matrix: list[list[int]]) -> list[str]:
    """Markdown for one multi-variant or multi-site group."""
    ref = results[0].variant
    lines = [
        f"### {group.kind} · {group.role} · `{group.name}`", "",
        f"{sum(len(v.sites) for v in group.variants)} holders in {len(group.variants)} variants. "
        f"Reference v0: {', '.join(ref.sites)}.", "",
        "| variant | sites | path | lines | changed vs v0 | class |", "|---|---|---|---|---|---|",
    ]
    for r in results:
        paths = sorted({m.path for m in r.variant.members})
        lines.append(
            f"| v{r.number} | {', '.join(r.variant.sites)} | {cell('; '.join(paths), 120)} | "
            f"{len(r.variant.text.splitlines())} | {'' if r.number == 0 else r.changed} | {r.verdict.label} |"
        )
    lines.append("")
    if len(results) >= 3:
        lines += render_matrix(matrix)
    for r in results[1:]:
        if r.verdict.pairs:
            lines.append(f"Literals that differ in v{r.number} ({', '.join(r.variant.sites)}), reference first:")
            lines.append("")
            for a, b in r.verdict.pairs[:PAIR_CAP]:
                lines.append(f"- `{cell(a)}` → `{cell(b)}`")
            if len(r.verdict.pairs) > PAIR_CAP:
                lines.append(f"- … {len(r.verdict.pairs) - PAIR_CAP} more")
            lines.append("")
    for r in results[1:]:
        if r.changed <= INLINE_DIFF_LIMIT and r.verdict.label in ("structural", "value-only", "color-only", "content-only", "comment-only", "format-only"):
            lines += [f"Diff v0 → v{r.number} (changed lines: {r.changed}):", "", "```diff", r.diff_text.rstrip("\n"), "```", ""]
        else:
            lines += [f"Diff v0 → v{r.number} (changed lines: {r.changed}) is in `shell_diffs/{r.diff_name}`.", ""]
    return lines


def render_singles(groups: list[Group]) -> list[str]:
    """Returns the table rows for GROUPS whose file exists in one site only."""
    rows = ["| kind | role | file | site | path | lines |", "|---|---|---|---|---|---|"]
    for g in groups:
        for m in g.variants[0].members:
            rows.append(f"| {g.kind} | {g.role} | `{g.name}` | {m.site} | {cell(m.path, 120)} | {len(m.text.splitlines())} |")
    return rows


def render_identical(groups: list[Group]) -> list[str]:
    """Returns the table rows for GROUPS whose file is identical in every site that holds it."""
    rows = ["| kind | role | file | sites | lines |", "|---|---|---|---|---|"]
    for g in groups:
        rows.append(f"| {g.kind} | {g.role} | `{g.name}` | {', '.join(g.variants[0].sites)} | {len(g.variants[0].text.splitlines())} |")
    return rows


def write_text(path: Path, text: str) -> None:
    """Write through a temporary file in the same directory, then replace."""
    tmp = path.with_name(path.name + ".tmp")
    tmp.write_text(text, encoding="utf-8")
    os.replace(tmp, path)


# ---------------------------------------------------------------- palette

def matching_close(text: str) -> int:
    """Index of the parenthesis that closes the one at index 0, or -1."""
    depth = 0
    quote = ""
    for i, ch in enumerate(text):
        if quote:
            if ch == quote:
                quote = ""
            continue
        if ch in "'\"":
            quote = ch
        elif ch in "([{":
            depth += 1
        elif ch in ")]}":
            depth -= 1
            if depth == 0:
                return i
    return -1


def split_top(text: str, sep: str) -> list[str]:
    """Split at a separator that is outside brackets and quotes."""
    parts: list[str] = []
    cur: list[str] = []
    depth = 0
    quote = ""
    for ch in text:
        if quote:
            cur.append(ch)
            if ch == quote:
                quote = ""
            continue
        if ch in "'\"":
            quote = ch
        elif ch in "([{":
            depth += 1
        elif ch in ")]}":
            depth -= 1
        if ch == sep and depth == 0:
            parts.append("".join(cur))
            cur = []
            continue
        cur.append(ch)
    parts.append("".join(cur))
    return parts


def clean_value(value: str) -> str:
    """One line, single spaces, hex digits in lower case."""
    flat = " ".join(value.split())
    return re.sub(r"#[0-9A-Fa-f]{3,8}(?![\w-])", lambda m: m.group(0).lower(), flat)


def parse_map(body: str) -> dict | None:
    """Parse the inside of a Sass map into nested dicts. Returns None when the
    text is a list and not a map."""
    out: dict = {}
    for entry in split_top(body, ","):
        entry = entry.strip()
        if not entry:
            continue
        pieces = split_top(entry, ":")
        if len(pieces) < 2:
            return None
        key = pieces[0].strip().strip("'\"")
        value = ":".join(pieces[1:]).strip()
        if value.startswith("(") and matching_close(value) == len(value) - 1:
            nested = parse_map(value[1:-1])
            out[key] = nested if nested is not None else clean_value(value)
        else:
            out[key] = clean_value(value)
    return out


class Palette(NamedTuple):
    path: str
    colors: dict


def find_palette(tree: dict[str, str]) -> Palette | None:
    """The first literal `$color-map: (...)` in the site's stylesheets, or None."""
    for path in sorted(tree):
        if not path.endswith(".scss"):
            continue
        text = strip_comments("scss", tree[path])
        match = COLOR_MAP_START.search(text)
        if not match:
            continue
        start = match.end() - 1
        close = matching_close(text[start:])
        if close < 0:
            continue
        parsed = parse_map(text[start + 1: start + close])
        if parsed is not None:
            return Palette(path, parsed)
    return None


# Returns VALUE as JSON with sorted keys, for comparing two values.
def canon(value: object) -> str:
    return json.dumps(value, sort_keys=True)


def render_palette(palettes: dict[str, Palette | None]) -> list[str]:
    """Returns the report lines for the `$color-map` of each site; a site without a literal map is named."""
    lines = ["## Palette (`$color-map`)", ""]
    have = {s: p for s, p in palettes.items() if p is not None}
    missing = sorted(s for s, p in palettes.items() if p is None)
    if missing:
        lines += [f"No literal `$color-map: (...)` in: {', '.join(missing)}.", ""]
    if not have:
        return lines
    sites = sorted(have)
    keys = sorted({k for p in have.values() for k in p.colors})
    lines += ["Map file per site:", ""]
    lines += [f"- {s}: `{have[s].path}`" for s in sites]
    lines += ["", "Keys per site (number of sub-keys in parentheses):", "",
              "| key | " + " | ".join(sites) + " |", "|---|" + "---|" * len(sites)]
    for key in keys:
        cells = []
        for s in sites:
            v = have[s].colors.get(key)
            cells.append("–" if v is None else f"yes ({len(v)})" if isinstance(v, dict) else "yes (value)")
        lines.append(f"| `{key}` | " + " | ".join(cells) + " |")
    lines += ["", "Sites that hold a key with equal values (same group) and with different values:", ""]
    for key in keys:
        holders = {s: canon(have[s].colors[key]) for s in sites if key in have[s].colors}
        if len(holders) < 2:
            continue
        groups: dict[str, list[str]] = {}
        for s, c in holders.items():
            groups.setdefault(c, []).append(s)
        parts = " | ".join(", ".join(g) for g in sorted(groups.values()))
        lines.append(f"- `{key}`: {'equal in all' if len(groups) == 1 else 'differs: ' + parts}")
    lines += ["", "Keys with different names whose sub-keys agree (at least 2 shared sub-keys, every shared value equal):", ""]
    pairs = []
    entries = [(s, k, v) for s in sites for k, v in have[s].colors.items() if isinstance(v, dict)]
    for i, (sa, ka, va) in enumerate(entries):
        for sb, kb, vb in entries[i + 1:]:
            if ka == kb:
                continue
            shared = sorted(set(va) & set(vb))
            if len(shared) >= 2 and all(canon(va[x]) == canon(vb[x]) for x in shared):
                pairs.append((-len(shared), f"{sa}.{ka}", f"{sb}.{kb}", len(shared), len(va), len(vb)))
    if pairs:
        for _, a, b, n, la, lb in sorted(pairs)[:PAIR_CAP]:
            lines.append(f"- `{a}` and `{b}`: {n} shared sub-keys, all equal ({la} and {lb} sub-keys in total)")
    else:
        lines.append("- none")
    lines.append("")
    return lines


def render_color_refs(trees: dict[str, dict[str, str]], palettes: dict[str, Palette | None]) -> list[str]:
    """Every `color(key, shade)` the shell style files use, with the value each
    site's `$color-map` gives it. `–` is no value: the key or shade is absent,
    or the site has no literal map."""
    sites = sorted(trees)
    refs: set[tuple[str, str]] = set()
    for site in sites:
        for path, text in trees[site].items():
            key = shell_key(path)
            if key is not None and key[0] == "style":
                refs.update(COLOR_REF.findall(strip_comments("scss", text)))
    lines = ["## Palette color references", "",
             "Each `color(key, shade)` used in a shell style file of any site, with the value of that key and shade in each site's map.", ""]
    if not refs:
        return lines + ["none", ""]
    lines += ["| reference | " + " | ".join(sites) + " |", "|---|" + "---|" * len(sites)]
    for key, shade in sorted(refs):
        cells = []
        for site in sites:
            palette = palettes.get(site)
            entry = palette.colors.get(key) if palette is not None else None
            cells.append(cell(str(entry[shade]), 40) if isinstance(entry, dict) and shade in entry else "–")
        lines.append(f"| `color({key}, {shade})` | " + " | ".join(cells) + " |")
    return lines + [""]


# ---------------------------------------------------------------- tokens and loading

# Returns True when the token NAME is listed in TOKEN_NAMES or matches a TOKEN_PATTERNS pattern.
def wanted_token(name: str) -> bool:
    return name in TOKEN_NAMES or any(p.match(name) for p in TOKEN_PATTERNS)


def render_tokens(trees: dict[str, dict[str, str]]) -> list[str]:
    """Returns the report lines that compare the wanted tokens and mixins across the sites in TREES."""
    sites = sorted(trees)
    values: dict[str, dict[str, list[str]]] = {}
    mixins: dict[str, dict[str, list[str]]] = {name: {} for name in MIXINS_WANTED}
    for site in sites:
        for path in sorted(trees[site]):
            if not path.endswith(".scss"):
                continue
            text = strip_comments("scss", trees[site][path])
            for m in TOKEN_DECL.finditer(text):
                if wanted_token(m.group(1)):
                    entry = f"{cell(m.group(2), 50)} ({path.rsplit('/', 1)[-1]})"
                    held = values.setdefault(m.group(1), {}).setdefault(site, [])
                    if entry not in held:
                        held.append(entry)
            for m in MIXIN_DECL.finditer(text):
                if m.group(1) in mixins:
                    mixins[m.group(1)].setdefault(site, []).append(path.rsplit("/", 1)[-1])
    lines = ["## Sass tokens and mixins", "",
             "Tokens read from every `.scss` file, one line per declaration. A cell holds each distinct value and the file it is declared in; `–` is no declaration.", "",
             "| token | " + " | ".join(sites) + " |", "|---|" + "---|" * len(sites)]
    for name in sorted(values):
        lines.append(f"| `${name}` | " + " | ".join("<br>".join(values[name].get(s, ["–"])) for s in sites) + " |")
    lines += ["", "| mixin | " + " | ".join(sites) + " |", "|---|" + "---|" * len(sites)]
    for name in MIXINS_WANTED:
        lines.append(f"| `{name}` | " + " | ".join(", ".join(sorted(set(mixins[name].get(s, [])))) or "–" for s in sites) + " |")
    lines.append("")
    return lines


def render_loading(trees: dict[str, dict[str, str]]) -> list[str]:
    """Returns the report lines that show how each site in TREES loads its styles."""
    sites = sorted(trees)
    lines = ["## How each site loads its styles", ""]
    uses: dict[str, dict[str, bool]] = {}
    missing = []
    for site in sites:
        mains = sorted(p for p in trees[site] if p.rsplit("/", 1)[-1] == "main.scss")
        if not mains:
            missing.append(site)
            continue
        text = strip_comments("scss", trees[site][mains[0]])
        for target in USE_DECL.findall(text):
            uses.setdefault(target, {})[site] = True
    if missing:
        lines += [f"No `main.scss` in: {', '.join(missing)}.", ""]
    shown = [s for s in sites if s not in missing]
    lines += ["`@use`, `@forward` and `@import` targets of each site's `main.scss`:", "",
              "| target | " + " | ".join(shown) + " |", "|---|" + "---|" * len(shown)]
    for target in sorted(uses):
        lines.append(f"| `{target}` | " + " | ".join("yes" if uses[target].get(s) else "–" for s in shown) + " |")
    lines += ["", "Stylesheet imports in code:", ""]
    for site in sites:
        found = []
        for path in sorted(trees[site]):
            if path.endswith(STYLE_EXT):
                continue
            for target in STYLE_IMPORT.findall(trees[site][path]):
                found.append(f"`{path}` imports `{target}`")
        lines.append(f"- {site}: " + ("; ".join(found) if found else "none"))
    lines += ["", "Style files per directory:", ""]
    for site in sites:
        dirs: dict[str, list[str]] = {}
        for path in sorted(trees[site]):
            if path.startswith("src/styles/") and path.endswith(STYLE_EXT):
                head, name = path.rsplit("/", 1)
                dirs.setdefault(head, []).append(name)
        lines.append(f"- {site}: " + ("; ".join(f"`{d}`: {', '.join(n)}" for d, n in sorted(dirs.items())) if dirs else "no `src/styles` files"))
    lines.append("")
    return lines


def render_layout(trees: dict[str, dict[str, str]]) -> list[str]:
    """Returns the report table of header, footer and layout features each site's components match."""
    lines = ["## Layout, header and footer features", "",
             "`x` marks a file that matches the pattern. Files are the header, footer and layout components of each site.", "",
             "| site | file | " + " | ".join(name for name, _ in FEATURES) + " |",
             "|---|---|" + "---|" * len(FEATURES)]
    for site in sorted(trees):
        for path in sorted(trees[site]):
            key = shell_key(path)
            if key is None or key[0] != "component" or key[1] not in ("header", "footer", "layout"):
                continue
            body = strip_comments("ts", trees[site][path])
            marks = ["x" if pattern.search(body) else "" for _, pattern in FEATURES]
            lines.append(f"| {site} | `{path}` | " + " | ".join(marks) + " |")
    lines.append("")
    return lines


# ---------------------------------------------------------------- main

def tsv_rows(group: Group, results: list[Compared]) -> list[str]:
    """Returns one tab-separated line per compared variant of GROUP."""
    rows = []
    for r in results:
        paths = ";".join(sorted({m.path for m in r.variant.members}))
        rows.append("\t".join((
            group.kind, group.role, group.name, f"v{r.number}", ",".join(r.variant.sites), paths,
            str(len(r.variant.text.splitlines())), "" if r.number == 0 else str(r.changed), r.verdict.label,
        )))
    return rows


def main() -> int:
    """Reads the scratch and sites directories and writes the report into --out; returns 0."""
    parser = argparse.ArgumentParser(description="Report for shell_audit.sh")
    parser.add_argument("-s", "--scratch", required=True, type=Path)
    parser.add_argument("-i", "--sites", required=True, type=Path)
    parser.add_argument("-o", "--out", required=True, type=Path)
    args = parser.parse_args()

    counters = Counters()
    sites = read_sites(args.sites)
    trees = {s.name: load_tree(args.scratch / f"{s.name}.tar", counters) for s in sites}
    counters.sites = len(sites)
    groups = build_groups(trees)
    counters.groups = len(groups)

    diff_dir = args.out / "shell_diffs"
    diff_dir.mkdir(parents=True, exist_ok=True)
    for old in diff_dir.glob("*.diff"):
        old.unlink()

    single, identical, varied = [], [], []
    tsv: list[str] = []
    for group in groups:
        group, matrix = order_variants(group)
        results = compare(group)
        counters.variants += len(group.variants)
        tsv += tsv_rows(group, results)
        sites_held = {m.site for v in group.variants for m in v.members}
        if len(group.variants) == 1 and len(sites_held) == 1:
            single.append(group)
        elif len(group.variants) == 1:
            identical.append(group)
            counters.identical_groups += 1
        else:
            varied.append((group, results, matrix))
            for r in results[1:]:
                write_text(diff_dir / r.diff_name, r.diff_text)

    report = ["# Shell audit", "",
              "Read-only comparison of the header, footer, layout and style files of each site, taken from each site's committed HEAD. The class of each variant is defined in `shell_audit_report.py`.", "",
              "## Sites", "", "| site | profile | HEAD |", "|---|---|---|"]
    report += [f"| {s.name} | {s.profile} | `{s.head[:12]}` |" for s in sites]
    report += ["", "## Groups", "",
               f"{len(groups)} files compared by base name: {len(varied)} with differing variants, {len(identical)} identical in 2 or more sites, {len(single)} held by one site.", ""]
    report += ["## Near pairs", ""] + render_near_pairs([(g, m) for g, _, m in varied])
    report += ["## Variants", ""]
    for group, results, matrix in varied:
        report += render_group(group, results, matrix)
    report += ["## Identical in 2 or more sites", ""] + render_identical(identical) + [""]
    report += ["## Held by one site", ""] + render_singles(single) + [""]
    palettes = {s.name: find_palette(trees[s.name]) for s in sites}
    report += render_palette(palettes)
    report += render_color_refs(trees, palettes)
    report += render_tokens(trees)
    report += render_loading(trees)
    report += render_layout(trees)
    write_text(args.out / "shell_audit.md", "\n".join(report) + "\n")
    write_text(args.out / "shell_groups.tsv", "".join(f"{row}\n" for row in tsv))

    print(f"sites read:                  {counters.sites}")
    print(f"source files read:           {counters.files}")
    print(f"files skipped (not UTF-8):   {counters.skipped_binary}")
    print(f"entries skipped (symlinks):  {counters.skipped_links}")
    print(f"files skipped (over {MAX_FILE_BYTES} bytes): {counters.skipped_large}")
    print(f"files compared by name:      {counters.groups}")
    print(f"variants:                    {counters.variants}")
    print(f"identical in 2+ sites:       {counters.identical_groups}")
    print(f"with differing variants:     {len(varied)}")
    print(f"held by one site:            {len(single)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
