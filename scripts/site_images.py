#!/usr/bin/env python3
"""Converts the tracked PNG and JPEG images of web projects to WebP and rewrites every reference.

usage: site_images.py --target DIR [--target DIR]... [--apply] [--max-edge N] [--quality N]

  -t, --target DIR    A project: a git repository. Repeatable.
  -a, --apply         Write the changes. Without it nothing is written and the log lists what would change.
  -e, --max-edge N    Longest edge in pixels; a larger image is scaled down. 0 keeps every size. Default 2000.
  -q, --quality N     WebP quality of a converted JPEG, 1 to 100. Default 78.

A JPEG becomes lossy WebP and a PNG lossless WebP. The EXIF orientation is applied, and EXIF data is not
written. Each converted image is encoded in memory first; a WebP that is not smaller than its source is
dropped. The original is deleted, and every reference to its file name in a tracked text file is rewritten.
Nothing is staged or committed.

An image is left alone, with the reason in the log, when it is:
  - an icon, manifest entry, share image or structured-data image (by name, or by the line that refers to it);
  - a file with no static reference, or one whose path a template, concatenation or glob can build;
  - an animated PNG, or a file whose name another image shares;
  - a file that has a .webp of the same name next to it.

The full report goes to logs/site_images_<UTC timestamp>.txt beside the scripts directory; the terminal gets
the path and the line count. Exit status: 0 when the run finishes (including a run with nothing to convert),
1 on a refusal or a failure, 2 on a bad argument. --apply refuses a project with uncommitted changes and
restores every file it touched when any step fails.

Needs Pillow with WebP support and git.
"""
import argparse
import errno
import fcntl
import io
import os
import re
import shutil
import subprocess
import sys
from collections import Counter
from dataclasses import dataclass, field
from datetime import datetime, timezone
from pathlib import Path

if sys.version_info < (3, 10):
    sys.exit(f"ERROR: Python 3.10+ required (current: {sys.version.split()[0]})")
if hasattr(os, "geteuid") and os.geteuid() == 0:
    sys.exit("ERROR: do not run this with sudo, it changes files a normal user must own.")
if shutil.which("git") is None:
    sys.exit("ERROR: 'git' not found on PATH")
try:
    from PIL import Image, ImageOps, features
except ImportError:
    sys.exit("ERROR: Pillow not found (python3 -m pip install pillow)")
if not features.check("webp"):
    sys.exit("ERROR: this Pillow build has no WebP support")

SCRIPT_DIR = Path(__file__).resolve().parent
LOG_DIR = SCRIPT_DIR.parent / "logs"
DEFAULT_MAX_EDGE = 2000
DEFAULT_QUALITY = 78
RASTER = {".png", ".jpg", ".jpeg"}
SKIP_PARTS = {"node_modules", "dist", ".git", ".github", ".astro", ".wrangler"}
TEXT_EXT = {".astro", ".js", ".jsx", ".ts", ".tsx", ".mjs", ".cjs", ".json", ".md", ".mdx", ".css",
            ".scss", ".html", ".webmanifest", ".yml", ".yaml", ".svg", ".txt", ".xml"}
PROSE_EXT = {".md", ".mdx", ".txt"}
SKIP_TEXT = {"package-lock.json", "skills-lock.json"}
# Names that mark an icon or a share image, which browsers and crawlers fetch in a fixed format.
PROTECT_NAME = re.compile(
    r"(^|[-_.])(favicon|apple-touch-icon|android-chrome|mstile|maskable|safari-pinned-tab|icon"
    r"|og|opengraph|social|twitter|share|preview)([-_.\d]|$)", re.I)
# Lines that make an image a head icon or a share image.
PROTECT_LINE = re.compile(
    r"og:image|twitter:image|rel=[\"'][^\"']*icon|apple-touch-icon|mask-icon|msapplication"
    r"|rel=[\"']manifest", re.I)
# Keys that make an image structured data, counted only in a file that holds JSON-LD.
LD_KEY = re.compile(r"\"(image|logo|thumbnailUrl)\"\s*:")
MANIFEST_FILE = re.compile(r"(manifest[^/]*\.json|\.webmanifest|browserconfig\.xml)$", re.I)
LITERAL = re.compile(r"""(['"`])((?:\\.|(?!\1).)*)\1""")
MARK = re.compile(r"\$\{|#\{|\*\*|\*\.")
SPLIT = re.compile(r"\$\{[^}]*\}|#\{[^}]*\}|\*+")
CONCAT = re.compile(r"""['"`]\s*\+|\+\s*['"`]""")


