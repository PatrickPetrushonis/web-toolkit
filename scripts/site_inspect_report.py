#!/usr/bin/env python3
"""Report helper for site_inspect.sh.

Reads the committed tree of one project (a tar written by `git archive`),
the git facts the shell script gathered, and every profile directory of
web-toolkit, and writes a full inventory of the project. Nothing is written
under the project. The report is a pure function of its inputs: it holds no
timestamp, so a second run over the same commit and the same profiles is
byte-identical.

Outputs (in --out):
  <project>_inventory.md   the report
  <project>_files.tsv      one row per tracked file: path, bytes, lines, kind,
                           sha256 (binary files have no line count)

Measurement rules (each is stated again in the report where it is used):
  - Source style. In the segments of a source file that hold JavaScript or
    TypeScript (a whole .ts/.js file; the frontmatter and each <script> block
    of an .astro file), a "statement line" is a trimmed line that starts with
    import, export, const, let, var, return or throw, or with `} from `, whose
    brackets balance (a `} from ` line is closed by its own `}` in an earlier
    line) and whose last character does not continue the statement
    (`, { ( [ = : + - * / & | ? < >` or `=>`). It is terminated when it ends
    with `;`. A multi-line statement is counted on the line that closes it
    only when that line starts with one of the words above, so a statement
    whose last line starts with another word is not counted.
  - Indent unit. The smallest leading-space width that at least 3 lines use
    (else the smallest width), or `tab` when tab-indented lines outnumber
    space-indented ones.
  - A class "defined" in SCSS is a `.name` in a selector line (a line that ends
    with `{` or `,`, outside comments, not an at-rule or a variable); a
    selector built with interpolation is not parsed.
  - Imports resolve against the importing file's directory (for SCSS also when
    the specifier does not start with a dot), the tsconfig `paths` aliases, and
    for SCSS also `src/styles`; a specifier that no rule resolves is listed as
    unresolved.
  - A profile file that differs from the project's file at the same path is
    shown as a unified diff (profile to project) when it has at most 60
    changed lines; a pair already shown for another profile with the same
    content is not repeated.
"""
import argparse
import difflib
import hashlib
import json
import posixpath
import re
import sys
import tarfile
from collections import Counter
from pathlib import Path
from typing import NamedTuple

if sys.version_info < (3, 10):
    sys.exit(f"ERROR: Python 3.10+ required (current: {sys.version.split()[0]})")

TEXT_CAP = 2_000_000
CONFIG_CAP = 6000
LIST_CAP = 60
OPENERS = ("import ", "export ", "const ", "let ", "var ", "return ", "throw ")
CONTINUES = tuple(",{([=:+-*/&|?<>")
CODE_EXT = {".ts", ".tsx", ".js", ".jsx", ".mjs", ".cjs", ".mts", ".cts"}
RESOLVE_EXT = (".astro", ".ts", ".tsx", ".js", ".jsx", ".mjs", ".scss", ".css", ".json", ".md", ".mdx")
CONFIG_PATTERNS = (
    r"astro\.config\.\w+", r"vite\.config\.\w+", r"\.oxlintrc\.json", r"index\.html", r"src/vite-env\.d\.ts", r"tool-roles\.json",
    r"tsconfig[\w.-]*\.json", r"eslint\.config\.\w+", r"\.eslintrc[\w.]*",
    r"\.prettierrc[\w.]*", r"prettier\.config\.\w+", r"\.editorconfig", r"\.nvmrc", r"\.node-version",
    r"\.gitignore", r"\.npmrc", r"src/content\.config\.\w+", r"src/env\.d\.ts", r"\.github/workflows/.+",
    r"public/CNAME", r"public/_headers", r"public/_redirects", r"public/robots\.txt",
    r"wrangler\.\w+", r"netlify\.toml", r"vercel\.json",
)
CONFIG_RE = re.compile("^(?:" + "|".join(CONFIG_PATTERNS) + ")$")


class File(NamedTuple):
    path: str
    size: int
    sha: str
    text: str | None   # None: binary or over TEXT_CAP
    lines: int | None


class Counters:
    """Each field has its own meaning, printed in the summary."""
    def __init__(self) -> None:
        """Starts every count at zero."""
        self.files = 0        # regular files read from the archive
        self.text = 0         # files held as text
        self.binary = 0       # files that are not UTF-8 text
        self.oversize = 0     # text files over TEXT_CAP, hashed but not read
        self.symlinks = 0     # symbolic links, skipped
        self.profiles = 0     # profile directories read
        self.compared = 0     # site files compared with a profile file of the same path


def normalize(text: str) -> str:
    """Line endings to LF, trailing whitespace removed, one final newline."""
    lines = [ln.rstrip() for ln in text.replace("\r\n", "\n").replace("\r", "\n").split("\n")]
    while lines and not lines[-1]:
        lines.pop()
    return "\n".join(lines) + "\n"


def changed_lines(a: str, b: str) -> int:
    """Added plus removed lines between the normalized texts."""
    count = 0
    for line in difflib.unified_diff(normalize(a).splitlines(), normalize(b).splitlines(), lineterm="", n=0):
        if line[:1] in "+-" and not line.startswith(("+++", "---")):
            count += 1
    return count


