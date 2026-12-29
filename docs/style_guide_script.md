# Script Style Guide

A practical style guide for writing maintainable, safe scripts in any language (bash, Python, JavaScript, and others), batch/automation tools in particular. Distilled from real patterns (and real bugs caught in review) while building a production rename/restructuring script, and more recently a Python text-cleaning script for the same project.

**Structure:** Part I states engineering standards that hold regardless of implementation language: the same judgment applies whether the script is bash, Python, JavaScript, POSIX `sh`, or Perl. Part II adds language-specific mechanics on top, one subpart per language: II-A Bash (§11 to §17), II-B Python (§18 to §24), II-C JavaScript and Node.js (§25 to §31). Each subpart covers exact syntax, flags, and gotchas that only apply to that interpreter. Part I illustrations are mostly written in bash; translate the underlying mechanism to your own language, not the literal syntax.

**Precedence:** if a rule here conflicts with an existing, working, already-reviewed script, or with a project-specific fact stated elsewhere (a repo's own README, runbook, or setup doc), the existing project source wins. This guide sets defaults for new work and flags issues worth raising; it isn't grounds to override a deliberate, already-documented exception.

**Examples:** illustrative code throughout (variable names like `PARSED_TITLE`, tables like `EDITION_PATTERNS`) is drawn from one project (a media-file rename/restructuring script), and the Part II-A examples are that project's actual bash. Treat the naming and structure as illustration, not a literal pattern to replicate in an unrelated script.

The theme underneath every rule here: **a script that touches the filesystem is a small program with real consequences.** Treat it with the same rigor as any other code that can destroy data if it's wrong: explicit error handling, tested edge cases, and comments that explain *why*, not just *what*.

*Last reviewed: 2026-12-15.*

---

# Part I: General Standards (any language)

## 1. Check preconditions before doing real work

Check hard dependencies and preconditions (required tools, required capabilities, version floors) at the top of the script, before any real work starts: fail loud and immediately, not halfway through a batch.

- If you depend on a specific flavor or version of a tool or library, verify it rather than assuming. A hardcoded version floor is itself a moving target: a dependency's own declared requirement can rise between releases; prefer letting the dependency's own check report an unmet requirement over hardcoding a number that can pass while the actual operation still fails.
- If the script produces files a normal user needs to own and use afterward (a venv, a config directory, generated output), check for and refuse conditions that would break that invariant (see Part II-A §11 for bash, §18 for Python, §25 for Node.js).

## 2. Functions: document the contract, don't leave it implicit

Every non-trivial function gets a comment above it describing what it returns or sets, not just what it does. Whatever mechanism your language uses to communicate results (a return value, an out-parameter, a set of global/module state), that contract needs to be explicit, or the next person (including future-you) has to read the implementation to know what changed.

- Reset a function's output state at the very top of the function, before any logic that might return early. That guarantees a caller never reads a stale value from a *previous* call when this call bails out.
- At the top of a per-iteration loop body, explicitly reset any variable whose value might leak from a previous iteration into a code path that doesn't happen to overwrite it this time.
- Know your language's actual return semantics and don't fake it. (Part II-A §13 covers a specific bash trap: trying to "return" a value via `echo` from a subshell, which silently drops any other state the function set.)

## 3. Extract a helper function the moment logic repeats twice

Don't wait for a third occurrence. Two nearly-identical blocks are a helper function waiting to be named. This is about duplication that already exists in front of you, not about building abstractions for hypothetical future requirements you haven't hit yet. Those are opposite failure modes: this rule fires on two real blocks you can point at right now; if you're instead adding a parameter "in case it's needed later" with no second call site yet, that's premature abstraction, not this.

```bash
# BEFORE - duplicated at two call sites, only the variable names differ
if [[ -n "$FINAL_EDITION" ]]; then
    CLEAN_PLEX_NAME="$FINAL_TITLE ($FINAL_YEAR) {edition-$FINAL_EDITION}"
else
    CLEAN_PLEX_NAME="$FINAL_TITLE ($FINAL_YEAR)"
fi
# ... elsewhere ...
if [[ -n "$PARSED_EDITION" ]]; then
    NEW_DIR_NAME="$PARSED_TITLE ($PARSED_YEAR) {edition-$PARSED_EDITION}"
else
    NEW_DIR_NAME="$PARSED_TITLE ($PARSED_YEAR)"
fi

# AFTER - one function, one place to fix if the format ever changes
build_movie_name() {
    local title="$1" year="$2" edition="$3"
    if [[ -n "$edition" ]]; then
        echo "$title ($year) {edition-$edition}"
    else
        echo "$title ($year)"
    fi
}
```

When the duplication isn't *quite* identical (e.g. one call site needs an extra step the other doesn't), parameterize the difference rather than accepting the duplication. But don't force-fit things that only *look* similar: if unifying two blocks needs a more complex function signature than either block's own logic, the duplication was cheaper than the abstraction, so leave them separate and say why in a comment.

## 4. Destructive operations: assume nothing survives unchecked

This is where a script stops being "just text munging" and starts being able to destroy real data. Be paranoid, in any language.

- **Define a collision policy before you act, not after.** Decide up front what happens if the destination already exists: silently overwrite (rare, and only ever behind an explicit force flag), skip and log (the safe default), or hard-fail. Never let a library or tool's own default decide for you: Unix `mv`'s behavior when the target is an existing directory (it moves the source *inside* it), and a language's own file-write call silently truncating whatever was already there, both rarely match what the operation should mean.
- **For the single most destructive operation a tool offers** (overwriting existing data on restore, bulk delete), a `--force`-style flag alone isn't enough: require a typed confirmation at the moment of execution. A flag can be muscle-memoried into a command line ahead of time and fired without re-reading it; a typed prompt forces a deliberate action in the moment. This is a second, independent safeguard on top of, not a replacement for, a documented collision policy and a working dry-run mode. A script that runs unattended (a download callback, a timer) has no input to confirm on; it bounds its deletions instead: the keep set is an allowlist taken from what the downstream consumer reads, never a denylist of junk names; it touches only entries that hold what the consumer needs; the dry run lists what a real run deletes; and every deletion is logged.
- **Support a real dry-run mode**, and make it a first-class code path, not an afterthought bolted onto the end. Every function that touches disk should check the dry-run flag itself and skip its mutation: don't rely on every call site remembering to guard it. A dry run creates nothing, so a search for the next free name returns the same name for every item; record each destination the run has chosen (an associative array in bash) and test it beside the filesystem, so the dry run prints the names a real run uses.
- **Never assume a path or resource still exists just because you saw it a moment ago.** Between enumerating items and acting on them, the underlying state can change. Handle that as a distinct, logged, per-item failure, not a script-ending crash.
- **Separate passes that could strand each other.** If acting on one item invalidates the path or reference to another item you also planned to act on, order the passes (or snapshot first) so a later step can't be stranded by an earlier one.
- **Guard against operating on your own starting point.** If a batch tool walks a structure and might act on things it finds along the way, explicitly exclude the root thing the caller pointed it at from ever being a target itself, even if your own logic would otherwise consider it a valid candidate. Acting on the thing the caller is currently operating inside of is a categorically worse outcome than a narrower, well-understood limitation elsewhere in the same logic.
- **A default output path should resolve relative to the script's own location, not the caller's current directory.** A bare default like "current directory" means the script's behavior silently depends on where the operator happened to be standing when they ran it: the same script produces output in a different place depending on invocation directory, which is exactly the kind of "worked when I tested it" bug that surfaces later as a confusing "where did my file go." A positional or explicit override should still work for a deliberate one-off destination; only the *default* needs to be invocation-location-independent.