class RunError(Exception):
    """A refusal or failure that ends the run with exit status 1."""


@dataclass
class Photo:
    """One tracked PNG or JPEG: where it is, why it is kept, and what replaces it."""
    rel: str
    path: Path
    size: int
    refs: int = 0
    protected: bool = False
    keep: str | None = None
    data: bytes | None = None
    dims: tuple[int, int] | None = None

    @property
    def name(self) -> str:
        """The file name with its extension."""
        return self.path.name

    @property
    def dst(self) -> Path:
        """The path of the WebP file that replaces this photo."""
        return self.path.with_suffix(".webp")


@dataclass
class Project:
    """A target directory with the photos found in it and the text files that may refer to them."""
    root: Path
    photos: list[Photo] = field(default_factory=list)
    texts: dict[str, str] = field(default_factory=dict)

    def converted(self) -> list[Photo]:
        """The photos this run converts: those with no reason to be kept."""
        return [p for p in self.photos if not p.keep]


@dataclass
class Changes:
    """What a run has written, so a failure can put every file back."""
    created: list[Path] = field(default_factory=list)
    edited: dict[Path, str] = field(default_factory=dict)
    removed: dict[Path, bytes] = field(default_factory=dict)

    def undo(self) -> None:
        """Puts back every removed original and edited text, then deletes the WebP files created."""
        for path, data in self.removed.items():
            path.write_bytes(data)
        for path, text in self.edited.items():
            path.write_bytes(text.encode("utf-8"))
        for path in self.created:
            path.unlink(missing_ok=True)


def git(root: Path, *args: str) -> subprocess.CompletedProcess:
    """Runs git in root; raises RunError when it exits non-zero."""
    proc = subprocess.run(["git", "-C", str(root), "-c", "core.quotepath=off", *args],
                          capture_output=True, text=True, check=False)
    if proc.returncode != 0:
        raise RunError(f"git {args[0]} failed in {root}: {proc.stderr.strip()}")
    return proc


def load_texts(root: Path, files: list[str]) -> dict[str, str]:
    """Returns {relative path: text} for every tracked file that can hold an image reference."""
    texts = {}
    for rel in files:
        path = Path(rel)
        if path.suffix.lower() not in TEXT_EXT or path.name in SKIP_TEXT:
            continue
        try:
            texts[rel] = (root / rel).read_bytes().decode("utf-8")
        except (OSError, UnicodeDecodeError):
            continue
    return texts


def path_fragments(texts: dict[str, str]) -> set[str]:
    """Returns the string pieces that templates, concatenations and globs build paths from."""
    found = set()
    for rel, text in texts.items():
        if Path(rel).suffix.lower() in PROSE_EXT:
            continue
        for line in text.splitlines():
            if len(line) > 2000:
                continue
            concat = bool(CONCAT.search(line))
            for match in LITERAL.finditer(line):
                literal = match.group(2)
                if not (concat or MARK.search(literal)):
                    continue
                for piece in SPLIT.split(literal):
                    piece = re.sub(r"^(\.{0,2}/)+", "", piece.strip())
                    if len(piece) >= 3 and not piece.startswith("."):
                        found.add(piece)
    return found


def built_by_fragment(rel: str, fragments: set[str]) -> bool:
    """True when a template, concatenation or glob piece can spell a prefix of this path."""
    parts = rel.split("/")
    suffixes = ["/".join(parts[i:]) for i in range(len(parts))]
    return any(s.startswith(f) for f in fragments for s in suffixes)


def name_pattern(names: set[str]) -> re.Pattern:
    """One pattern that matches any of the file names as a whole path component."""
    ordered = sorted(names, key=len, reverse=True)
    return re.compile(r"(?<![\w.-])(?:" + "|".join(re.escape(n) for n in ordered) + r")(?![\w-])")