def read_file(path: str, data: bytes, counters: Counters) -> File:
    """Builds a File; text is None for a binary or oversize file."""
    sha = hashlib.sha256(data).hexdigest()
    counters.files += 1
    if len(data) > TEXT_CAP:
        counters.oversize += 1
        return File(path, len(data), sha, None, None)
    try:
        text = data.decode("utf-8")
    except UnicodeDecodeError:
        text = None
    if text is None or "\0" in text:
        counters.binary += 1
        return File(path, len(data), sha, None, None)
    counters.text += 1
    return File(path, len(data), sha, text, len(text.splitlines()))


def load_tree(archive: Path, counters: Counters) -> dict[str, File]:
    """Reads the tar in memory; symlinks and other non-regular entries are skipped."""
    tree: dict[str, File] = {}
    with tarfile.open(archive) as tar:
        for member in tar:
            if member.issym() or member.islnk():
                counters.symlinks += 1
                continue
            if not member.isreg():
                continue
            handle = tar.extractfile(member)
            if handle is None:
                continue
            tree[member.name] = read_file(member.name, handle.read(), counters)
    return tree


class Profile(NamedTuple):
    name: str
    manifest: dict
    files: dict[str, File]


def load_profiles(root: Path, counters: Counters) -> list[Profile]:
    """Reads every directory under root that holds a manifest.json."""
    profiles = []
    for pdir in sorted(p for p in root.iterdir() if p.is_dir() and (p / "manifest.json").is_file()):
        manifest = json.loads((pdir / "manifest.json").read_text(encoding="utf-8"))
        files: dict[str, File] = {}
        for item in sorted(pdir.rglob("*")):
            rel = item.relative_to(pdir).as_posix()
            if "node_modules" in rel.split("/") or not item.is_file() or item.is_symlink():
                continue
            files[rel] = read_file(rel, item.read_bytes(), Counters())
        profiles.append(Profile(pdir.name, manifest, files))
        counters.profiles += 1
    return profiles


def read_git(path: Path) -> list[tuple[str, str]]:
    """Returns the (key, value) pairs of the tab-separated git facts file at PATH."""
    rows = []
    for line in path.read_text(encoding="utf-8").splitlines():
        key, _, value = line.partition("\t")
        rows.append((key, value))
    return rows


# Returns VALUE as text that is safe inside a markdown table cell.
def cell(value: object) -> str:
    return str(value).replace("|", "\\|").replace("\n", " ")


def table(headers: list[str], rows: list[list[object]]) -> list[str]:
    """Returns the markdown table lines for HEADERS and ROWS."""
    out = ["| " + " | ".join(headers) + " |", "|" + "|".join("---" for _ in headers) + "|"]
    for row in rows:
        out.append("| " + " | ".join(cell(v) for v in row) + " |")
    return out


def capped(items: list[str], cap: int = LIST_CAP) -> str:
    """Returns the first CAP of ITEMS in backticks, with a count of the rest, or `(none)`."""
    if not items:
        return "(none)"
    shown = ", ".join(f"`{i}`" for i in items[:cap])
    return shown + (f" (+{len(items) - cap} more)" if len(items) > cap else "")


# Returns the lowercase extension of PATH without its dot, or `(none)`.
def kind_of(path: str) -> str:
    ext = Path(path).suffix.lower()
    return ext[1:] if ext else "(none)"


# ---- source style

def js_segments(file: File) -> list[tuple[str, str]]:
    """The JavaScript or TypeScript segments of a file, as (label, text)."""
    if file.text is None:
        return []
    ext = Path(file.path).suffix.lower()
    if ext in CODE_EXT:
        return [("file", file.text)]
    if ext != ".astro":
        return []
    segments = []
    text = file.text.lstrip("\ufeff")
    match = re.match(r"\s*---[ \t]*\n(.*?)\n---[ \t]*(?:\n|$)", text, re.S)
    if match:
        segments.append(("frontmatter", match.group(1)))
    for script in re.finditer(r"<script\b[^>]*>(.*?)</script>", text, re.S):
        segments.append(("script", script.group(1)))
    return segments


def strip_line_comment(line: str) -> str:
    """Removes a trailing `// comment` when the text before it has balanced quotes."""
    idx = line.find("//")
    while idx != -1:
        before = line[:idx]
        if all(before.count(q) % 2 == 0 for q in ("'", '"', "`")) and (idx == 0 or before.endswith((" ", "\t"))):
            return before.rstrip()
        idx = line.find("//", idx + 2)
    return line


class Style(NamedTuple):
    terminated: int
    unterminated: int
    samples: tuple[str, ...]   # up to 3 unterminated statement lines
    single: int                # import specifiers in single quotes
    double: int                # import specifiers in double quotes
    space_widths: tuple[int, ...]
    tab_lines: int


# Returns True when LINE closes every (, [ and { it opens.
def balanced(line: str) -> bool:
    return line.count("(") == line.count(")") and line.count("[") == line.count("]") and line.count("{") == line.count("}")


def measure(segments: list[tuple[str, str]]) -> Style:
    """Returns the statement termination and indentation counts for the (name, text) SEGMENTS."""
    term = unterm = single = double = tabs = 0
    samples: list[str] = []
    widths: list[int] = []
    for _, text in segments:
        in_block = False
        for raw in text.replace("\r\n", "\n").split("\n"):
            if raw.startswith("\t"):
                tabs += 1
            elif raw.startswith(" ") and raw.strip():
                widths.append(len(raw) - len(raw.lstrip(" ")))
            line = raw.strip()
            if in_block:
                if "*/" in line:
                    in_block = False
                continue
            if line.startswith("/*"):
                in_block = "*/" not in line
                continue
            if not line or line.startswith("//"):
                continue
            line = strip_line_comment(line)
            for spec in re.finditer(r"""(?:from|import)\s+(['"])""", line):
                single += spec.group(1) == "'"
                double += spec.group(1) == '"'
            closing_from = line.startswith("} from ")
            if not (line.startswith(OPENERS) or closing_from):
                continue
            if not closing_from and not balanced(line):
                continue
            if line.endswith(";"):
                term += 1
            elif line.endswith("=>") or line[-1] in CONTINUES:
                continue
            else:
                unterm += 1
                if len(samples) < 3:
                    samples.append(line)
    return Style(term, unterm, tuple(samples), single, double, tuple(widths), tabs)