## 5. Concurrency and state restoration

If a script can plausibly be invoked twice against the same target (cron, a user double-clicking, two terminal sessions), take an explicit, non-blocking lock scoped to that specific target, not a single global lock that blocks unrelated runs against different targets. Canonicalize the target's identity before using it as a lock key, so two different references to the same target collide on the same lock.

Any state that must be restored regardless of how the script exits (a lock, a service stopped to safely operate on its data) needs cleanup registered through whatever your language's exit/cleanup construct is (`trap ... EXIT` in bash, `finally`/context managers in Python, `try`/`finally` in JavaScript, `defer` in Go). Register that cleanup **immediately after the state-changing action it needs to undo**, before any step that could fail, not at the end of the script, where a failure earlier would skip registering it entirely.

## 6. Pattern matching: prefer structural anchors over keyword lists, but know when you actually need a list

Where possible, parse by *structure* (a year is bounded by non-alphanumeric characters; a bracket group has a matching open and close) rather than by enumerating every possible junk token. Structural rules generalize to inputs you didn't anticipate; keyword lists only cover what you thought to type.

But some things are *fundamentally* keyword-shaped: there's no structural signal distinguishing "Director's Cut" from "1080p" in a filename, or a real chapter heading from a table-of-contents reference to one. When that's genuinely the case, use an explicit, well-commented rule or table rather than pretending a heuristic will get there, and order matters when patterns can overlap: put the most specific pattern first, and say so in a comment, because "why is this ordered this way" is not obvious from the list alone.

Document the resulting known limitations honestly and specifically, with a concrete example, not a vague gesture, e.g. "a table-of-contents entry phrased without the word 'to' immediately before the chapter number would still false-positive; not encountered in testing so far" is a real, checkable limitation, not a hedge.

## 7. Logging and user feedback

- Give the person running the script three things for every batch: what happened per-item (as it happens), a summary count at the end, and a persistent log file they can review afterward. Don't make them scroll back through terminal output to reconstruct what a long batch did.
- Report success and failure symmetrically. A step that stays silent when it works and only speaks up when it fails is backwards: the person can't tell "ran fine" apart from "didn't run at all" without re-deriving it themselves.
- Distinguish outcomes with distinct counters (not just a generic "done/error"), and print what each count *means* in the summary, not just the number.
- Centralize the "record a result" bookkeeping in the function that detects it, not scattered inline at every call site. If you find yourself copy-pasting the same report-and-count block a second time, that's rule 3 again.

## 8. Comments and documentation: explain *why*, and only describe the present

Most of these are quality preferences, not hard constraints the way §4's destructive-operation rules are: deviating won't corrupt data, but it will make the script harder to trust and maintain. The no-history rule below is the exception: it's treated with the same force as §4, and it applies to every file, not just code comments.

- A comment's job is to carry information the code itself can't: the reasoning, the tradeoff, the edge case it's guarding against. "Increment the counter" above a counter increment is noise; a comment explaining *why* the bookkeeping lives in exactly one place is signal.
- **Avoid comments (or any documentation) that describe the script's or the file's history.** No "the old implementation did X," no "this replaces the previous approach," no "X was previously Y and has been changed." Six months from now there is no "old implementation" to contrast with: there's only the current code, and a comment or doc framed as a diff against something the reader can't see is actively confusing. Describe current behavior in the present tense, full stop. This extends to every file (READMEs, config docs, runbooks, any documentation artifact), not just source comments. The one exception is a file explicitly designated as a changelist, changelog, or history log, where recording transitions is the file's actual purpose.
- **Avoid hedging a claim the evidence doesn't require.** If you're not actually uncertain, don't write "probably," "in most cases," "essentially never": say the plain thing. Reserve real qualifiers for real, demonstrable uncertainty (an edge case you can actually construct), not reflexive softening.
- **Label known limitations explicitly and specifically**, with a concrete example, not a vague gesture.
- **Avoid dangling cross-references.** "See §X below" or "see `helper_function`" is only useful if that thing still exists: if you reorganize and the label disappears, search for anything that pointed at it. A reference to a thing that doesn't exist is worse than no reference, and a file that is not committed (a patch script, a fixture, a probe) does not exist in any other clone, so a comment, header, README or help text never names one. After removing a function, option, variable or feature, search every file in the repository for its name, for the stem or prefix that code can build it from (a mixin argument, a template literal), and for the prose that describes it (header comments, the README, help text, sibling scripts that carry the same comment): an edit confined to the file where the code lived leaves the others describing something that no longer exists.
- **Never use a real, identifiable title, name, or brand in an illustrative example: use a generic placeholder instead.** A comment demonstrating parsing behavior doesn't need a real film title, person's name, or company to make the point; a generic placeholder carries the same illustrative weight without attaching a real entity to source code that will outlive the example's relevance.

## 9. Testing (scripts need it more than most code)

Most scripting languages have few compile-time guarantees: nearly every mistake surfaces at runtime, sometimes only on a specific input shape. Tests, fixtures and probe scripts exist only to check the script; they are never committed, so keep them outside the repository. One-shot patch scripts follow the same rule (item 8). Test in roughly this order:

