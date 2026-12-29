#!/usr/bin/env python3
"""Grouping, comparison and report helper for shared_audit.sh.

Reads the TSV files that `shared_audit.sh inventory` writes and writes the
`files`, `diverge`, `config` and `report` outputs. `files` and `report` read no project
and run no git command, so their output is a pure function of the input files.
`diverge` and `config` run `git show` on committed blobs (read-only); a second
run over the same commits is byte-identical.

Input files (tab separated, no header, sorted by the caller):
  inventory.tsv  project, path, size, sha256, normalized sha256
  tools.tsv      project, profile, typescript declared, typescript installed,
                 sass declared, sass installed, @fontsource/oxygen declared
  manifests.tsv  profile, always_copy path

A project named `profile:<name>` is a profile directory of web-toolkit, not a
site. Its files are listed so a file held in two profiles is visible.

Not covered, by design: comment-only differences. The normalization is line
endings, trailing whitespace and trailing blank lines; the `scss` and `ts`
phases handle comments and syntax.
"""
import argparse
import difflib
import re
import subprocess
import sys
from pathlib import Path
from typing import Callable, NamedTuple

if sys.version_info < (3, 10):
    sys.exit(f"ERROR: Python 3.10+ required (current: {sys.version.split()[0]})")

PROFILE_PREFIX = "profile:"
PHASES_PENDING = ("scss", "tokens", "ts", "deps", "docs", "scripts", "dom")
# Files whose meaning is a set of lines: the config phase lists each line with
# the projects that hold it.
LINE_SET_FILES = (".gitignore",)
PROFILES_REL = "configs/base/profiles"
DIFF_LINE_CAP = 400
NEAR_LIMIT = 20  # report rows with at most this many changed lines
NEAR_DIFF_LIMIT = 12  # near.diff holds variants with at most this many changed lines
NEAR_LAYERS = ("L2 library", "L3 styles", "L4 modules")
LITERAL = re.compile(
    r"'(?:\\.|[^'\\\n])*'|\"(?:\\.|[^\"\\\n])*\"|`(?:\\.|[^`\\])*`"
    r"|#[0-9a-fA-F]{3,8}\b|(?<![\w$-])\d+(?:\.\d+)?[a-z%]*"
)


class Row(NamedTuple):
    project: str
    path: str
    size: int
    sha: str
    nsha: str


class Group(NamedTuple):
    gid: str
    status: str
    layer: str
    projects: tuple[str, ...]
    sites: tuple[str, ...]
    profiles: tuple[str, ...]
    covered: int
    size: int
    variants: int
    members: tuple[tuple[str, str], ...]


def read_tsv(path: Path, columns: int) -> list[list[str]]:
    """Return the rows of a TSV file; every row must have exactly `columns` fields."""
    rows: list[list[str]] = []
    for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        fields = line.split("\t")
        if len(fields) != columns:
            sys.exit(f"ERROR: {path}:{number}: expected {columns} fields, found {len(fields)}")
        rows.append(fields)
    return rows


# Returns the rows of the inventory TSV at PATH.
def read_inventory(path: Path) -> list[Row]:
    return [Row(f[0], f[1], int(f[2]), f[3], f[4]) for f in read_tsv(path, 5)]


def read_manifests(path: Path) -> dict[str, set[str]]:
    """Return {profile: set of always_copy paths}."""
    result: dict[str, set[str]] = {}
    for profile, copied in read_tsv(path, 2):
        result.setdefault(profile, set()).add(copied)
    return result


def read_profiles(path: Path) -> dict[str, str]:
    """Return {project: profile} from tools.tsv."""
    return {f[0]: f[1] for f in read_tsv(path, 7)}


def layer_of(path: str) -> str:
    """Classify a path into the plan's layers (section 2 of the audit plan)."""
    name = path.rsplit("/", 1)[-1]
    if path.startswith("src/styles/utilities/") or path.startswith("src/styles/base/"):
        return "L2 library"
    if path == "scripts/check_styles.py":
        return "L1 config"
    if path.startswith("src/styles/"):
        return "L3 styles"
    if path.startswith("src/") and path.endswith((".ts", ".tsx")):
        return "L4 modules"
    if name == "package.json":
        return "L5 packages"
    if path.startswith("docs/"):
        return "L6 docs"
    if "/" not in path or path.startswith((".github/", "scripts/")):
        return "L1 config"
    return "other"