def indent_unit(style: Style) -> str:
    """Returns `tab`, `none` or the space width that STYLE's indented lines use."""
    if style.tab_lines > len(style.space_widths):
        return "tab"
    if not style.space_widths:
        return "none"
    counts = Counter(style.space_widths)
    frequent = sorted(w for w, c in counts.items() if c >= 3)
    return f"{frequent[0] if frequent else min(counts)} spaces"


def verdict(style: Style) -> str:
    """Returns `mixed`, `semicolons` or `none` from the terminated and unterminated counts of STYLE."""
    if style.terminated and style.unterminated:
        return "mixed"
    if style.terminated:
        return "semicolons"
    if style.unterminated:
        return "none"
    return "no statements"


# ---- facts per file kind

def astro_facts(file: File) -> dict:
    """Returns the front matter, script and style facts of an .astro FILE."""
    text = (file.text or "").lstrip("\ufeff")
    match = re.match(r"\s*---[ \t]*\n(.*?)\n---[ \t]*(?:\n|$)", text, re.S)
    front = match.group(1) if match else ""
    rest = text[match.end():] if match else text
    scripts = re.findall(r"<script\b[^>]*>.*?</script>", rest, re.S)
    styles = re.findall(r"<style\b[^>]*>.*?</style>", rest, re.S)
    markup = re.sub(r"<(script|style)\b[^>]*>.*?</\1>", "", rest, flags=re.S)
    code = front + "\n" + "\n".join(scripts)
    imports = specifiers(front + "\n" + "\n".join(scripts))
    return {
        "imports": imports,
        "components": sorted(set(re.findall(r"<([A-Z][\w.]*)", markup))),
        "client": sorted(set(re.findall(r"\bclient:\w+", markup))),
        "props": bool(re.search(r"Astro\.props|interface\s+Props|type\s+Props", front)),
        "slots": len(re.findall(r"<slot\b", markup)),
        "scripts": len(scripts),
        "inline_scripts": sum("is:inline" in s.split(">", 1)[0] for s in scripts),
        "styles": len(styles),
        "global_styles": sum("is:global" in s.split(">", 1)[0] for s in styles),
        "markup_lines": len(markup.strip().splitlines()) if markup.strip() else 0,
        "uses": sorted(k for k in ("getStaticPaths", "getCollection", "Astro.glob", "import.meta.env", "define:vars", "set:html", "class:list")
                       if k in code or k in markup),
    }


def specifiers(code: str) -> list[str]:
    """Module specifiers of import statements and re-exports."""
    pattern = (r"""\b(?:import|export)\b[^'";]*?\bfrom\s*['"]([^'"]+)['"]"""
               r"""|\bimport\s*['"]([^'"]+)['"]"""
               r"""|\bimport\s*\(\s*['"]([^'"]+)['"]""")
    return sorted({g for match in re.findall(pattern, code) for g in match if g})


def code_facts(file: File) -> dict:
    """Returns the imports and the sorted export names of a module FILE."""
    text = file.text or ""
    names = re.findall(r"\bexport\s+(?:async\s+)?(?:const|let|var|function\*?|class|type|interface|enum)\s+([A-Za-z_$][\w$]*)", text)
    if re.search(r"\bexport\s+default\b", text):
        names.append("default")
    return {"imports": specifiers(text), "exports": sorted(set(names))}


# Returns TEXT without its /* */ and // comments.
def strip_scss_comments(text: str) -> str:
    text = re.sub(r"/\*.*?\*/", "", text, flags=re.S)
    return re.sub(r"(?m)(?<![:\"'(])//.*$", "", text)


def scss_facts(file: File) -> dict:
    """Returns the @use, @forward and @import targets and the classes of a stylesheet FILE."""
    text = strip_scss_comments(file.text or "")
    uses = re.findall(r"(?m)^\s*@(?:use|forward|import)\s+([^;]+);", text)
    classes: set[str] = set()
    for line in text.splitlines():
        s = line.strip()
        if s.endswith(("{", ",")) and not s.startswith(("@", "$", "%")) and "#{" not in s:
            classes.update(re.findall(r"\.([A-Za-z_][\w-]*)", s))
    return {
        "uses": [u.strip() for u in uses],
        "variables": sorted(set(re.findall(r"(?m)^\$([\w-]+)\s*:", text))),
        "mixins": sorted(set(re.findall(r"@mixin\s+([\w-]+)", text))),
        "functions": sorted(set(re.findall(r"@function\s+([\w-]+)", text))),
        "placeholders": sorted(set(re.findall(r"(?m)^\s*%([\w-]+)", text))),
        "classes": sorted(classes),
    }