def count_references(photos: list[Photo], texts: dict[str, str]) -> None:
    """Counts each unkept photo's references and marks those made as an icon or share image."""
    by_name = {p.name: p for p in photos if not p.keep}
    if not by_name:
        return
    pattern = name_pattern(set(by_name))
    for rel, text in texts.items():
        manifest = bool(MANIFEST_FILE.search(Path(rel).name))
        structured = "ld+json" in text
        for match in pattern.finditer(text):
            start = text.rfind("\n", 0, match.start()) + 1
            before = text.rfind("\n", 0, max(start - 1, 0)) + 1
            end = text.find("\n", match.end())
            end = len(text) if end < 0 else end
            context = text[before:end]
            photo = by_name[match.group(0)]
            photo.refs += 1
            if manifest or PROTECT_LINE.search(context) or (structured and LD_KEY.search(context)):
                photo.protected = True


def scan(root: Path) -> Project:
    """Finds the candidate photos of a project and decides which are left alone."""
    files = git(root, "ls-files").stdout.splitlines()
    present = set(files)
    names = Counter(Path(f).name for f in files if Path(f).suffix.lower() in RASTER)
    project = Project(root, texts=load_texts(root, files))
    fragments = path_fragments(project.texts)
    candidates = [f for f in files
                  if Path(f).suffix.lower() in RASTER and not SKIP_PARTS & set(Path(f).parts)
                  and (root / f).is_file()]
    stems = Counter((str(Path(f).parent), Path(f).stem) for f in candidates)
    for rel in candidates:
        photo = Photo(rel, root / rel, (root / rel).stat().st_size)
        project.photos.append(photo)
        if photo.dst.exists() or str(Path(rel).with_suffix(".webp")) in present:
            photo.keep = "a .webp with this name exists"
        elif stems[(str(Path(rel).parent), Path(rel).stem)] > 1:
            photo.keep = "another image has the same name before the extension"
        elif names[photo.name] > 1:
            photo.keep = "name shared by another image"
        elif PROTECT_NAME.search(photo.name):
            photo.keep = "icon or share image by name"
        elif built_by_fragment(rel, fragments):
            photo.keep = "path can be built by a template, concatenation or glob"
    count_references(project.photos, project.texts)
    for photo in project.photos:
        if photo.keep:
            continue
        if photo.refs == 0:
            photo.keep = "no static reference"
        elif photo.protected:
            photo.keep = "referenced as an icon, manifest entry, share image or structured data"
    return project


def encode(photo: Photo, max_edge: int, quality: int) -> None:
    """Encodes the photo as WebP in memory, or sets keep when it cannot or should not be converted."""
    lossless = photo.path.suffix.lower() == ".png"
    try:
        with Image.open(photo.path) as source:
            if getattr(source, "is_animated", False):
                photo.keep = "animated image"
                return
            icc = source.info.get("icc_profile")
            image = ImageOps.exif_transpose(source)
            if max_edge:
                image.thumbnail((max_edge, max_edge), Image.Resampling.LANCZOS)
            if image.mode not in ("RGB", "RGBA"):
                alpha = "A" in image.mode or "transparency" in image.info
                image = image.convert("RGBA" if alpha else "RGB")
            buffer = io.BytesIO()
            image.save(buffer, "WEBP", quality=quality, lossless=lossless, method=6,
                       exif=b"", icc_profile=icc)
    except (OSError, ValueError, Image.DecompressionBombError) as error:
        photo.keep = f"encode failed: {str(error)[:100]}"
        return
    photo.data, photo.dims = buffer.getvalue(), image.size
    if len(photo.data) >= photo.size:
        photo.keep = f"WebP is not smaller ({len(photo.data)} vs {photo.size} bytes)"


def apply_project(project: Project, changes: Changes) -> None:
    """Writes the WebP files, rewrites the references and deletes the originals of one project."""
    done = project.converted()
    if not done:
        return
    for photo in done:
        with open(photo.dst, "xb") as handle:
            changes.created.append(photo.dst)
            handle.write(photo.data)
    by_name = {p.name: p for p in done}
    pattern = name_pattern(set(by_name))
    for rel, text in project.texts.items():
        new = pattern.sub(lambda m: by_name[m.group(0)].dst.name, text)
        if new != text:
            path = project.root / rel
            changes.edited[path] = text
            path.write_bytes(new.encode("utf-8"))
            project.texts[rel] = new
    for photo in done:
        changes.removed[photo.path] = photo.path.read_bytes()
        photo.path.unlink()
    left = [rel for rel, text in project.texts.items() if pattern.search(text)]
    if left:
        raise RunError(f"{project.root.name}: a reference to a converted file is left in {left[:3]}")