# Returns True when PROJECT names a profile rather than a site.
def is_profile(project: str) -> bool:
    return project.startswith(PROFILE_PREFIX)


def build_groups(
    rows: list[Row],
    profile_of: dict[str, str],
    manifests: dict[str, set[str]],
    normalized: bool,
) -> list[Group]:
    """Group files held by 2 or more projects.

    With normalized=False the key is the sha256 and every member is
    byte-identical. With normalized=True the key is the normalized hash and only
    groups with 2 or more distinct sha256 values are returned (whitespace-only
    differences). Empty files are skipped.
    """
    buckets: dict[str, list[Row]] = {}
    for row in rows:
        if row.size == 0:
            continue
        buckets.setdefault(row.nsha if normalized else row.sha, []).append(row)
    groups: list[Group] = []
    for key, members in buckets.items():
        projects = tuple(sorted({m.project for m in members}))
        if len(projects) < 2:
            continue
        variants = len({m.sha for m in members})
        if normalized and variants < 2:
            continue
        sites = tuple(p for p in projects if not is_profile(p))
        profiles = tuple(p for p in projects if is_profile(p))
        covered = len({
            m.project for m in members
            if not is_profile(m.project) and m.path in manifests.get(profile_of.get(m.project, ""), set())
        })
        in_manifest = covered == len(sites)
        if not sites:
            status = "profile-duplicate"
        elif in_manifest:
            status = "shared"
        else:
            status = "candidate"
        first = min(members, key=lambda m: (m.project, m.path))
        groups.append(
            Group(
                gid=key[:12],
                status=status,
                layer=layer_of(first.path),
                projects=projects,
                sites=sites,
                profiles=profiles,
                covered=covered,
                size=first.size,
                variants=variants,
                members=tuple(sorted((m.project, m.path) for m in members)),
            )
        )
    groups.sort(key=lambda g: (-len(g.projects), -g.size * (len(g.sites) - 1 if g.sites else 0), g.gid))
    return groups


def retired_bytes(group: Group) -> int:
    """Bytes a move to the profile retires: one copy per site beyond the first."""
    return group.size * max(len(group.sites) - 1, 0) if group.sites else 0


# Returns GROUP's members as `project:path`, joined by `|`.
def members_text(group: Group) -> str:
    return "|".join(f"{project}:{path}" for project, path in group.members)


def write_files(out_dir: Path, exact: list[Group], normalized: list[Group]) -> None:
    """Writes the tab-separated group tables for EXACT and NORMALIZED into OUT_DIR."""
    lines = [
        "\t".join(
            (g.gid, g.status, g.layer, str(len(g.sites)), str(g.covered), str(len(g.profiles)), str(g.size),
             str(retired_bytes(g)), ",".join(g.projects), members_text(g))
        )
        for g in exact
    ]
    (out_dir / "files_exact.tsv").write_text("".join(f"{line}\n" for line in lines), encoding="utf-8")
    lines = [
        "\t".join(
            (g.gid, g.layer, str(len(g.projects)), str(g.variants), ",".join(g.projects), members_text(g))
        )
        for g in normalized
    ]
    (out_dir / "files_normalized.tsv").write_text("".join(f"{line}\n" for line in lines), encoding="utf-8")


def where(group: Group) -> str:
    """Render a group's members: one path when every member shares it."""
    paths = {path for _, path in group.members}
    if len(paths) == 1:
        return f"`{next(iter(paths))}` in {', '.join(group.projects)}"
    return "; ".join(f"`{project}:{path}`" for project, path in group.members)