# Returns the keys of FILE's front matter, in order.
def frontmatter_keys(file: File) -> list[str]:
    match = re.match(r"---[ \t]*\n(.*?)\n---", (file.text or "").lstrip("\ufeff"), re.S)
    return re.findall(r"(?m)^([A-Za-z_][\w-]*)\s*:", match.group(1)) if match else []


# ---- import resolution

def strip_json_comments(text: str) -> str:
    """Returns TEXT without // and /* */ comments and trailing commas, so json.loads can read it."""
    text = re.sub(r"(?m)^\s*//.*$", "", text)
    text = re.sub(r"/\*.*?\*/", "", text, flags=re.S)
    return re.sub(r",(\s*[}\]])", r"\1", text)


def alias_target(base: str, target: str) -> str:
    """A `paths` target as a tree-relative prefix; a target that ends in a slash keeps it."""
    stem = target.rstrip("*")
    norm = posixpath.normpath(posixpath.join(base, stem))
    if norm == ".":
        return ""
    return norm + "/" if stem.endswith("/") else norm


def tsconfig_paths(tree: dict[str, File]) -> dict[str, list[str]]:
    """The `compilerOptions.paths` of tsconfig.json as {alias prefix: [target prefix]}; {} when absent or unparsable."""
    file = tree.get("tsconfig.json")
    if file is None or file.text is None:
        return {}
    try:
        data = json.loads(strip_json_comments(file.text))
    except json.JSONDecodeError:
        return {}
    options = data.get("compilerOptions", {})
    base = options.get("baseUrl", ".")
    out: dict[str, list[str]] = {}
    for alias, targets in options.get("paths", {}).items():
        out[alias.rstrip("*")] = [alias_target(base, str(t)) for t in targets]
    return out


def resolve(tree: dict[str, File], importer: str, spec: str, aliases: dict[str, list[str]]) -> str | None:
    """The tree path a specifier names, or None when no rule resolves it."""
    bases: list[str] = []
    if spec.startswith("."):
        bases.append(posixpath.normpath(posixpath.join(posixpath.dirname(importer), spec)))
    else:
        if importer.endswith((".scss", ".css")):
            # Sass resolves a bare specifier against the importing file's directory first.
            bases.append(posixpath.normpath(posixpath.join(posixpath.dirname(importer), spec)))
        for prefix, targets in aliases.items():
            if prefix and spec.startswith(prefix):
                bases.extend(t + spec[len(prefix):] for t in targets)
        if importer.endswith(".scss"):
            bases.append("src/styles/" + spec)
    for base in bases:
        base = posixpath.normpath(base)
        parts = base.rsplit("/", 1)
        head, name = (parts[0] + "/", parts[1]) if len(parts) == 2 else ("", parts[0])
        candidates = [base, f"{head}_{name}"]
        candidates += [base + e for e in RESOLVE_EXT] + [f"{head}_{name}{e}" for e in RESOLVE_EXT]
        candidates += [f"{base}/index{e}" for e in RESOLVE_EXT] + [f"{base}/_index{e}" for e in RESOLVE_EXT]
        for cand in candidates:
            if cand in tree:
                return cand
    return None


# ---- sections

# Returns section 1, the git facts.
def section_git(rows: list[tuple[str, str]]) -> list[str]:
    out = ["## 1 Git", "", "Read from the repository. Remote refs are the local copies; no fetch ran.", ""]
    return out + table(["key", "value"], [[k, v] for k, v in rows]) + [""]


def section_layout(tree: dict[str, File]) -> list[str]:
    """Returns section 2, files and bytes per top-level folder."""
    top: dict[str, list[File]] = {}
    for f in tree.values():
        top.setdefault(f.path.split("/")[0] if "/" in f.path else "(root files)", []).append(f)
    out = ["## 2 Layout", ""]
    rows = [[name, len(fs), sum(f.size for f in fs), sum(f.lines or 0 for f in fs)] for name, fs in sorted(top.items())]
    out += table(["top level", "files", "bytes", "text lines"], rows) + [""]
    exts: dict[str, list[File]] = {}
    for f in tree.values():
        exts.setdefault(kind_of(f.path), []).append(f)
    rows = [[k, len(fs), sum(f.size for f in fs), sum(f.lines or 0 for f in fs)] for k, fs in sorted(exts.items())]
    out += table(["extension", "files", "bytes", "text lines"], rows) + [""]
    big = sorted(tree.values(), key=lambda f: (-f.size, f.path))[:10]
    out += ["Largest files:", ""] + table(["path", "bytes"], [[f.path, f.size] for f in big]) + [""]
    return out


def section_package(tree: dict[str, File]) -> list[str]:
    """Returns section 3, package.json and its lockfile."""
    out = ["## 3 package.json and lockfile", ""]
    pkg = tree.get("package.json")
    if pkg is None or pkg.text is None:
        return out + ["package.json: absent.", ""]
    data = json.loads(pkg.text)
    lock_pkgs: dict = {}
    lock = tree.get("package-lock.json")
    lock_version = "absent"
    if lock is not None and lock.text is not None:
        ldata = json.loads(lock.text)
        lock_pkgs = ldata.get("packages", {})
        lock_version = str(ldata.get("lockfileVersion", "unknown"))
    scalars = [[k, json.dumps(data[k])] for k in ("name", "version", "private", "type", "packageManager", "engines", "browserslist", "workspaces", "overrides") if k in data]
    out += table(["field", "value"], scalars + [["package-lock.json lockfileVersion", lock_version]]) + [""]
    out += ["Scripts:", ""] + table(["script", "command"], [[k, v] for k, v in sorted(data.get("scripts", {}).items())]) + [""]
    for group in ("dependencies", "devDependencies", "peerDependencies", "optionalDependencies"):
        deps = data.get(group, {})
        if not deps:
            continue
        rows = []
        for name, rng in sorted(deps.items()):
            entry = lock_pkgs.get(f"node_modules/{name}")
            rows.append([name, rng, entry.get("version", "?") if entry else "not in lockfile"])
        out += [f"{group}:", ""] + table(["package", "declared", "locked"], rows) + [""]
    keys = sorted(set(data) - {"name", "version", "private", "type", "packageManager", "engines", "browserslist", "workspaces", "overrides", "scripts", "dependencies", "devDependencies", "peerDependencies", "optionalDependencies"})
    out += [f"Other top-level fields: {capped(keys)}", ""]
    return out


