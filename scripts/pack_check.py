#!/usr/bin/env python3
"""Read-only checks of the style packs a profile ships. Writes nothing.

  pack_check.py variables --profile-dir DIR --target DIR --pack NAME [--pack NAME]...
      Every Sass variable that the stylesheets of the named packs (their `files` and `seed` entries ending in .scss)
      use, and that neither the file itself nor the profile's src/styles/utilities partials define, must be defined in
      the target's src/styles/utilities partials. Prints one `MISSING $name used by FILE[, FILE]` line per variable that
      is not, then `CHECKED N` with the number of stylesheets read. Exit 0 when nothing is missing, 1 when a variable is
      missing, 2 on a usage error or an unreadable manifest.

  pack_check.py tokens --master-config DIR
      In every profile, every `tokens.$name` that the stylesheets of a pack read must be defined in the stylesheets the pack
      seeds. Prints `MISSING-TOKEN PROFILE PACK $name used by FILE[, FILE]` for each one that is not, then `CHECKED N` with
      the number of packs read. Exit 0 when nothing is missing, 1 otherwise, 2 on a usage error.

  pack_check.py profiles --master-config DIR
      Every pack `files` entry that two or more profiles define must be byte-identical in each of them. Seeds are left
      out: profiles seed different defaults. Prints `SAME  FILE (profiles)` or `DIFF  FILE` with each group of identical
      profiles, and `MISSING PROFILE FILE` for a listed file the profile does not hold. Exit 0 when every shared file is
      identical and every listed file exists, 1 otherwise, 2 on a usage error.

Rules for the variable check:
  - A use is `$name` not preceded by a dot, a word character or a hyphen, so `tokens.$name` and `math.$name` are not uses.
  - A definition is `$name:` anywhere, a parameter of @mixin or @function, a name between @each and `in`, and the name
    after @for. A keyword argument `f($name: 1)` therefore counts as a definition of `$name`, which can hide a missing
    variable but never reports one that is defined.
  - Comments (`// ...` and `/* ... */`) are removed first.
"""
import argparse
import json
import re
import sys
from pathlib import Path

if sys.version_info < (3, 10):
    sys.exit(f"ERROR: Python 3.10+ required (current: {sys.version.split()[0]})")

USE = re.compile(r"(?<![\w.$-])\$([A-Za-z_][\w-]*)")
ASSIGN = re.compile(r"\$([A-Za-z_][\w-]*)\s*:")
PARAMS = re.compile(r"@(?:mixin|function)\s+[\w-]+\s*\(([^)]*)\)")
EACH = re.compile(r"@each\s+([^{]*?)\s+in\s")
FOR = re.compile(r"@for\s+\$([A-Za-z_][\w-]*)")
USING = re.compile(r"using\s*\(([^)]*)\)")
NAME = re.compile(r"\$([A-Za-z_][\w-]*)")
TOKEN = re.compile(r"(?<![\w-])tokens\.\$([A-Za-z_][\w-]*)")
UTILITIES = "src/styles/utilities"


# Returns Sass TEXT without its /* */ and // comments.
def strip_comments(text: str) -> str:
    text = re.sub(r"/\*.*?\*/", "", text, flags=re.S)
    return re.sub(r"(?m)(^|[\s;{}])//[^\n]*", r"\1", text)


# Returns the Sass variable names TEXT uses.
def uses(text: str) -> set[str]:
    return set(USE.findall(strip_comments(text)))


def defines(text: str) -> set[str]:
    """Returns the Sass variable names TEXT defines: assignments, parameters and loop variables."""
    text = strip_comments(text)
    found = set(ASSIGN.findall(text))
    for rx in (PARAMS, EACH, USING):
        for group in rx.findall(text):
            found.update(NAME.findall(group))
    found.update(FOR.findall(text))
    return found


def utilities_defines(root: Path) -> set[str]:
    """Returns the Sass variable names the .scss partials in ROOT's utilities folder define (none when it
    is absent)."""
    found: set[str] = set()
    folder = root / UTILITIES
    if folder.is_dir():
        for path in sorted(folder.glob("*.scss")):
            found |= defines(path.read_text(errors="replace"))
    return found


# Returns the parsed manifest at PATH; an unreadable or invalid file prints an error and exits with
# status 2.
def load_manifest(path: Path) -> dict:
    try:
        return json.loads(path.read_text())
    except (OSError, ValueError) as exc:
        print(f"ERROR: cannot read {path}: {exc}", file=sys.stderr)
        raise SystemExit(2)