1. **Run your language's fastest syntax/compile check** before running anything for real (`bash -n`, `python3 -m py_compile`, `node --check`, `go build`, etc.). Run it after every edit.
2. **Extract functions for direct unit testing** without needing the whole script's side effects (locking, logging, arg parsing) to run.
3. **Build a regression fixture covering every distinct code path** you've added, and re-run it after every change, not just the change that prompted it. A refactor that "shouldn't change behavior" needs to prove it didn't. Where real data exists, run the script against it (read-only, or against a copy when the script changes files) and add synthetic input only for cases it lacks: a synthetic fixture written to be clean will systematically miss the edge cases that only show up in real-world input (nested structures, inconsistent formatting), which is exactly where the most damaging bugs hide.
4. **Test idempotency explicitly**, where the operation is meant to be safely re-run. Run the batch, then run it again unchanged: a correctly-behaving tool should report zero actions the second time. If it doesn't, something is still matching, or acting, when it shouldn't be.
5. **Reproduce a bug before you fix it, and verify the fix against that same reproduction.** "This should fix it" is not the same as watching the specific failure disappear.
6. **When you fix something real, especially a destructive-operation bug, keep the reproduction case with your tests, outside the repository**: it's the cheapest possible regression test for the exact thing that once went wrong, and it's the only thing standing between the fix and a silent regression the next time the code is touched.
7. **A script that edits existing files by text replacement checks every anchor before it writes anything.** Each anchor must occur exactly once in its target. Check all targets first and write none if any check fails; a second run then finds no anchor and refuses, instead of applying the edit twice. An anchor does not end on a newline that the file's last line may lack. A fixture built from a pasted log reproduces the log's text, not the file's bytes (a missing final newline, line endings), so the first run on the real file is the check of that.
8. **A one-shot patch script is never committed.** A script written to apply one edit to the repository (a profile change, a manifest field) runs once, then moves to an archive outside the repository; the edit it made is in the committed files and in the commit message. It is tested like any other script (item 7) before its run. A script that stays in use (an audit, an apply tool with a registry) is committed. No tracked file names a patch script, since the name dangles in every other clone (§8).

## 10. Naming conventions

- Use a distinct casing or naming convention per category (constants/config vs. functions vs. types), following whatever convention your language's own ecosystem uses. (Part II-A §17, Part II-B §24 and Part II-C §31 give the bash, Python and JavaScript instances.)
- A function's or module's set of "output" values should share an obvious prefix or grouping so their relationship is visible at the call site without needing to check the implementation.
- Constants that configure behavior (extension lists, pattern tables) get a name that describes what they *are*, not how they're used (`EDITION_PATTERNS`, not `PATTERNS_LIST_2`).

## Part I checklist

Before calling a script done, regardless of language:

- [ ] Hard dependencies and preconditions are checked before any real work, with a loud, immediate failure
- [ ] Every non-trivial function has a doc comment describing what it returns/sets
- [ ] No duplicated logic blocks; extracted into a named, documented helper function
- [ ] Every destructive operation has an explicit, tested collision policy
- [ ] The single most destructive operation (if any) requires a typed confirmation, not just a force flag
- [ ] Dry-run mode exists and genuinely touches nothing
- [ ] Concurrent runs against the same target are guarded; runs against different targets are not blocked by each other
- [ ] Any cleanup needed to restore state is registered immediately after the state-changing action, before anything that could fail
- [ ] Default output/working paths resolve relative to the script's own location, not the caller's current directory
- [ ] The tool never mutates the thing it was invoked against, only the things inside/under it
- [ ] No comments or documentation describing history, unwarranted hedges, or dangling cross-references
- [ ] No real, identifiable titles/names/brands in illustrative examples; generic placeholders only
- [ ] Fastest available syntax/compile check passes after every edit
- [ ] The script was checked against real data where it exists, and re-run and confirmed idempotent after every change; no test script, fixture or probe is committed to the repository
- [ ] A dry run prints the same destination names a real run uses
- [ ] An unattended script's deletions come from an allowlist, are listed by the dry run and are logged
- [ ] After a removal, every file was searched for the removed name, for the stem and prefix it is built from, and for the prose that describes it; code that builds a path (a mixin, a template literal) was read, not only grepped
- [ ] A one-shot patch script is archived outside the repository, and no tracked file names it

---

# Part II: Language-Specific Mechanics

Each subpart assumes its named interpreter and adds syntax-level detail on top of Part I's language-independent standards. If a rule here ever conflicts with Part I, Part I wins; this part is implementation mechanics, not a separate philosophy. Use only the subpart that matches the script's language.

# Part II-A: Bash

## 11. Script header boilerplate

Every script that does real work starts the same way:

```bash
#!/usr/bin/env bash
set -euo pipefail

# Version/dependency guards BEFORE anything else runs
if (( BASH_VERSINFO[0] < 4 )); then
    echo "ERROR: bash 4.0+ required (current: $BASH_VERSION)" >&2
    exit 1
fi

require() { command -v "$1" &>/dev/null || { echo "ERROR: '$1' not found on PATH" >&2; exit 1; }; }
require find
require flock
```