def render_report(
    exact: list[Group],
    normalized: list[Group],
    tools: list[list[str]],
    site_count: int,
    profile_count: int,
    diverge: list[list[str]] | None = None,
) -> str:
    """Returns the lines of the markdown report for the given groups, tools and counts."""
    candidates = [g for g in exact if g.status == "candidate"]
    duplicates = [g for g in exact if len(g.profiles) >= 2]
    shared = [g for g in exact if g.status == "shared"]
    out: list[str] = ["# Shared candidates", ""]
    out.append(
        f"Read from the committed `HEAD` of {site_count} projects and {profile_count} profile "
        "directories. Phases `files`, `diverge`, `config` and `report`; "
        f"not yet implemented: {', '.join(PHASES_PENDING)}."
    )
    out += ["", "## Tool inventory", ""]
    out.append("| Project | Profile | typescript declared | typescript installed | sass declared | sass installed | @fontsource/oxygen |")
    out.append("|---|---|---|---|---|---|---|")
    for fields in tools:
        out.append("| " + " | ".join(f"`{f}`" if i else f for i, f in enumerate(fields)) + " |")
    out += ["", "`-` means not declared or not installed in the working tree.", ""]
    out.append("## Counts")
    out.append("")
    out.append("| Class | Groups |")
    out.append("|---|---|")
    out.append(f"| Identical, already in the profile manifest (`shared`) | {len(shared)} |")
    out.append(f"| Identical in 2 or more sites, not in the manifest (`candidate`) | {len(candidates)} |")
    out.append(f"| Held by 2 or more profile directories, with or without sites | {len(duplicates)} |")
    out.append(f"| Identical after whitespace normalization only | {len(normalized)} |")
    for title, groups, columns in (
        ("Candidates: identical files", candidates, ("id", "layer", "sites", "in manifest", "retired bytes", "where")),
        ("Files held by 2 or more profile directories", duplicates, ("id", "layer", "profiles", "bytes", "where")),
    ):
        out += ["", f"## {title}", ""]
        if not groups:
            out += ["None.", ""]
            continue
        out.append("| " + " | ".join(columns) + " |")
        out.append("|" + "---|" * len(columns))
        for g in groups:
            if title.startswith("Candidates"):
                count, number = len(g.sites), retired_bytes(g)
                out.append(f"| `{g.gid}` | {g.layer} | {count} | {g.covered}/{len(g.sites)} | {number} | {where(g)} |")
            else:
                count, number = len(g.profiles), g.size * (len(g.profiles) - 1)
                out.append(f"| `{g.gid}` | {g.layer} | {count} | {number} | {where(g)} |")
    out += ["", "## Candidates: identical after whitespace normalization", ""]
    if not normalized:
        out += ["None.", ""]
    else:
        out.append("| id | layer | projects | byte variants | where |")
        out.append("|---|---|---|---|---|")
        for g in normalized:
            out.append(f"| `{g.gid}` | {g.layer} | {len(g.projects)} | {g.variants} | {where(g)} |")
        out.append("")
    out += render_diverge(diverge)
    out.append(
        "Each row is a measurement, not a decision. A candidate moves to the profile only "
        "after the owner accepts it."
    )
    return "\n".join(out) + "\n"


class Variant(NamedTuple):
    sha: str
    projects: tuple[str, ...]


class Distance(NamedTuple):
    projects: tuple[str, ...]
    changed: int       # added plus removed lines against the reference
    literal_only: bool  # equal to the reference once literals are abstracted


class Divergence(NamedTuple):
    path: str
    layer: str
    nprojects: int
    variants: tuple[Variant, ...]
    kind: str          # "literal-only" (all variants), "mixed" (some) or "structural"
    min_changed: int   # changed lines of the variant nearest the reference
    max_changed: int   # changed lines of the variant furthest from the reference
    distances: tuple[Distance, ...]
    diff_text: str
    near_text: str     # diffs of the variants within NEAR_DIFF_LIMIT changed lines, 1 line of context


Loader = Callable[[str, str], "str | None"]


def abstract_literals(text: str) -> str:
    """Replace string, hex-color and number literals with one marker."""
    return LITERAL.sub("§", text)


def changed_lines(reference: str, other: str) -> int:
    """Count added and removed lines between two texts."""
    diff = difflib.unified_diff(reference.splitlines(), other.splitlines(), lineterm="", n=0)
    return sum(1 for line in diff if line[:1] in "+-" and line[:3] not in ("+++", "---"))