def size_text(count: int) -> str:
    """Returns a byte count as KiB below one MiB and as MiB above it."""
    return f"{count / 1024:.0f} KiB" if count < 1024 * 1024 else f"{count / 1048576:.2f} MiB"


def report(projects: list[Project], apply: bool) -> list[str]:
    """Returns the report lines: one block per project, then the total."""
    lines = []
    total_old = total_new = 0
    for project in projects:
        done, kept = project.converted(), [p for p in project.photos if p.keep]
        old, new = sum(p.size for p in done), sum(len(p.data) for p in done)
        total_old, total_new = total_old + old, total_new + new
        lines.append(f"{project.root.name}: {len(done)} converted ({size_text(old)} -> "
                     f"{size_text(new)}), {len(kept)} kept")
        for photo in done:
            lines.append(f"  webp  {photo.rel}  {photo.dims[0]}x{photo.dims[1]}  "
                         f"{size_text(photo.size)} -> {size_text(len(photo.data))}")
        for photo in kept:
            lines.append(f"  kept  {photo.rel}  {photo.keep}")
    mode = "applied; nothing staged or committed" if apply else "dry run; nothing written"
    lines.append(f"total {size_text(total_old)} -> {size_text(total_new)} ({mode})")
    return lines


def acquire_lock():
    """Takes the run lock; the returned file object must stay open for the whole run."""
    LOG_DIR.mkdir(parents=True, exist_ok=True)
    handle = open(LOG_DIR / "site_images.lock", "w")
    try:
        fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError as error:
        if error.errno in (errno.EACCES, errno.EAGAIN):
            raise RunError("another run is already active") from error
        raise
    return handle


def write_log(lines: list[str]) -> Path:
    """Writes the report to a new log file, adding a counter when the second's name is taken."""
    stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    for counter in range(1, 1000):
        suffix = "" if counter == 1 else f"-{counter}"
        log = LOG_DIR / f"site_images_{stamp}{suffix}.txt"
        try:
            with open(log, "x") as handle:
                handle.write("\n".join(lines) + "\n")
        except FileExistsError:
            continue
        return log
    raise RunError("no free log name")


def run(args: argparse.Namespace) -> list[str]:
    """Scans and encodes every target, applies when asked, and returns the report lines."""
    roots = [Path(t).resolve() for t in args.target]
    for root in roots:
        if not (root / ".git").exists():
            raise RunError(f"{root} is not a git repository")
        if args.apply and git(root, "status", "--porcelain").stdout.strip():
            raise RunError(f"{root.name} has uncommitted changes")
    projects = [scan(root) for root in roots]
    for project in projects:
        for photo in project.photos:
            if not photo.keep:
                encode(photo, args.max_edge, args.quality)
    if args.apply:
        changes = Changes()
        try:
            for project in projects:
                apply_project(project, changes)
        except BaseException:
            changes.undo()
            raise
    return report(projects, args.apply)


def parse(argv: list[str]) -> argparse.Namespace:
    """Returns the validated arguments; a bad value exits with status 2."""
    parser = argparse.ArgumentParser(prog="site_images.py", description="WebP conversion of project images.")
    parser.add_argument("-t", "--target", action="append", required=True, metavar="DIR")
    parser.add_argument("-a", "--apply", action="store_true")
    parser.add_argument("-e", "--max-edge", type=int, default=DEFAULT_MAX_EDGE, metavar="N")
    parser.add_argument("-q", "--quality", type=int, default=DEFAULT_QUALITY, metavar="N")
    args = parser.parse_args(argv)
    if args.max_edge < 0 or not 1 <= args.quality <= 100:
        parser.error("--max-edge must be 0 or more and --quality 1 to 100")
    return args


def main() -> int:
    """Returns 0 when the run finishes (including nothing to convert) and 1 on a refusal or failure."""
    args = parse(sys.argv[1:])
    status, lines = 0, []
    try:
        lock = acquire_lock()
        lines = run(args)
    except (RunError, OSError) as error:
        print(f"ERROR: {error}", file=sys.stderr)
        status = 1
    else:
        lock.close()
    if lines:
        log = write_log(lines)
        print(f"{log} ({len(lines)} lines)")
    return status


if __name__ == "__main__":
    sys.exit(main())