def section_config(tree: dict[str, File]) -> list[str]:
    """Returns section 4, the configuration files, printed when at most CONFIG_CAP bytes."""
    out = ["## 4 Configuration files", "", f"Printed when at most {CONFIG_CAP} bytes.", ""]
    paths = sorted(p for p in tree if CONFIG_RE.match(p))
    if not paths:
        return out + ["(none found)", ""]
    for p in paths:
        f = tree[p]
        out.append(f"### `{p}` ({f.size} bytes, {f.lines if f.lines is not None else '-'} lines, sha256 `{f.sha[:12]}`)")
        out.append("")
        if f.text is None or f.size > CONFIG_CAP:
            out += ["Not printed.", ""]
        else:
            out += ["````", f.text.rstrip("\n"), "````", ""]
    tool_cfg = [p for p in paths if re.fullmatch(r"(?:astro|vite)\.config\.\w+", p)]
    for p in tool_cfg:
        text = tree[p].text or ""
        keys = ("site", "base", "output", "trailingSlash", "adapter", "integrations", "build", "vite", "redirects", "server",
                "plugins", "resolve", "css", "define", "preview", "test")
        found = [k for k in keys if re.search(rf"(?m)^\s*{k}\s*:", text)]
        out += [f"`{p}` top-level keys found: {capped(found)}", ""]
    return out


def section_style(tree: dict[str, File], styles: dict[str, Style]) -> list[str]:
    """Returns section 5, the statement termination and indentation of the source files."""
    out = ["## 5 Source style", ""]
    out += [
        "Statement lines are counted by the rule in the header of site_inspect_report.py: a line starting with",
        "`import`, `export`, `const`, `let`, `var`, `return`, `throw` or `} from ` whose brackets balance and which does",
        "not end in a continuation character. Terminated means it ends in `;`.",
        "",
    ]
    rows = []
    for p in sorted(styles):
        s = styles[p]
        rows.append([p, s.terminated, s.unterminated, verdict(s), indent_unit(s), f"{s.single}/{s.double}"])
    out += table(["file", "terminated", "unterminated", "verdict", "indent", "import quotes single/double"], rows) + [""]
    total_t = sum(s.terminated for s in styles.values())
    total_u = sum(s.unterminated for s in styles.values())
    total_single = sum(s.single for s in styles.values())
    total_double = sum(s.double for s in styles.values())
    allstyle = Style(total_t, total_u, (), total_single, total_double,
                     tuple(w for s in styles.values() for w in s.space_widths), sum(s.tab_lines for s in styles.values()))
    out += [f"Total: {total_t} terminated, {total_u} unterminated, verdict {verdict(allstyle)}; indent {indent_unit(allstyle)}; import quotes {total_single} single, {total_double} double.", ""]
    samples = [(p, s.samples) for p, s in sorted(styles.items()) if s.samples]
    if samples:
        out += ["Unterminated statement lines (up to 3 per file):", ""]
        for p, lines in samples:
            for line in lines:
                out.append(f"- `{p}`: `{line}`")
        out.append("")
    tools = []
    for p in sorted(tree):
        if re.fullmatch(r"(?:\.prettierrc[\w.]*|prettier\.config\.\w+|eslint\.config\.\w+|\.eslintrc[\w.]*|\.editorconfig)", p):
            f = tree[p]
            semi = [ln.strip() for ln in (f.text or "").splitlines() if re.search(r"\bsemi\b", ln)]
            tools.append([p, f.size, "; ".join(semi) if semi else "no `semi` line"])
    out += ["Formatter and lint configuration:", ""]
    out += table(["file", "bytes", "`semi` lines"], tools) if tools else ["No prettier, eslint or editorconfig file is tracked."]
    pkg = tree.get("package.json")
    if pkg is not None and pkg.text is not None:
        data = json.loads(pkg.text)
        names = sorted(n for g in ("dependencies", "devDependencies") for n in data.get(g, {})
                       if re.search(r"prettier|eslint|biome|dprint|xo$", n))
        out += ["", f"Declared formatter or lint packages: {capped(names)}"]
    out.append("")
    return out


def section_astro(tree: dict[str, File], facts: dict[str, dict]) -> list[str]:
    """Returns section 6, the .astro files."""
    out = ["## 6 Astro files", ""]
    paths = sorted(p for p in facts if p.endswith(".astro"))
    if not paths:
        return out + ["No .astro file is tracked.", ""]
    rows = []
    for p in paths:
        f, a = tree[p], facts[p]
        rows.append([p, f.lines, a["markup_lines"], "yes" if a["props"] else "no", a["slots"],
                     f"{a['scripts']} ({a['inline_scripts']} inline)", f"{a['styles']} ({a['global_styles']} global)",
                     ", ".join(a["client"]) or "-"])
    out += table(["file", "lines", "markup lines", "Props", "slots", "script blocks", "style blocks", "client directives"], rows) + [""]
    for p in paths:
        a = facts[p]
        out += [f"### `{p}`", "", f"- imports: {capped(a['imports'])}", f"- components used: {capped(a['components'])}",
                f"- features: {capped(a['uses'])}", ""]
    return out