- `set -euo pipefail` is the default, not an option. `-e` exits on unhandled errors, `-u` catches typo'd variable names, `-o pipefail` stops a failing command mid-pipe from being silently swallowed.
- **An executable script whose purpose is to run every check and report each result omits `-e` and says so in a header comment** (`# No -e: runs every check and reports each; see summary.`). Currently `site_migrate.sh`, `color_audit.sh` and `layout_review.sh` set `-uo pipefail`.
- **A file that is only ever sourced (a config, a lookup table, a function library) does not set `set -euo pipefail` itself.** `source` runs the file's commands in the calling shell, so a library that sets shell options changes them for its caller. The executable script that sources it sets them once, in its own header. Mark such a file with a header comment (`# Sourced by media.sh; not executable.`) so its missing header reads as deliberate.
- If you depend on a specific flavor of a tool (e.g. GNU grep's `-P` for PCRE), verify it rather than assuming:
  ```bash
  grep -oP 'x' <<< 'x' &>/dev/null || {
      echo "ERROR: grep must support -P (PCRE); GNU grep on Ubuntu/Debian has this by default" >&2
      exit 1
  }
  ```
- **If the script creates files a normal user needs to own and use afterward (a venv, a config directory, generated output), refuse to run as root.** A venv created under `sudo` is root-owned and unusable by the invoking user afterward; the failure surfaces later as a confusing permission error, not at the point of the actual mistake:
  ```bash
  if [[ $EUID -eq 0 ]]; then
      echo "ERROR: do not run this with sudo, it creates files a normal user needs to own." >&2
      echo "If a privileged command elsewhere requires sudo, fix that specifically (e.g. group membership) rather than running the whole script as root." >&2
      exit 1
  fi
  ```
  This is different from a script that's *supposed* to run as root (system setup, package installs); the point is to make the ownership requirement a checked precondition instead of an assumption, whichever way it goes.

## 12. `set -e` has sharp edges: know them

`set -e` does **not** abort on every non-zero exit. Two gotchas that cause real bugs:

**A command inside `[[ ... ]]` or a conditional is exempt; a bare command is not.**
```bash
# WRONG - this aborts the whole script the instant grep finds nothing
year_match="$(grep -oP '...' <<< "$raw")"

# RIGHT - `|| true` stops the non-match from tripping set -e
year_match="$(grep -oP '...' <<< "$raw")" || true
```

**`grep` over several files exits 2 when one cannot be read, even if another matched.** GNU grep uses [2 for an error](https://www.gnu.org/s/grep/manual/html_node/Exit-Status.html) unless `-q` found a match, so `matches="$(grep ... a b)" || matches="(none)"` discards real matches. Capture the output, ignore the status, and test whether the output is empty:
```bash
matches="$(grep -H -n 'pattern' "$first" "$second" 2>/dev/null)" || true
echo "${matches:-(no matching lines)}"
```

**A `dpkg-query -f` format needs a trailing `\n`.** A multiarch package returns one record per installed architecture, and without the newline the records run together on one line. Include `${binary:Package}` and read the output line by line.

**`(( EXPR ))` glued inside `[[ ]]` does not do what it looks like it does.** This is a genuine, easy-to-miss bug: it doesn't error, it just silently evaluates wrong:
```bash
# WRONG - looks reasonable, is actually a broken conditional.
# (( RENAME_DIRS )) inside [[ ]] does NOT short-circuit as arithmetic;
# this comparison is not reliable and can pass when it should fail.
if [[ $CONDITION -eq 0 && (( RENAME_DIRS )) ]]; then

# RIGHT - keep them as separate, chained conditionals
if [[ $CONDITION -eq 0 ]] && (( RENAME_DIRS )); then
```
If you write a compound condition mixing `[[ ]]` and `(( ))`, **test it interactively** before trusting it. Don't assume it works because it "looks like other languages."

**String comparison operators (`<`, `>`) inside `[[ ]]` are lexicographic, not numeric: this silently breaks version checks.**
```bash
# WRONG - looks like a version check, is actually comparing strings
# character-by-character. "v9.x" vs "v22.x": '9' sorts after '2', so
# this evaluates false even though 9 is far older than 22.
if [[ "$(node -v)" < "v22" ]]; then

# RIGHT - extract the numeric piece and compare with (( )) arithmetic
node_major="$(node -v | grep -oP '(?<=^v)[0-9]+')"
if (( node_major < 22 )); then
```
Any version string with more than one digit in a position is a candidate for this bug. Test the specific case that would expose it (e.g. comparing a single-digit major version against a double-digit one) before trusting a string-based version check.

**Anything that can legitimately return non-zero as information (not failure) needs a safe calling convention.** A function using exit codes to signal three-way state (e.g. "yes / no / couldn't tell") must never be called as a bare statement:
```bash
# The function itself:
# 0 = true, 1 = false, 2 = "couldn't determine" (caller must handle this
# separately, not silently fall through to the false branch)
is_target_root() {
    local real
    real="$(cd "$1" 2>/dev/null && pwd)" || return 2
    [[ "$real" == "$TARGET_DIR_REAL" ]]
}

# The ONLY safe way to call it and capture which of the three happened:
ROOT_CHECK=0
is_target_root "$some_dir" || ROOT_CHECK=$?
if [[ $ROOT_CHECK -eq 2 ]]; then
    # handle "couldn't tell" as its own case, log it, skip this one
    # item, and move on. Don't abort the whole run over one bad stat.
    ...
fi
```

**An arithmetic statement whose value is zero returns status 1, so a bare `(( count++ ))` aborts the script under `set -e` the first time the counter is 0.** `(( expr ))` returns 0 when the expression is non-zero and 1 when it is zero, and post-increment evaluates to the old value:
```bash
count=0
# WRONG - evaluates to 0, returns 1, and set -e exits the script
(( count++ ))

# RIGHT - the assignment's status does not depend on the value
count=$(( count + 1 ))
```
Use `(( ))` as a condition (`if (( count > 0 ))`), not as a statement that happens to change a variable.

## 13. Functions: `local`, and bash's lack of real return values

Bash can't return structured values, so most helper functions communicate through global variables. Part I §2 covers the general form of this ("document the contract, don't leave it implicit"); this section is bash's specific version of that problem.

```bash
# Finds the LAST standalone 4-digit year (1900-2099) in a string, bounded
# on both sides by a non-alphanumeric character or string edge. Sets
# YEAR_MATCH and YEAR_OFFSET (byte offset of the match); both empty if no
# standalone year is present.
find_last_year() {
    local raw="$1"
    YEAR_MATCH=""; YEAR_OFFSET=""
    YEAR_MATCH="$(grep -oP '(?<![0-9A-Za-z])(19[0-9]{2}|20[0-9]{2})(?![0-9A-Za-z])' <<< "$raw" | tail -1)" || true
    [[ -z "$YEAR_MATCH" ]] && return
    ...
}
```

- Declare every function-local variable with `local`. Untagged variables leak into global scope and can silently corrupt state in a later loop iteration or another function.
- **Never** try to "return" a value via `echo` from a function whose caller needs the assignment to persist: `result="$(some_func)"` runs `some_func` in a subshell, so any *other* global variables it set are invisible to the caller. If a function needs to communicate more than one piece of information, or the caller needs side effects (like setting other globals), set globals directly and document exactly which ones.
- Reset a function's output variables at the very top of the function (`PARSED_OK=0; PARSED_TITLE=""; ...`), before any logic that might `return` early. That guarantees a caller never reads a stale value from the *previous* call when this call bails out.
- At the top of a per-iteration loop body, explicitly reset any variable whose value might leak from a previous iteration into a code path that doesn't happen to overwrite it this time:
  ```bash
  # Reset per-iteration state so a stale value from a previous
  # iteration can never leak into this one's decisions.
  IS_EPISODE=0
  OWN_OK=0; DIR_OK=0; MOVIE_OK=0
  ```

## 14. Filesystem operations: bash's specific tools

Part I §4 states the general destructive-operations standards; the following is how bash meets them in practice.

- **Always `mv -- "$old" "$new"` and `mkdir -p -- "$dir"`.** The `--` stops a filename that happens to start with `-` from being parsed as a flag.
- **Collision policy, concretely:**
  ```bash
  if [[ -e "$new" ]]; then
      if [[ -d "$new" ]]; then
          # mv onto an existing directory nests the source inside it
          # rather than replacing or merging - never safe to force
          # automatically, regardless of what old is.
          echo "SKIPPING (target directory already exists): $new_base"
          continue
      fi
      if (( ! FORCE )); then
          echo "SKIPPING (target already exists, use -f to overwrite): $new_base"
          continue
      fi
  fi
  ```
- **Typed confirmation for the single most destructive operation:**
  ```bash
  read -r -p "This overwrites current data with the ${DATE} backup. Type 'yes' to continue: " CONFIRM
  [[ "$CONFIRM" == "yes" ]] || { echo "Aborted."; exit 1; }
  ```
- **Dry-run as a first-class code path:**
  ```bash
  if (( DRY_RUN )); then
      echo "  [DRY RUN] Would rename/move to: $new"
  else
      mv -- "$old" "$new"
  fi
  ```
  Every function that touches disk should check the dry-run flag itself and skip its mutation: don't rely on every call site remembering to guard it.
- **Stale paths:** canonicalization calls (`cd "$dir" && pwd`) can fail if a directory vanished between enumeration and action; handle that as a distinct, logged, per-item failure, not a script-ending crash.
- **Separate the file pass from the directory pass.** If you rename a file and its containing directory in the same step, you can strand the *next* file that was also going to be renamed inside that same directory; its path (captured before the rename) no longer exists. Do all file-level renames first, then directory-level renames as a distinct second pass over the surviving structure.
- **Guarding against operating on your own starting point:**
  ```bash
  # The directory the script was invoked against is never itself a
  # rename target, no matter how it ends up in the candidate set.
  ROOT_CHECK=0
  check_root "$DIR_PATH" || ROOT_CHECK=$?
  [[ $ROOT_CHECK -eq 0 ]] && continue
  ```
- **Script-relative default paths:**
  ```bash
  # WRONG - "." is the caller's cwd, not a stable location
  BACKUP_DIR="${1:-.}"

  # RIGHT - resolves relative to this script, regardless of caller's cwd
  SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  BACKUP_DIR="${1:-${SCRIPT_DIR}/../backups}"
  ```
  The positional override still works for a deliberate one-off destination; only the *default* needs to be invocation-location-independent.

- **Teeing a run's output to a log file:** with `exec > >(tee -a "$LOG_FILE") 2>&1`, the last lines of a run can print after the shell prompt has returned (observed 2026-11-27 in `llm/scripts/test_stack.sh`). Run the body as a brace group piped to `tee` instead: `{ ... } 2>&1 | tee -a "$LOG_FILE"`. Under `set -o pipefail` the pipeline's status is the group's status, so a failing last command still fails the script. Tested with stubbed commands as an unprivileged user; why the ordering differs is Unknown.

## 15. Concurrency: `flock` and `trap`

```bash
LOCK_HASH="$(printf '%s' "$TARGET_DIR_REAL" | sha256sum | cut -d' ' -f1)"
LOCK_FILE="${LOCK_DIR}/${LOCK_HASH}.lock"
exec 9>"$LOCK_FILE"
if ! flock -n 9; then
    echo "ERROR: another run is already active against $TARGET_DIR" >&2
    exit 1
fi
trap 'rm -f "$LOCK_FILE" 2>/dev/null || true' EXIT
```

- Hash the *canonical* path (after `cd && pwd`), not the raw argument: two different relative paths to the same directory must collide on the same lock.
- Clean up with a `trap ... EXIT`, so the lock releases on normal exit, error, or signal (SIGINT/SIGTERM run EXIT traps in bash; only SIGKILL doesn't, and nothing can protect against that anyway).

**The same `trap ... EXIT` pattern applies to any state that must be restored regardless of how the script exits, not just lock files.** If a script stops a service to safely operate on its data, the service needs to come back up whether the operation succeeds, fails partway, or the script is interrupted:
```bash
docker stop ollama open-webui
trap 'docker start ollama open-webui 2>/dev/null || true' EXIT

# If this fails partway, the trap still fires and restarts both
# services - a failed backup step can't leave things down with no
# recovery path.
docker run --rm -v ollama:/data ... tar czf ollama-backup.tar.gz /data
```
Put the `trap` immediately after the state-changing action it needs to undo, before any step that could fail: not at the end of the script, where a failure earlier would skip registering it entirely.

## 16. Testing bash specifically

Part I §9 states the general testing order; bash's concrete tools for the first two steps:

1. **`bash -n script.sh`** catches syntax errors before you run anything for real. Run it after every edit.
2. **Extract functions for direct unit testing** without needing the whole script's side effects (locking, logging, arg parsing) to run:
   ```bash
   eval "$(sed -n '/^find_last_year()/,/^}/p' rename_plex.sh)"
   find_last_year "Movie Title 2020 1080p BluRay"
   echo "$YEAR_MATCH $YEAR_OFFSET"
   ```
3. **Run a script that refuses root as an unprivileged user.** From a root shell the refusal fires before any logic runs. Drop privileges for the fixture run (`setpriv --reuid=65534 --regid=65534 --clear-groups ./script.sh ...`) and give that user write access to the fixture and to the script's log directory. Used 2026-11-28 to test `subtitle_regroup.sh`.

## 17. Naming conventions (bash)

- `SCREAMING_SNAKE_CASE` for globals and anything set by `getopts`/config (`TARGET_DIR`, `DRY_RUN`, `PARSED_TITLE`).
- `snake_case` for function names (`parse_media_name`, `attempt_rename`).
- A function's "output" globals should share an obvious prefix so their relationship is visible at the call site without needing to check the function body (`PARSED_OK`, `PARSED_TITLE`, `PARSED_YEAR`, all outputs of one parse call).

## Part II-A checklist

- [ ] `set -euo pipefail` at the top of every executable script (a sourced-only file omits it and says so in a header comment; a run-every-check script omits `-e` only, with the same comment); version/dependency checks before any real work
- [ ] `bash -n` passes
- [ ] Every `grep`/similar that can legitimately find nothing has `|| true` (or is inside a conditional)
- [ ] A `grep` over several files is judged by its output, not its exit status
- [ ] Every `dpkg-query -f` format ends in `\n`
- [ ] No `(( ))` glued inside `[[ ]]`; tested any compound condition that looks like it might be
- [ ] No version-string comparison via `[[ x < y ]]`; extracted to a number and compared with `(( ))` instead
- [ ] Every function with a non-zero-meaning exit code has a documented, safe calling convention (`cmd || result=$?`)
- [ ] Counters change with `count=$(( count + 1 ))`, never a bare `(( count++ ))` statement
- [ ] Every `mv`/`mkdir` uses `--`
- [ ] Every function-local variable is declared `local`; no bare `echo`-return from a function whose other globals matter to the caller
- [ ] If the script produces files a normal user must own afterward, it refuses to run as root
- [ ] Any `trap ... EXIT` needed to restore state (locks, stopped services) is registered immediately after the state-changing action, before anything that could fail
- [ ] A log written with `tee` goes through a brace group piped to `tee`, not `exec > >(tee ...)`
- [ ] A script that refuses root is tested as an unprivileged user

---

# Part II-B: Python

Assumes CPython 3. Examples are illustrative. Each section maps to the bash section with the same role in Part II-A.

## 18. Script header and preconditions

```python
#!/usr/bin/env python3
import os
import shutil
import sys

# Version/dependency guards BEFORE anything else runs
if sys.version_info < (3, 10):
    sys.exit(f"ERROR: Python 3.10+ required (current: {sys.version.split()[0]})")

def require(tool: str) -> None:
    if shutil.which(tool) is None:
        sys.exit(f"ERROR: '{tool}' not found on PATH")

require("find")
```

- `sys.version_info` is a named tuple, so it compares directly against a plain tuple. Compare tuples, never version strings (the same lexicographic trap as bash §12).
- `shutil.which` returns `None` when the command is not found, which makes it the precondition check for external tools.
- If the script creates files a normal user needs to own afterward (a venv, a config directory, generated output), refuse to run as root. `os.geteuid()` is available on Unix only, so guard the call on platforms where it may not exist:
  ```python
  if hasattr(os, "geteuid") and os.geteuid() == 0:
      sys.exit("ERROR: do not run this with sudo, it creates files a normal user needs to own.")
  ```

## 19. Errors do not abort by themselves: know the sharp edges

Python has no `set -e`. An exception aborts the script, but a non-zero exit from a child process does not.

**`subprocess.run` does not raise on a non-zero exit unless `check=True`.** With the default `check=False` it returns a `CompletedProcess` and the caller must inspect `returncode`; with `check=True` it raises `subprocess.CalledProcessError`.
```python
# WRONG - a failing command is silently ignored
subprocess.run(["tar", "czf", archive, src_dir])

# RIGHT - a failure raises CalledProcessError
subprocess.run(["tar", "czf", archive, src_dir], check=True)
```

**Pass an argument list, not a string with `shell=True`.** The `subprocess` documentation states that with `shell=True` the application is responsible for quoting all whitespace and metacharacters to prevent shell injection. A list of arguments avoids the shell entirely.

**A bare `except:` or `except Exception: pass` swallows the failure that `set -e` would have surfaced.** Catch the specific exception a call is known to raise, handle it as a distinct logged outcome, and let everything else propagate.

**Three-way outcomes need a return type that cannot be confused with falsy.** A function that answers "yes / no / couldn't tell" returns an enum or `True`/`False`/`None` and the caller tests `is None` explicitly:
```python
def is_target_root(path: str) -> bool | None:
    """True if path is the target root, False if not, None if it could not be resolved."""
    try:
        real = Path(path).resolve(strict=True)
    except OSError:
        return None
    return real == TARGET_DIR_REAL

result = is_target_root(some_dir)
if result is None:
    # "couldn't tell" is its own case: log it, skip this item, move on.
    ...
```
`Path.resolve(strict=True)` raises `OSError` when the path does not exist, which is the "could not resolve" case.

## 20. Functions: return values and state

Python returns real values, so prefer returning a small `NamedTuple` or `dataclass` over setting module-level globals. Part I §2 still applies: document the contract in the docstring.

```python
from typing import NamedTuple

class YearMatch(NamedTuple):
    value: str
    offset: int

def find_last_year(raw: str) -> YearMatch | None:
    """Return the LAST standalone 4-digit year (1900-2099) in raw, or None."""
    ...
```

- A mutable default argument (`def f(items=[])`) persists across calls. Use `None` and create the list inside the function.
- Declare module-level state with a name that shows it is state (`SCREAMING_SNAKE_CASE`) and mutate it only through one function. If a function must set several outputs, return them together instead of assigning globals.
- At the top of a per-iteration loop body, reset any variable whose value could leak from the previous iteration into a path that does not overwrite it.

## 21. Filesystem operations

- Use `pathlib.Path` for path handling. `Path.mkdir(parents=True, exist_ok=True)` mimics `mkdir -p`; with `exist_ok=False` (the default) it raises `FileExistsError` if the target exists.
- **Collision policy, concretely.** `Path.rename` replaces an existing file silently on Unix and raises `FileExistsError` on Windows, so the same call has two meanings across platforms. Check explicitly and decide:
  ```python
  if new.exists():
      if new.is_dir():
          # shutil.move onto an existing directory moves the source inside it,
          # so a directory target is never safe to force automatically.
          log.warning("SKIPPING (target directory already exists): %s", new.name)
          continue
      if not force:
          log.warning("SKIPPING (target already exists, use -f to overwrite): %s", new.name)
          continue
  ```
  `shutil.move(src, dst)` moves `src` inside `dst` when `dst` is an existing directory, which is the same nesting trap as Unix `mv`.
- **Exclusive creation.** `open(path, "w")` truncates an existing file. `open(path, "x")` is exclusive creation and raises `FileExistsError` if the file exists. Use `"x"` wherever overwriting would be data loss.
- **Dry-run as a first-class code path:**
  ```python
  if dry_run:
      log.info("[DRY RUN] Would rename/move to: %s", new)
  else:
      old.rename(new)
  ```
  Every function that touches disk checks the dry-run flag itself.
- **Stale paths.** `Path.resolve(strict=True)` raises `OSError` when the path does not exist; handle it as a distinct, logged, per-item failure, not a script-ending crash. `Path.exists()` returns `False` for a path that is invalid, inaccessible or missing, so it cannot distinguish "gone" from "permission denied"; use `Path.stat()` when the distinction matters.
- **Relative `Path.rename` targets resolve against the current working directory**, not the directory of the `Path` object. Pass absolute targets.
- **Script-relative default paths:**
  ```python
  # WRONG - "." is the caller's cwd, not a stable location
  backup_dir = Path(args.backup_dir or ".")

  # RIGHT - resolves relative to this script, regardless of caller's cwd
  SCRIPT_DIR = Path(__file__).resolve().parent
  backup_dir = Path(args.backup_dir) if args.backup_dir else SCRIPT_DIR.parent / "backups"
  ```
- Separate the file pass from the directory pass, exactly as in §14.

## 22. Concurrency and cleanup

`fcntl.flock` with `fcntl.LOCK_EX | fcntl.LOCK_NB` is the non-blocking exclusive lock. The module is Unix only. A failed acquisition raises `OSError` with `errno` set to `EACCES` or `EAGAIN` depending on the OS; check for both.

```python
import errno
import fcntl
import hashlib

lock_hash = hashlib.sha256(str(target_dir_real).encode()).hexdigest()
lock_file = open(LOCK_DIR / f"{lock_hash}.lock", "w")
try:
    fcntl.flock(lock_file, fcntl.LOCK_EX | fcntl.LOCK_NB)
except OSError as exc:
    if exc.errno in (errno.EACCES, errno.EAGAIN):
        sys.exit(f"ERROR: another run is already active against {target_dir}")
    raise
```

- Hash the canonical path (`Path.resolve()`), not the raw argument.
- The lock is released when the file object is closed or the process exits. Keep the file object alive for the whole run.
- **Restore state with `try`/`finally` or a context manager, registered immediately after the state-changing action.**
  ```python
  subprocess.run(["docker", "stop", "ollama", "open-webui"], check=True)
  try:
      subprocess.run(["docker", "run", "--rm", "-v", "ollama:/data", "...", "tar", "czf", "ollama-backup.tar.gz", "/data"], check=True)
  finally:
      subprocess.run(["docker", "start", "ollama", "open-webui"], check=False)
  ```
- `atexit` handlers run in reverse registration order. They do not run when the process is killed by a signal Python does not handle, on a fatal internal error, or on `os._exit()`. Prefer `try`/`finally` for cleanup tied to a block of work, and use `atexit` only for process-wide cleanup.

## 23. Testing Python specifically

1. **`python3 -m py_compile script.py`** catches syntax errors before you run anything for real. Run it after every edit.
2. **Import functions for direct unit testing.** Guard the entry point so importing has no side effects:
   ```python
   if __name__ == "__main__":
       sys.exit(main())
   ```
   Then test a function in isolation:
   ```bash
   python3 -c "from clean_text import find_last_year; print(find_last_year('Movie Title 2020 1080p BluRay'))"
   ```
3. Part I §9 items 3 to 6 (real-data check, idempotency, reproduce-then-fix, reproduction entries) apply unchanged, and the tests stay outside the repository.

4. **Use the standard library's `unittest` for a script that has no other dependencies**, so the suite runs without a venv:
   - `@unittest.expectedFailure` pins a known defect: a failing test counts as a success and a passing test counts as a failure, so the fix forces the marker to be removed ([unittest docs](https://docs.python.org/3/library/unittest.html)). Keep the reproduction with a comment naming the cause.
   - `@unittest.skipUnless(condition, reason)` guards tests over input that is not in the repository (a gitignored personal library); the reason names the missing directory so a skip is never silent.
   - `self.subTest(...)` inside a loop over several inputs reports each failing input separately.
   - Run the suite with `python3 -I`: isolated mode ignores `PYTHON*` environment variables and keeps the script's directory and the user site-packages off `sys.path` ([Python docs](https://docs.python.org/3/using/cmdline.html)). Load the module under test by path with `importlib.util.spec_from_file_location`, so no `sys.path` edit is needed.
   - Test the command line by running the script as a subprocess with `[sys.executable, "-I", script_path, ...]`, covering exit codes, stderr text, and that a second identical run writes nothing.
   - To test a script with third-party imports without its venv, load it under `mock.patch.dict(sys.modules, stubs)`. Load a sibling module by path first and include it in `stubs`, because `-I` keeps the script's directory off `sys.path`. Keep connections and other side effects out of module level.

## 24. Naming conventions (Python)

- `SCREAMING_SNAKE_CASE` for module-level constants and configuration (`TARGET_DIR`, `EDITION_PATTERNS`).
- `snake_case` for functions, methods and variables (`parse_media_name`, `attempt_rename`).
- `PascalCase` for classes, `NamedTuple` and `dataclass` types (`YearMatch`).
- Related outputs travel together in one named return type instead of sharing a global prefix.

## Part II-B checklist

- [ ] Shebang is `#!/usr/bin/env python3`; version check uses `sys.version_info` tuple comparison
- [ ] External tools are checked with `shutil.which` before any real work
- [ ] Every `subprocess.run` has `check=True` or an explicit `returncode` check
- [ ] No `shell=True` with interpolated input; arguments are passed as a list
- [ ] No bare `except:` and no `except Exception: pass`
- [ ] Three-way outcomes return a type the caller tests with `is None` or an enum, not a falsy value
- [ ] No mutable default arguments; related outputs return together in one named type
- [ ] Every overwrite decision is explicit (`exists()` check, or `open(..., "x")` for exclusive creation)
- [ ] Rename targets are absolute; default paths resolve from `Path(__file__)`
- [ ] Locks use `fcntl.flock(LOCK_EX | LOCK_NB)` with both `EACCES` and `EAGAIN` handled
- [ ] State restoration uses `try`/`finally` placed immediately after the state-changing action
- [ ] `python3 -m py_compile` passes; the entry point is guarded by `if __name__ == "__main__":`
- [ ] A known defect is pinned with `@unittest.expectedFailure` and a cause comment, not left as a failing test or deleted
- [ ] Tests of a script with third-party imports stub them through `sys.modules`, and importing the script has no side effects
- [ ] If the script produces files a normal user must own afterward, it refuses to run as root

---

# Part II-C: JavaScript and Node.js

Assumes Node.js; TypeScript notes are marked. Examples are illustrative. Each section maps to the bash section with the same role in Part II-A.

## 25. Script header and preconditions

```js
#!/usr/bin/env node
import process from 'node:process';

// Version/dependency guards BEFORE anything else runs
const nodeMajor = Number(process.versions.node.split('.')[0]);
if (nodeMajor < 20) {
  console.error(`ERROR: Node.js 20+ required (current: ${process.versions.node})`);
  process.exit(1);
}
```

- Extract the numeric major and compare numbers, never version strings (the same lexicographic trap as bash §12).
- `process.geteuid()` is available on POSIX platforms only (not Windows or Android). Guard the call:
  ```js
  if (typeof process.geteuid === 'function' && process.geteuid() === 0) {
    console.error('ERROR: do not run this with sudo, it creates files a normal user needs to own.');
    process.exit(1);
  }
  ```
- For TypeScript, set `"strict": true` in `tsconfig.json`. It enables the whole strict-mode family of checks (`strictNullChecks`, `noImplicitAny`, and others), and the TypeScript documentation warns that newer compiler versions may add checks under this flag, so upgrades can introduce new type errors.

## 26. Errors: unhandled rejections and exit codes

A rejected promise that nobody handles is the Node equivalent of an unchecked exit code, and a script that sets the wrong exit code reports success to cron or CI.

- **The default `--unhandled-rejections` mode is `throw`:** Node emits `unhandledRejection`, and if no hook is set it raises the rejection as an uncaught exception. `warn`, `warn-with-error-code` and `none` downgrade that to a warning or silence it, so never pass them in a script that must fail loudly. `strict` raises the rejection as an uncaught exception, and emits `unhandledRejection` only if that exception is handled.
- **Await every promise.** A promise that is created and never awaited or `.catch()`-ed is the JavaScript form of a bare `grep` that `set -e` would have caught.
- **Prefer `process.exitCode` over `process.exit()`.** `process.exitCode` sets the status used when the process exits gracefully, and the Node documentation recommends it because `process.exit()` can cut off pending stdout writes. An uncaught exception exits with `1` and overrides `process.exitCode`.
  ```js
  main().catch((err) => {
    console.error(err);
    process.exitCode = 1;
  });
  ```
- **Catch the specific error code, rethrow the rest.** Handle a known `err.code` as a distinct logged outcome; do not wrap a whole function in an empty `catch`.
- **Three-way outcomes** return a discriminated value (`'yes' | 'no' | 'unknown'`) rather than a boolean plus a thrown error, and the caller handles `'unknown'` as its own case.

## 27. Functions: return values and state

JavaScript returns real values; prefer returning one object over mutating module-level state. Part I §2 still applies: document the contract in a comment above the function.

```js
/**
 * Finds the LAST standalone 4-digit year (1900-2099) in a string, bounded
 * on both sides by a non-alphanumeric character or string edge.
 * Returns { value, offset }, or null if no standalone year is present.
 */
function findLastYear(raw) {
  ...
}
```

- Declare every variable with `const` or `let`. In an ES module the code is strict by default; in a CommonJS file add `'use strict'` as the first statement so an undeclared assignment throws instead of silently creating a global.
- At the top of a per-iteration loop body, declare per-iteration state inside the loop so it cannot leak from the previous iteration.
- A function with several outputs returns them together in one object, not through shared module-level variables.

## 28. Filesystem operations

- **Exclusive copy.** `fs.copyFile` overwrites by default; pass `fs.constants.COPYFILE_EXCL` and the copy fails if the destination already exists.
  ```js
  await fs.promises.copyFile(src, dest, fs.constants.COPYFILE_EXCL);
  ```
- **Directory creation.** `fs.mkdir` with `recursive: false` (the default) fails with `EEXIST` when the directory exists; with `recursive: true` an existing directory is not an error and missing parents are created. Choose deliberately, because the default form is the safer collision check and the recursive form is the `mkdir -p` equivalent.
- **Removal.** `fs.rm` needs `recursive: true` to remove a directory and `force: true` only to ignore a path that does not exist. `force` does not make removal safe; treat any call with both options as a destructive operation under Part I §4.
- **Collision policy before a rename.** Check explicitly whether the destination exists, decide skip, force or fail, and log it:
  ```js
  const targetExists = await fs.promises.access(newPath).then(() => true, () => false);
  if (targetExists) {
    console.log(`SKIPPING (target already exists): ${path.basename(newPath)}`);
    continue;
  }
  ```
  This check cannot tell "absent" from "inaccessible"; both become `false`. When the distinction matters, inspect the error code instead of discarding it.
- **Dry-run as a first-class code path:**
  ```js
  if (dryRun) {
    console.log(`  [DRY RUN] Would rename/move to: ${newPath}`);
  } else {
    await fs.promises.rename(oldPath, newPath);
  }
  ```
  Every function that touches disk checks the dry-run flag itself.
- **Script-relative default paths.** `process.cwd()` is the caller's directory; resolve defaults from the module's own location instead:
  ```js
  // ES modules
  const SCRIPT_DIR = path.dirname(fileURLToPath(import.meta.url));
  const backupDir = argBackupDir ?? path.join(SCRIPT_DIR, '..', 'backups');
  ```
  In a CommonJS file use `__dirname` in place of the `import.meta.url` line.
- Separate the file pass from the directory pass, exactly as in §14.

## 29. Concurrency and cleanup

- **Lock with an exclusive create, scoped to the target.** `fs.mkdir` without `recursive` fails with `EEXIST` when the path exists, so creating a lock directory named after a hash of the canonical target path guards one target without blocking others:
  ```js
  const lockHash = createHash('sha256').update(targetDirReal).digest('hex');
  const lockDir = path.join(LOCK_DIR, `${lockHash}.lock`);
  try {
    await fs.promises.mkdir(lockDir);
  } catch (err) {
    if (err.code === 'EEXIST') {
      console.error(`ERROR: another run is already active against ${targetDir}`);
      process.exit(1);
    }
    throw err;
  }
  ```
  The lock directory persists if the process dies without running cleanup (for example SIGKILL); an operator must remove it by hand. Hash the canonical path from `fs.realpath`, not the raw argument.
- **Restore state with `try`/`finally`, registered immediately after the state-changing action.**
  ```js
  await run('docker', ['stop', 'ollama', 'open-webui']);
  try {
    await run('docker', ['run', '--rm', '-v', 'ollama:/data', '...', 'tar', 'czf', 'ollama-backup.tar.gz', '/data']);
  } finally {
    await run('docker', ['start', 'ollama', 'open-webui']).catch(() => {});
  }
  ```
- **`process.on('exit')` listeners must be synchronous.** The Node documentation says they "must only perform synchronous operations," and queued async work is abandoned once they finish. Do async cleanup before exit, in a `finally` block or a signal handler.
- **Signals.** Installing a `SIGINT` or `SIGTERM` listener removes the default behavior (reset terminal mode and exit with `128 + signal number`), so the handler must end the process itself, after cleanup. `SIGKILL` and `SIGSTOP` cannot have listeners. The documentation does not say that `'exit'` listeners run on signal-driven termination; do not rely on that.
  ```js
  for (const signal of ['SIGINT', 'SIGTERM']) {
    process.on(signal, async () => {
      await cleanup();
      process.exit(1);
    });
  }
  ```

## 30. Testing Node.js specifically

1. **`node --check script.js`** syntax-checks the script without executing it. Run it after every edit. For TypeScript, set `noEmit` (or pass `--noEmit`) so `tsc` type-checks without producing output files.
2. **Export functions and guard the entry point** so importing has no side effects, then test a function in isolation with the project's test runner. In an ES module, run `main()` only when the file is the entry point.
3. Part I §9 items 3 to 6 (real-data check, idempotency, reproduce-then-fix, reproduction entries) apply unchanged, and the tests stay outside the repository.

## 31. Naming conventions (JavaScript)

- `SCREAMING_SNAKE_CASE` for module-level constants and configuration (`TARGET_DIR`, `EDITION_PATTERNS`).
- `camelCase` for functions and variables (`parseMediaName`, `attemptRename`).
- `PascalCase` for classes and TypeScript types and interfaces (`YearMatch`).
- Related outputs travel together in one returned object instead of sharing a global prefix.

## Part II-C checklist

- [ ] Node version check compares the numeric major, never a version string
- [ ] Root check is guarded with `typeof process.geteuid === 'function'`
- [ ] No `--unhandled-rejections` mode of `warn`, `warn-with-error-code` or `none` in a script that must fail loudly
- [ ] Every promise is awaited or has a `.catch()`
- [ ] Failure sets `process.exitCode` (or exits non-zero explicitly); `process.exit()` is not called while writes are pending
- [ ] Every `catch` handles a specific `err.code` and rethrows the rest
- [ ] Every overwrite decision is explicit (`COPYFILE_EXCL`, an existence check, or non-recursive `mkdir`)
- [ ] Every `fs.rm` with `recursive` or `force` is treated as a destructive operation with a dry-run path
- [ ] Default paths resolve from the module's own location, not `process.cwd()`
- [ ] Locks are scoped to the canonical target; the stale-lock-on-SIGKILL limitation is documented
- [ ] State restoration uses `try`/`finally` placed immediately after the state-changing action; no async work in `process.on('exit')`
- [ ] Signal handlers perform cleanup and then end the process themselves
- [ ] `node --check` passes (and `tsc --noEmit` for TypeScript); `strict` is enabled in `tsconfig.json`
- [ ] If the script produces files a normal user must own afterward, it refuses to run as root