def cmd_variables(args: argparse.Namespace) -> int:
    """`variables`: lists each variable the named packs' stylesheets use that neither the profile nor the
    target defines; returns 0, or 1 when one is missing."""
    profile = Path(args.profile_dir)
    target = Path(args.target)
    packs = load_manifest(profile / "manifest.json").get("packs", {})
    known = utilities_defines(profile)
    wanted = utilities_defines(target)
    used_by: dict[str, list[str]] = {}
    checked = 0
    for name in args.pack:
        if name not in packs:
            print(f"ERROR: pack {name} is not defined in {profile / 'manifest.json'}", file=sys.stderr)
            return 2
        for rel in packs[name].get("files", []) + packs[name].get("seed", []):
            if not rel.endswith(".scss"):
                continue
            path = profile / rel
            if not path.is_file():
                print(f"ERROR: {path} is listed by pack {name} and does not exist", file=sys.stderr)
                return 2
            text = path.read_text(errors="replace")
            checked += 1
            for var in sorted(uses(text) - defines(text) - known):
                used_by.setdefault(var, [])
                if rel not in used_by[var]:
                    used_by[var].append(rel)
    missing = {var: files for var, files in used_by.items() if var not in wanted}
    for var in sorted(missing):
        print(f"MISSING ${var} used by {', '.join(missing[var])}")
    print(f"CHECKED {checked}")
    return 1 if missing else 0


def cmd_tokens(args: argparse.Namespace) -> int:
    """`tokens`: in every profile, lists each `tokens.$name` a pack reads that its seeded stylesheets do
    not define; returns 0, 1 when one is missing, or 2 without a profiles directory."""
    root = Path(args.master_config) / "profiles"
    if not root.is_dir():
        print(f"ERROR: no profiles directory in {args.master_config}", file=sys.stderr)
        return 2
    checked = 0
    bad = 0
    for pdir in sorted(p for p in root.iterdir() if (p / "manifest.json").is_file()):
        for pack, spec in load_manifest(pdir / "manifest.json").get("packs", {}).items():
            sheets = [r for r in spec.get("files", []) if r.endswith(".scss")]
            seeds = [r for r in spec.get("seed", []) if r.endswith(".scss")]
            if not sheets:
                continue
            checked += 1
            seeded: set[str] = set()
            for rel in seeds:
                if (pdir / rel).is_file():
                    seeded |= set(ASSIGN.findall(strip_comments((pdir / rel).read_text(errors="replace"))))
            used_by: dict[str, list[str]] = {}
            for rel in sheets:
                if not (pdir / rel).is_file():
                    continue
                for name in sorted(set(TOKEN.findall(strip_comments((pdir / rel).read_text(errors="replace"))))):
                    used_by.setdefault(name, []).append(rel)
            for name in sorted(n for n in used_by if n not in seeded):
                bad += 1
                print(f"MISSING-TOKEN {pdir.name} {pack} ${name} used by {', '.join(used_by[name])}")
    print(f"CHECKED {checked}")
    return 1 if bad else 0


def cmd_profiles(args: argparse.Namespace) -> int:
    """`profiles`: reports whether each pack file that two or more profiles hold is identical in each of
    them; returns 0, 1 on a difference or a missing file, or 2 without a profiles directory."""
    root = Path(args.master_config) / "profiles"
    if not root.is_dir():
        print(f"ERROR: no profiles directory in {args.master_config}", file=sys.stderr)
        return 2
    held: dict[str, dict[str, bytes]] = {}
    bad = 0
    for pdir in sorted(p for p in root.iterdir() if (p / "manifest.json").is_file()):
        packs = load_manifest(pdir / "manifest.json").get("packs", {})
        for spec in packs.values():
            for rel in spec.get("files", []):
                path = pdir / rel
                if not path.is_file():
                    print(f"MISSING {pdir.name} {rel}")
                    bad += 1
                    continue
                held.setdefault(rel, {})[pdir.name] = path.read_bytes()
    for rel in sorted(held):
        copies = held[rel]
        if len(copies) < 2:
            continue
        groups: dict[bytes, list[str]] = {}
        for pname, data in copies.items():
            groups.setdefault(data, []).append(pname)
        if len(groups) == 1:
            print(f"SAME  {rel} ({', '.join(sorted(copies))})")
        else:
            bad += 1
            print(f"DIFF  {rel}: " + " | ".join(", ".join(sorted(g)) for g in sorted(groups.values())))
    return 1 if bad else 0


def main() -> int:
    """Parses the command line and runs the chosen command; returns its exit status."""
    parser = argparse.ArgumentParser(description="Read-only checks of the style packs a profile ships.")
    sub = parser.add_subparsers(dest="command", required=True)
    var = sub.add_parser("variables")
    var.add_argument("-p", "--profile-dir", required=True)
    var.add_argument("-t", "--target", required=True)
    var.add_argument("-P", "--pack", action="append", default=[])
    sub.add_parser("profiles").add_argument("-m", "--master-config", required=True)
    sub.add_parser("tokens").add_argument("-m", "--master-config", required=True)
    args = parser.parse_args()
    return {"variables": cmd_variables, "profiles": cmd_profiles, "tokens": cmd_tokens}[args.command](args)


if __name__ == "__main__":
    sys.exit(main())