def build_divergences(rows: list[Row], load: Loader) -> list[Divergence]:
    """Compare every path that 2 or more projects hold with different bytes.

    The reference is the variant held by the most projects (ties: the one whose
    first project name sorts first). A variant is `literal-only` when it equals
    the reference after string, hex-color and number literals are replaced by one
    marker; this marks a file that differs only in values a token could carry.
    Each variant keeps its own distance to the reference, so a near variant is
    not hidden by a far one. A file that is not UTF-8 text is skipped.
    """
    by_path: dict[str, dict[str, list[str]]] = {}
    for row in rows:
        if row.size == 0:
            continue
        by_path.setdefault(row.path, {}).setdefault(row.sha, []).append(row.project)
    results: list[Divergence] = []
    for path, shas in by_path.items():
        projects = {p for members in shas.values() for p in members}
        if len(shas) < 2 or len(projects) < 2:
            continue
        ordered = sorted(
            (Variant(sha, tuple(sorted(members))) for sha, members in shas.items()),
            key=lambda v: (-len(v.projects), v.projects[0]),
        )
        reference = load(ordered[0].projects[0], path)
        if reference is None:
            continue
        distances: list[Distance] = []
        parts: list[str] = []
        near_parts: list[str] = []
        usable = True
        for variant in ordered[1:]:
            text = load(variant.projects[0], path)
            if text is None:
                usable = False
                break
            distances.append(Distance(
                variant.projects,
                changed_lines(reference, text),
                abstract_literals(reference) == abstract_literals(text),
            ))
            diff = list(difflib.unified_diff(
                reference.splitlines(), text.splitlines(), lineterm="",
                fromfile="reference: " + ",".join(ordered[0].projects),
                tofile="variant: " + ",".join(variant.projects),
            ))
            if len(diff) > DIFF_LINE_CAP:
                diff = diff[:DIFF_LINE_CAP] + [f"... truncated at {DIFF_LINE_CAP} lines"]
            parts.append("\n".join(diff))
            if distances[-1].changed <= NEAR_DIFF_LIMIT:
                near_parts.append("\n".join(difflib.unified_diff(
                    reference.splitlines(), text.splitlines(), lineterm="", n=1,
                    fromfile="reference: " + ",".join(ordered[0].projects),
                    tofile="variant: " + ",".join(variant.projects),
                )))
        if not usable:
            continue
        literal = [d.literal_only for d in distances]
        kind = "literal-only" if all(literal) else "mixed" if any(literal) else "structural"
        counts = [d.changed for d in distances]
        results.append(Divergence(path, layer_of(path), len(projects), tuple(ordered), kind,
                                  min(counts), max(counts), tuple(distances), "\n\n".join(parts) + "\n",
                                  "\n\n".join(near_parts)))
    results.sort(key=lambda d: (-d.nprojects, d.path))
    return results


# Returns PATH with each `/` replaced by `__`, for use in a file name.
def slug(path: str) -> str:
    return path.replace("/", "__")


def write_diverge(out_dir: Path, results: list[Divergence]) -> None:
    """Write diverge.tsv and one diff file per path under diverge/.

    Only *.diff files inside the output's own diverge/ directory are removed
    before writing, so a stale diff of a path that no longer diverges is gone.
    """
    diff_dir = out_dir / "diverge"
    diff_dir.mkdir(exist_ok=True)
    for old in diff_dir.glob("*.diff"):
        old.unlink()
    lines = []
    for d in results:
        others = ";".join(
            f"{','.join(x.projects)}={x.changed}{'L' if x.literal_only else ''}" for x in d.distances
        )
        lines.append("\t".join((d.path, d.layer, str(d.nprojects), str(len(d.variants)), d.kind,
                                str(d.min_changed), str(d.max_changed),
                                ",".join(d.variants[0].projects), others)))
        (diff_dir / f"{slug(d.path)}.diff").write_text(d.diff_text, encoding="utf-8")
    (out_dir / "diverge.tsv").write_text("".join(f"{line}\n" for line in lines), encoding="utf-8")
    near = [f"=== {d.path}\n{d.near_text}\n" for d in results if d.near_text and d.layer in NEAR_LAYERS]
    (out_dir / "near.diff").write_text("\n".join(near), encoding="utf-8")


class LineSet(NamedTuple):
    path: str
    holders: tuple[str, ...]
    lines: tuple[tuple[str, tuple[str, ...]], ...]  # (line, projects), most shared first