def section_modules(tree: dict[str, File], facts: dict[str, dict]) -> list[str]:
    """Returns section 7, the imports and exports of the TypeScript and JavaScript modules."""
    out = ["## 7 TypeScript and JavaScript modules", ""]
    paths = sorted(p for p in facts if Path(p).suffix.lower() in CODE_EXT)
    if not paths:
        return out + ["No module is tracked.", ""]
    rows = [[p, tree[p].lines, capped(facts[p]["imports"], 8), capped(facts[p]["exports"], 8)] for p in paths]
    return out + table(["file", "lines", "imports", "exports"], rows) + [""]


def section_scss(tree: dict[str, File], facts: dict[str, dict]) -> list[str]:
    """Returns section 8, the stylesheets."""
    out = ["## 8 Styles", ""]
    paths = sorted(p for p in facts if p.endswith((".scss", ".css")))
    if not paths:
        return out + ["No stylesheet is tracked.", ""]
    for p in paths:
        a = facts[p]
        out += [f"### `{p}` ({tree[p].lines} lines)", ""]
        out += [f"- loads: {capped(a['uses'])}", f"- variables: {capped(a['variables'])}",
                f"- mixins: {capped(a['mixins'])}; functions: {capped(a['functions'])}; placeholders: {capped(a['placeholders'])}",
                f"- classes defined: {capped(a['classes'])}", ""]
    return out


def section_imports(tree: dict[str, File], facts: dict[str, dict], aliases: dict[str, list[str]]) -> list[str]:
    """Returns the section that lists each file's importers and the imports that resolve to no file."""
    importers: dict[str, list[str]] = {}
    unresolved: list[tuple[str, str]] = []
    for p in sorted(facts):
        specs = list(facts[p].get("imports", []))
        if p.endswith(".scss"):
            for use in facts[p]["uses"]:
                m = re.match(r"""['"]([^'"]+)['"]""", use)
                if m and not m.group(1).startswith(("sass:", "http")):
                    specs.append(m.group(1))
        for spec in specs:
            if spec.startswith(("http:", "https:", "node:")):
                continue
            target = resolve(tree, p, spec, aliases)
            if target is None:
                if spec.startswith((".", "/")) or any(spec.startswith(a) for a in aliases if a) or p.endswith(".scss"):
                    unresolved.append((p, spec))
            else:
                importers.setdefault(target, []).append(p)
    out = ["## 9 Import graph", "", f"tsconfig `paths` aliases: {capped([k + ' -> ' + ','.join(v) for k, v in sorted(aliases.items())])}", ""]
    candidates = sorted(p for p in tree if p.startswith("src/") and p.endswith((".astro", ".ts", ".tsx", ".js", ".mjs", ".scss"))
                        and not p.startswith(("src/pages/", "src/content/")) and p not in ("src/styles/main.scss", "src/content.config.ts", "src/env.d.ts"))
    orphans = [p for p in candidates if p not in importers]
    out += [f"Files under `src/` (outside `pages/` and `content/`) that no tracked file imports: {capped(orphans)}", ""]
    rows = [[t, len(set(i)), capped(sorted(set(i)), 6)] for t, i in sorted(importers.items()) if t.startswith("src/")]
    out += ["Importers of each file under `src/`:", ""] + table(["file", "importers", "imported by"], rows) + [""]
    out += [f"Unresolved specifiers: {capped([f'{p} -> {s}' for p, s in sorted(set(unresolved))])}", ""]
    return out


def path_state(site: File | None, prof: File | None, counters: Counters) -> str:
    """Returns how the SITE file stands against the PROF file (absent, identical or different) and counts
    the comparison."""
    if site is None:
        return "absent in site"
    if prof is None:
        return "absent in profile"
    counters.compared += 1
    if site.sha == prof.sha:
        return "identical"
    if site.text is not None and prof.text is not None:
        n = changed_lines(prof.text, site.text)
        return "identical after normalization" if n == 0 else f"differs ({n} changed lines)"
    return "differs (binary)"


# Returns the manifest's always_copy, hand_authored, markers, required and packs entries, with any
# entry of the wrong type left out.
def manifest_sets(manifest: dict) -> dict:
    return {
        "always_copy": [p for p in manifest.get("always_copy", []) if isinstance(p, str)],
        "hand_authored": [p for p in manifest.get("hand_authored", []) if isinstance(p, str)],
        "markers": manifest.get("structural_markers", {}) if isinstance(manifest.get("structural_markers"), dict) else {},
        "required": manifest.get("required_lines", {}) if isinstance(manifest.get("required_lines"), dict) else {},
        "packs": manifest.get("packs", {}) if isinstance(manifest.get("packs"), dict) else {},
    }