def build_line_sets(rows: list[Row], load: Loader) -> list[LineSet]:
    """For each line-set file, list every non-blank line with the projects that hold it.

    A project whose file cannot be read as UTF-8 text is not a holder. Lines are
    compared after trailing whitespace is removed.
    """
    result: list[LineSet] = []
    for path in LINE_SET_FILES:
        present: dict[str, list[str]] = {}
        holders: list[str] = []
        for project in sorted({r.project for r in rows if r.path == path}):
            text = load(project, path)
            if text is None:
                continue
            holders.append(project)
            seen: set[str] = set()
            for raw in text.splitlines():
                line = raw.rstrip()
                if line and line not in seen:
                    seen.add(line)
                    present.setdefault(line, []).append(project)
        if holders:
            ordered = sorted(present.items(), key=lambda item: (-len(item[1]), item[0]))
            result.append(LineSet(path, tuple(holders), tuple((line, tuple(p)) for line, p in ordered)))
    return result


def render_line_sets(sets: list[LineSet]) -> str:
    """Return config_lines.md: lines held by every holder, then lines held by some."""
    out = ["# Line-set files", "",
           "Each non-blank line of a file, with the projects that hold it. Source: committed HEAD.", ""]
    for entry in sets:
        total = len(entry.holders)
        everywhere = [line for line, projects in entry.lines if len(projects) == total]
        some = [(line, projects) for line, projects in entry.lines if len(projects) != total]
        out += [f"## `{entry.path}`", "", f"Held by {total}: {', '.join(entry.holders)}", "",
                f"### In all {total} ({len(everywhere)} lines)", ""]
        out += [f"- `{line}`" for line in everywhere] or ["none"]
        out += ["", f"### In some ({len(some)} lines)", "", "| line | holders | projects |", "|---|---|---|"]
        for line, projects in some:
            out.append(f"| `{line.replace('|', chr(92) + '|')}` | {len(projects)} of {total} | {', '.join(projects)} |")
        out.append("")
    return "\n".join(out)


def write_line_sets(out_dir: Path, sets: list[LineSet]) -> None:
    """Writes config_lines.tsv and config_lines.md for SETS into OUT_DIR."""
    lines = [f"{e.path}\t{line}\t{len(projects)}\t{len(e.holders)}\t{','.join(projects)}"
             for e in sets for line, projects in e.lines]
    (out_dir / "config_lines.tsv").write_text("".join(f"{x}\n" for x in lines), encoding="utf-8")
    (out_dir / "config_lines.md").write_text(render_line_sets(sets) + "\n", encoding="utf-8")


def make_loader(root: Path, toolkit: Path) -> Loader:
    """Return a loader that reads a committed blob as UTF-8 text, or None."""
    cache: dict[tuple[str, str], str | None] = {}

    def load(project: str, path: str) -> str | None:
        """Returns the text of PATH in PROJECT as committed at HEAD, cached by (project, path)."""
        key = (project, path)
        if key not in cache:
            if is_profile(project):
                repo, spec = toolkit, f"HEAD:{PROFILES_REL}/{project[len(PROFILE_PREFIX):]}/{path}"
            else:
                repo, spec = root / project, f"HEAD:{path}"
            done = subprocess.run(["git", "-C", str(repo), "show", spec], capture_output=True, check=False)
            try:
                cache[key] = done.stdout.decode("utf-8") if done.returncode == 0 else None
            except UnicodeDecodeError:
                cache[key] = None
        return cache[key]

    return load


def render_diverge(rows: list[list[str]] | None) -> list[str]:
    """Render the same-path-different-content section from diverge.tsv rows."""
    out = ["", "## Same path, different content", ""]
    if rows is None:
        return out + ["Not run. Run `shared_audit.sh diverge`.", ""]
    shown = [r for r in rows if r[4] != "structural" or int(r[5]) <= NEAR_LIMIT]
    out.append(
        f"{len(rows)} paths are held by 2 or more projects with different bytes; the table lists "
        f"those with a variant that differs only in literals or in at most {NEAR_LIMIT} changed lines "
        "from the reference. In `other variants`, `=N` is the changed lines against the reference and "
        "`L` marks a variant that differs only in literals. The complete list is `diverge.tsv`; "
        "each diff is under `diverge/`."
    )
    out.append("")
    if not shown:
        return out + ["None.", ""]
    out.append("| path | layer | projects | variants | kind | nearest | farthest | reference held by | other variants |")
    out.append("|---|---|---|---|---|---|---|---|---|")
    for r in shown:
        out.append(f"| `{r[0]}` | {r[1]} | {r[2]} | {r[3]} | {r[4]} | {r[5]} | {r[6]} | {r[7]} | {r[8]} |")
    out.append("")
    return out