def section_manifest(tree: dict[str, File], own: Profile, counters: Counters) -> list[str]:
    """Returns section 10, the profile's manifest and the state of each path it lists."""
    ms = manifest_sets(own.manifest)
    known = {"always_copy", "hand_authored", "structural_markers", "required_lines", "packs"}
    out = [f"## 10 Manifest of profile `{own.name}`", "", "Manifest as read:", "", "````json", json.dumps(own.manifest, indent=2, sort_keys=True), "````", ""]
    out += [f"Manifest keys not interpreted here: {capped(sorted(set(own.manifest) - known))}", ""]
    rows = [[p, path_state(tree.get(p), own.files.get(p), counters)] for p in ms["always_copy"]]
    out += ["`always_copy`:", ""] + (table(["path", "state against the profile copy"], rows) if rows else ["(none)"]) + [""]
    rows = [[p, "present" if p in tree else "absent"] for p in ms["hand_authored"]]
    out += ["`hand_authored`:", ""] + (table(["path", "in site"], rows) if rows else ["(none)"]) + [""]
    rows = []
    for p, marker in sorted(ms["markers"].items()):
        f = tree.get(p)
        rows.append([p, marker, "absent" if f is None else ("found" if f.text and marker in f.text else "not found")])
    out += ["`structural_markers`:", ""] + (table(["path", "marker", "result"], rows) if rows else ["(none)"]) + [""]
    rows = []
    for p, lines in sorted(ms["required"].items()):
        f = tree.get(p)
        have = set((f.text or "").splitlines()) if f else set()
        for line in lines if isinstance(lines, list) else []:
            rows.append([p, line, "absent file" if f is None else ("present" if line in have else "missing")])
    out += ["`required_lines`:", ""] + (table(["path", "line", "state"], rows) if rows else ["(none)"]) + [""]
    named = set(ms["always_copy"]) | set(ms["hand_authored"]) | set(ms["markers"]) | set(ms["required"])
    for pack in ms["packs"].values():
        if isinstance(pack, dict):
            named |= set(pack.get("files", [])) | set(pack.get("seed", []))
    unnamed = [p for p in sorted(tree) if p not in named]
    top = Counter(p.split("/")[0] if "/" in p else "(root files)" for p in unnamed)
    out += [f"Tracked files the manifest does not name: {len(unnamed)} of {len(tree)}.", ""]
    out += table(["top level", "files not named"], [[k, v] for k, v in sorted(top.items())]) + [""]
    return out


DIFF_CAP = 60


def diff_block(path: str, prof: File, site: File) -> list[str]:
    """A fenced unified diff of the normalized texts, profile to project."""
    lines = list(difflib.unified_diff(normalize(prof.text or "").splitlines(), normalize(site.text or "").splitlines(),
                                      fromfile=f"profile/{path}", tofile=f"project/{path}", lineterm="", n=1))
    return [f"#### `{path}`", "", "````diff", *lines, "````", ""]


def section_profiles(tree: dict[str, File], profiles: list[Profile], counters: Counters) -> list[str]:
    """Returns section 11, every profile's files against the project."""
    out = ["## 11 Every profile against the project", "",
           "For each profile directory: the profile files whose path exists in the project, and their state.",
           f"A differing text file with at most {DIFF_CAP} changed lines is shown as a diff, profile to project; a pair shown for an earlier profile is not repeated.", ""]
    shown: set[tuple[str, str]] = set()
    for prof in profiles:
        shared = sorted(p for p in prof.files if p in tree)
        states = {p: path_state(tree[p], prof.files[p], counters) for p in shared}
        same = [p for p, s in states.items() if s.startswith("identical")]
        diff = [p for p in shared if p not in same]
        out += [f"### `{prof.name}`", "", f"{len(prof.files)} profile files; {len(shared)} exist in the project at the same path; {len(same)} identical, {len(diff)} differ.", ""]
        if diff:
            out += table(["path", "state"], [[p, states[p]] for p in diff[:LIST_CAP]]) + [""]
            if len(diff) > LIST_CAP:
                out += [f"(+{len(diff) - LIST_CAP} more)", ""]
        for p in diff:
            site, pf = tree[p], prof.files[p]
            if site.text is None or pf.text is None or changed_lines(pf.text, site.text) > DIFF_CAP or (p, pf.sha) in shown:
                continue
            shown.add((p, pf.sha))
            out += diff_block(p, pf, site)
    return out


def section_packs(tree: dict[str, File], profiles: list[Profile], counters: Counters) -> list[str]:
    """Returns section 12, every profile's pack files against the project."""
    out = ["## 12 Pack files against the project", "",
           "For each pack file of each profile: the state of the same path in the project, and the project files that share its base name (extension removed) at another path.", ""]
    stems: dict[str, list[str]] = {}
    for p in tree:
        stems.setdefault(Path(p).stem, []).append(p)
    any_pack = False
    for prof in profiles:
        for name, pack in sorted(manifest_sets(prof.manifest)["packs"].items()):
            if not isinstance(pack, dict):
                continue
            any_pack = True
            rows = []
            for kind in ("files", "seed"):
                for p in pack.get(kind, []):
                    others = sorted(s for s in stems.get(Path(p).stem, []) if s != p)
                    rows.append([kind, p, path_state(tree.get(p), prof.files.get(p), counters), capped(others, 4)])
            out += [f"### `{prof.name}` pack `{name}`", ""] + table(["role", "path", "same path in project", "same base name elsewhere"], rows) + [""]
    if not any_pack:
        out += ["No profile defines a pack.", ""]
    return out


def section_stack(tree: dict[str, File], facts: dict[str, dict]) -> list[str]:
    """Returns section 13, the rendering stack the project declares."""
    out = ["## 13 Rendering stack", ""]
    pkg = tree.get("package.json")
    data = json.loads(pkg.text) if pkg is not None and pkg.text else {}
    declared = {**data.get("dependencies", {}), **data.get("devDependencies", {})}
    names = sorted(n for n in declared if re.search(r"react|preact|vue|svelte|solid|lit|alpine|astro|sass|typescript", n))
    out += [f"Declared packages that name a framework, Astro, Sass or TypeScript: {capped([f'{n} {declared[n]}' for n in names])}", ""]
    cfg = next((tree[p] for p in sorted(tree) if re.fullmatch(r"(?:astro|vite)\.config\.\w+", p)), None)
    if cfg is not None and cfg.text:
        out += [f"Imports in `{cfg.path}`: {capped(specifiers(cfg.text))}", ""]
    framework_ext = (".tsx", ".jsx", ".vue", ".svelte")
    held = sorted(p for p in tree if p.endswith(framework_ext))
    out += [f"Tracked framework component files ({', '.join(framework_ext)}): {capped(held)}", ""]
    importing = sorted(p for p, a in facts.items() if any(s.endswith(framework_ext) for s in a.get("imports", [])))
    out += [f"Files that import a framework component: {capped(importing)}", ""]
    ts = tree.get("tsconfig.json")
    if ts is not None and ts.text:
        out += [f"`jsx` setting lines in tsconfig.json: {capped([ln.strip() for ln in ts.text.splitlines() if 'jsx' in ln])}", ""]
    return out


def section_files(tree: dict[str, File]) -> list[str]:
    """Returns section 14, the tracked files by top-level folder."""
    out = ["## 14 Tracked files", "", "The same list, with every file, is in the `_files.tsv` next to this report.", ""]
    groups: dict[str, list[File]] = {}
    for f in tree.values():
        groups.setdefault(f.path.split("/")[0] if "/" in f.path else "(root files)", []).append(f)
    for name, fs in sorted(groups.items()):
        out += [f"### {name} ({len(fs)})", ""]
        out += table(["path", "bytes", "lines", "sha256"], [[f.path, f.size, "-" if f.lines is None else f.lines, f.sha[:12]] for f in sorted(fs, key=lambda x: x.path)]) + [""]
    return out


def main() -> int:
    """Reads the archive and facts named on the command line, writes the report and returns 0."""
    ap = argparse.ArgumentParser()
    ap.add_argument("-p", "--project", required=True)
    ap.add_argument("-P", "--profile", required=True)
    ap.add_argument("-a", "--archive", required=True, type=Path)
    ap.add_argument("-g", "--git", required=True, type=Path)
    ap.add_argument("-R", "--profiles-root", required=True, type=Path)
    ap.add_argument("-o", "--out", required=True, type=Path)
    args = ap.parse_args()

    counters = Counters()
    tree = load_tree(args.archive, counters)
    profiles = load_profiles(args.profiles_root, counters)
    own = next((p for p in profiles if p.name == args.profile), None)
    if own is None:
        sys.exit(f"ERROR: profile {args.profile} has no manifest.json under {args.profiles_root}")
    git_rows = read_git(args.git)
    aliases = tsconfig_paths(tree)

    styles: dict[str, Style] = {}
    facts: dict[str, dict] = {}
    for p, f in sorted(tree.items()):
        if f.text is None:
            continue
        segs = js_segments(f)
        if segs:
            styles[p] = measure(segs)
        ext = Path(p).suffix.lower()
        if ext == ".astro":
            facts[p] = astro_facts(f)
        elif ext in CODE_EXT:
            facts[p] = code_facts(f)
        elif ext in (".scss", ".css"):
            facts[p] = scss_facts(f)
    head = dict(git_rows).get("head", "?")

    out = [f"# {args.project} inventory", "",
           f"- project: `{args.project}`", f"- profile: `{args.profile}`", f"- commit: `{head}` (committed HEAD; an uncommitted change is not in this report)",
           f"- profiles read: {', '.join(f'`{p.name}`' for p in profiles)}", ""]
    out += section_git(git_rows) + section_layout(tree) + section_package(tree) + section_config(tree)
    out += section_style(tree, styles) + section_astro(tree, facts) + section_modules(tree, facts) + section_scss(tree, facts)
    out += section_imports(tree, facts, aliases) + section_manifest(tree, own, counters) + section_profiles(tree, profiles, counters)
    out += section_packs(tree, profiles, counters) + section_stack(tree, facts) + section_files(tree)

    args.out.mkdir(parents=True, exist_ok=True)
    (args.out / f"{args.project}_inventory.md").write_text("\n".join(out) + "\n", encoding="utf-8")
    rows = ["\t".join((f.path, str(f.size), "" if f.lines is None else str(f.lines), kind_of(f.path), f.sha)) for f in sorted(tree.values(), key=lambda x: x.path)]
    (args.out / f"{args.project}_files.tsv").write_text("\n".join(rows) + "\n", encoding="utf-8")

    print(f"files read:                {counters.files}")
    print(f"text files:                {counters.text}")
    print(f"binary files:              {counters.binary} (hashed, not read)")
    print(f"oversize text files:       {counters.oversize} (hashed, not read; over {TEXT_CAP} bytes)")
    print(f"symlinks skipped:          {counters.symlinks}")
    print(f"profiles read:             {counters.profiles}")
    print(f"profile paths compared:    {counters.compared}")
    print(f"source files measured:     {len(styles)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