def write_report_tsv(out_dir: Path, exact: list[Group], normalized: list[Group]) -> None:
    """Writes the report table of EXACT and NORMALIZED groups into OUT_DIR, leaving out shared groups
    held by fewer than two profiles."""
    lines = ["\t".join(("id", "class", "status", "layer", "projects", "retired_bytes", "members"))]
    for g in exact:
        if g.status == "shared" and len(g.profiles) < 2:
            continue
        lines.append("\t".join((g.gid, "identical", g.status, g.layer, str(len(g.projects)),
                                str(retired_bytes(g)), members_text(g))))
    for g in normalized:
        lines.append("\t".join((g.gid, "identical-whitespace", "candidate", g.layer, str(len(g.projects)),
                                "0", members_text(g))))
    (out_dir / "shared_candidates.tsv").write_text("".join(f"{line}\n" for line in lines), encoding="utf-8")


def load(args: argparse.Namespace) -> tuple[list[Group], list[Group], list[list[str]]]:
    """Reads the inventory files in args.dir; returns the exact groups, the normalized groups and the
    tools rows."""
    in_dir = Path(args.dir)
    rows = read_inventory(in_dir / "inventory.tsv")
    tools = read_tsv(in_dir / "tools.tsv", 7)
    manifests = read_manifests(in_dir / "manifests.tsv")
    profile_of = read_profiles(in_dir / "tools.tsv")
    exact = build_groups(rows, profile_of, manifests, normalized=False)
    normalized = build_groups(rows, profile_of, manifests, normalized=True)
    return exact, normalized, tools


def main() -> int:
    """Runs the command named on the command line (files, diverge, config or report) and returns its exit
    status."""
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("command", choices=("files", "diverge", "config", "report"))
    parser.add_argument("-d", "--dir", required=True, help="directory holding the inventory TSV files and the outputs")
    parser.add_argument("-r", "--root", help="directory that holds the projects (diverge, config)")
    parser.add_argument("-t", "--toolkit", help="web-toolkit directory (diverge, config)")
    args = parser.parse_args()
    out_dir = Path(args.dir)
    exact, normalized, tools = load(args)
    if args.command == "files":
        write_files(out_dir, exact, normalized)
        print(f"files: {len(exact)} exact groups, {len(normalized)} whitespace-only groups")
        return 0
    if args.command == "config":
        if not args.root or not args.toolkit:
            sys.exit("ERROR: config needs --root and --toolkit")
        sets = build_line_sets(read_inventory(out_dir / "inventory.tsv"),
                               make_loader(Path(args.root), Path(args.toolkit)))
        write_line_sets(out_dir, sets)
        print(f"config: {sum(len(e.lines) for e in sets)} lines of {len(sets)} line-set file(s) written to config_lines.md and config_lines.tsv")
        return 0
    if args.command == "diverge":
        if not args.root or not args.toolkit:
            sys.exit("ERROR: diverge needs --root and --toolkit")
        results = build_divergences(read_inventory(out_dir / "inventory.tsv"),
                                    make_loader(Path(args.root), Path(args.toolkit)))
        write_diverge(out_dir, results)
        literal = sum(1 for d in results if d.kind == "literal-only")
        print(f"diverge: {len(results)} paths with different bytes, {literal} differ only in literals")
        return 0
    rows = read_inventory(out_dir / "inventory.tsv")
    projects = {r.project for r in rows}
    diverge_path = out_dir / "diverge.tsv"
    diverge = read_tsv(diverge_path, 9) if diverge_path.exists() else None
    site_count = sum(1 for p in projects if not is_profile(p))
    profile_count = len(projects) - site_count
    (out_dir / "shared_candidates.md").write_text(
        render_report(exact, normalized, tools, site_count, profile_count, diverge), encoding="utf-8"
    )
    write_report_tsv(out_dir, exact, normalized)
    print("report: shared_candidates.md and shared_candidates.tsv written")
    return 0


if __name__ == "__main__":
    sys.exit(main())
