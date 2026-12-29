# Web Toolkit

Bash scripts that bring web projects into exact parity with one
chosen profile, at three different starting points: new, existing, and
legacy (pre-migration). Each project is built under one **profile**: a
self-contained baseline for one category of site (`vite-react` for
client-routed SPAs deployed through GitHub Pages, `astro-static` for
prerendering static-site generation, `vite-react-cloudflare` for
client-routed SPAs deployed to Cloudflare, `vite-react-themed` for
`vite-react` with the shared SCSS library). Profiles are never mixed;
see "Master/child relationship" below for why.

Pieces that several sites share (components, hooks, style partials) ship as
**packs**: a profile defines them and a project opts in; see "Packs" below.

## Contents

- [Layout](#layout) and [Prerequisites](#prerequisites)
- [The scripts](#the-scripts), [Quick reference](#quick-reference) and [Usage](#usage)
- [Master/child relationship](#masterchild-relationship), [Manifest](#manifest) and [Tool roles](#tool-roles)
- [Packs](#packs) and [Hand-authored files](#hand-authored-files-are-never-auto-applied)
- Baselines: [vite-react](#vite-react-version-and-tooling-baseline), [vite-react-cloudflare](#vite-react-cloudflare-baseline),
  [vite-react-themed](#vite-react-themed-baseline) and [astro-static](#astro-static-baseline)
- [Build and publish](#build-and-publish), [Logging and `.gitignore`](#logging-and-gitignore) and [Design notes](#design-notes)

## Layout

```
web-toolkit/
├── README.md          (this file)
├── .gitignore
├── logs/               (generated at runtime, gitignored, see Logging below)
├── configs/
│   └── base/
│       └── profiles/
│           ├── vite-react/             (client-routed SPA, see Master/child relationship)
│           ├── vite-react-themed/      (vite-react plus the shared SCSS library and packs)
│           ├── vite-react-cloudflare/  (client-routed SPA deployed to Cloudflare, with packs)
│           └── astro-static/           (prerendering static-site generation)
└── scripts/
    ├── site.sh
    ├── site_init.sh
    ├── site_update.sh
    ├── css_guard.sh
    ├── css_guard.py
    ├── site_convert.sh
    ├── site_verify.sh
    ├── site_preflight.sh
    ├── site_migrate.sh
    ├── site_serve.sh
    ├── legacy_inventory.sh
    ├── layout_review.sh
    ├── layout_review_helper.py
    ├── layout_audit.py
    ├── color_audit.sh
    ├── color_audit.py
    ├── a11y_gather.sh
    ├── a11y_static.py
    ├── a11y_axe.py
    ├── shared_apply.sh
    ├── shared_audit.sh
    ├── shared_audit_files.py
    ├── shell_audit.sh
    ├── shell_audit_report.py
    ├── pack_check.py
    ├── site_inspect.sh
    ├── site_inspect_report.py
    ├── site_css_check.sh
    ├── site_images.py
    ├── lint.sh
    ├── config.sh
    └── lib/
        └── common.sh
```

Every profile directory holds `manifest.json` (see Manifest below), `package.json`, `tool-roles.json`
and the files the manifest names. The React profiles also hold `tsconfig.json`, `tsconfig.app.json`,
`tsconfig.node.json`, `.oxlintrc.json`, `.nvmrc`, `vite.config.ts` and a workflow under
`.github/workflows/` (`deploy.yml`, or `deploy-cloudflare.yml` for `vite-react-cloudflare`).
`astro-static` holds `tsconfig.json`, `eslint.config.js`, `.nvmrc`, `astro.config.mjs` and
`src/content.config.ts`. Every profile except `vite-react` holds `scripts/check_styles.py` and
`scripts/check_styles.sh`. A profile with
packs also holds the pack files and seeds under `src/` and `public/app/img/` (see Packs below), and
`vite-react-themed` holds the shared SCSS under `src/styles/base/` and `src/styles/utilities/`.

All commands below assume you are running from `web-toolkit/` (the repo root), invoking scripts as
`./scripts/<name>.sh`. If you prefer to `cd scripts/` first, use `./<name>.sh` instead; pick one and stay
consistent, since the two are not interchangeable mid-session without adjusting every relative
`--master-config`/`--target`/`--source` path you pass in.

## Prerequisites

Linux only. `bash` 4.0+, `node` 20+ (see below), `npm`, `git`, `jq`, `flock`
(`util-linux`), `sha256sum` (`coreutils`): all standard on any Linux
distribution. Every script checks for these at startup and fails
immediately with a clear error if one is missing (see `lib/common.sh`).
The shared-library scripts and `scripts/check_styles.py` also need `python3`. `site_images.py` also
needs the Python package Pillow with WebP support (`python3 -m pip install pillow`). `scripts/lint.sh` also
needs `shellcheck`, which it installs through `apt` when it is missing.

The `vite-react` profile's `package.json` sets `engines.node` to
`^20.19.0 || >=22.12.0`, and its `.nvmrc` pins `24`. The startup check
compares the Node major version only, so a Node 20 older than 20.19
passes the check but does not satisfy `engines`.

None of these scripts should be run with `sudo`. They create
`node_modules`, `dist`, and git commits that need to belong to your
normal user account; running as root will make those unusable
afterward and each script refuses to start under `EUID 0`.

## The scripts

| Script | Starting point | What it does |
|---|---|---|
| `site_init.sh` | Nothing, or a directory with no `package.json` | Scaffolds a new project via the chosen profile's `scaffold_command`, brings it into parity with that profile |
| `site_update.sh` | An existing project | Re-enforces parity with the chosen profile, runs that profile's route parity check if `manifest.json` declares one; with `--apply` it first runs `css_guard.sh` and refuses when the compiled CSS would change beyond margin, padding and gap |
| `site_convert.sh` | A legacy gulp+nunjucks project | Inventories the legacy project for LLM-assisted conversion, then scaffolds via `site_init.sh` under the chosen profile |
| `site_verify.sh` | An existing project; dependencies are installed first when `node_modules` is missing | Runs the target's `type-check` script (else `tsc -b`), `npm run build` and `npm run lint` in the target and reports PASS or FAIL for each, with source context for type errors; the completion check after `site_init.sh` or `site_update.sh` |
| `legacy_inventory.sh` | A legacy gulp+nunjucks site | Read-only report of the site's git state, `package.json`, files, gulp tasks, templates, data and assets; with `--dump` it also writes the source files a port is written from |
| `site.sh` | One or all of the projects named in `scripts/config.sh` | Runs `site_update.sh`, `site_preflight.sh` and `site_verify.sh` over them and prints one summary line per project; see below |
| `site_serve.sh` | One or all of the projects named in `scripts/config.sh` | Starts `npm run dev` in each project with uncommitted, untracked or unpushed changes, or no upstream branch; `--list` prints which qualify and why and starts nothing; Ctrl-C stops every server it started; each server's output goes to `logs/dev/PROJECT.dev.log` |
| `site_preflight.sh` | An existing project, before changing it | Applies `site_update.sh` to a temporary copy, verifies the copy before and after, and lists the files that would change; the real project is never written |
| `css_guard.sh` | An existing project | Applies `site_update.sh --apply` to a temporary copy, compiles `src/styles/main.scss` before and after with the project's Sass, and fails on any difference outside margin, padding and gap that the project's `docs/style_profile_*.md` does not list under "## 1.5 Pack adoption exceptions" as `` `selector { property }` | reason ``; skipped when the project has no Sass or no `main.scss`; `--max-shown N` sets how many refused differences it prints (default `CSS_GUARD_MAX_SHOWN` in `config.sh`, 40; 0 prints every one); `site_update.sh --apply` runs it first |
| `shared_apply.sh` | Existing projects | Applies one registered shared-library candidate to the toolkit and its sites: a change that makes a file identical in every site that carries it while each site keeps its own values. Refuses to write unless the candidate's gate passes for every site in scope and every target file is committed and unmodified |
| `shared_audit.sh` | Every project in `scripts/config.sh` | Read-only audit, by phase, of what the projects hold in common; reads each project's committed `HEAD` and writes reports under `logs/shared/` |
| `shell_audit.sh` | Every project | Read-only; groups the sites' shell files by kind and base name and reports how the variants differ; writes under `logs/shared/shell/` |
| `pack_check.py` | A profile's packs and a project | Read-only; `variables` lists the Sass variables a pack's stylesheets use that the project's utilities do not define (`site_update.sh` runs it for the packs a project adopts and counts each as drift); `profiles` lists pack files that differ between profiles and `tokens` the tokens a pack reads that its seed lacks (`site.sh packs` runs both); writes nothing |
| `site_inspect.sh` | One project, any profile | Read-only inventory of the project's committed `HEAD` against the profiles; writes `<project>_inventory.md` and `<project>_files.tsv` under `logs/shared/inspect/` |
| `site_css_check.sh` | One project, any profile, with `node_modules` | `record` builds the project and hashes the CSS it emits; `compare` builds again and checks the hashes against that record, under `logs/shared/css/` |
| `site_images.py` | One or more projects, any profile | Converts each project's tracked PNG and JPEG images to WebP (a JPEG lossy at quality 78, a PNG lossless, the EXIF orientation applied, the longest edge capped at 2000 pixels) and rewrites every reference to them. It leaves an icon, a manifest entry, a share image, a file with no static reference, a file whose path a template or glob can build and an animated PNG alone, each with its reason in the report. A dry run unless `--apply`, which refuses a project with uncommitted changes and restores every file when a step fails; writes the report to `logs/site_images_<UTC timestamp>.txt` |
| `lint.sh` | The toolkit's own scripts | Runs shellcheck at warning level over every `.sh` file under `scripts/` and a syntax check over every `.py` file; exits non-zero when one has a finding |
| `check_scripts.sh` | Every repository under the projects directory | Runs `check_scripts.py`, which checks each tracked shell and Python script against the rules of `docs/style_guide_script.md` that a program can decide, and writes one line per finding to `logs/check_scripts_<UTC time>.txt`; `-r` names the directory of repositories, `-q` writes the summary only, and a repository name limits the run. A script excuses a rule in its first 30 lines with `# check_scripts: skip RULE reason`. Exits 1 when a script has a finding |
| `site_migrate.sh`, `layout_review.sh`, `layout_review_helper.py`, `color_audit.sh` | A site moving onto a profile | Migration phases and audits of a site against its original build; see "Migration and audit scripts" below |
| `a11y_gather.sh`, `a11y_static.py`, `a11y_axe.py` | The sites named in `a11y_gather.sh` | Read-only WCAG 2.2 Level A and AA audit of each site's source and, with `-r`, of its built pages; see "Accessibility audit" below |

`site_init.sh`, `site_update.sh` and `site_convert.sh` require both `--master-config`
(the profiles root) and `--profile` (which one), and default to a
**dry run**: they report what they'd do and write nothing until you
pass `--apply`. `site_preflight.sh` takes the same three flags as `site_update.sh` and has no dry run because it never writes to the project, only to temporary copies. `legacy_inventory.sh` takes `--target` (and optionally `--dump`), needs no profile and never writes to the target. `site_verify.sh` takes `--target` (and optionally `--install` and `--context`) and has no dry run: its steps only read the project and
write build output (`dist/`, `node_modules/.tmp`) inside the target.
Each of these six writes a log to `logs/<target-basename>.<command>.log` (`<command>` is the script name without its
`site_` or `legacy_` prefix),
resolved relative to the script's own location (`scripts/../logs`,
i.e. `logs/`) rather than `/tmp` (see Logging below).

None of these scripts publish anything (no `git push`, no deploy
trigger). They stop at local,
reviewable file changes; publishing is a separate, manual step; see
"Build and publish" below.

`site.sh` runs `site_update.sh`, `site_preflight.sh` and `site_verify.sh` over one
project or all of them. It reads `scripts/config.sh` for the projects,
the one profile each is managed under, and the paths it uses, so it
needs neither `--master-config` nor `--profile`. Its commands are
`projects`, `status`, `drift` (an `site_update.sh` dry run), `preflight`,
`verify`, `update`, `serve` (`site_serve.sh`: `npm run dev` for each
project with changes), `packs` (`pack_check.py profiles` and `tokens`), `inspect` (`site_inspect.sh`: a read-only
inventory of a project), `csscheck` (`site_css_check.sh`: the hashes of the CSS a build
emits), `images` (`site_images.py`: WebP conversion of the images of a project) and
`scratch` (a copy of the master config to
try a profile change on); `drift`, `preflight` and `verify` print one summary line per project
and save the full output under `logs/site/`. `site.sh help` lists
them.

`site_update.sh`'s route parity check (comparing `App.tsx`'s routes against
`vite.config.ts`'s SPA-routing `routes` array) is only meaningful for a
profile that actually has client-side routing in the first place.
Rather than guess this from whether `App.tsx` happens to exist,
`site_update.sh` reads the resolved profile's `manifest.json`
`route_parity_check` field: `"vite-react-spa"` runs the check, anything else skips it with an
explicit log line stating why, not a silent file-not-found fallback.
All four profiles declare `"none"`: none of their
`vite.config.ts` files has a `routes` array to compare.

### Shared-library scripts

`shared_apply.sh` moves a project onto a pack; the audit scripts measure
what the projects share. Only `shared_apply.sh` writes to a project, and
it commits and pushes nothing.

```bash
./scripts/shared_apply.sh --list
./scripts/shared_apply.sh footer-styles
./scripts/shared_apply.sh footer-styles --apply
./scripts/site.sh drift
./scripts/site.sh verify
```

`--list` names every registered candidate. A candidate name alone is a
dry run: it prints the planned edits, runs the gate on every site in
scope and writes only the log. `--sass PATH` names the Sass executable
for a candidate that compiles stylesheets; the default is each site's
`node_modules/.bin/sass`. `--apply` writes only when the candidate's gate passes for
every site in scope and every target file is committed and unmodified.
One candidate runs at a time; after `--apply`, `site.sh drift` and
`site.sh verify` check every project, and the toolkit and each site are
committed separately.

### Migration and audit scripts

These scripts move a site onto a profile and compare the result with the
site's original build. None commits or pushes. Output goes to the terminal
and to `logs/migrate/SITE_PHASE.log`.

```bash
./scripts/site_migrate.sh SITE verify
./scripts/layout_review.sh SITE gather
```

| Script | Purpose |
|---|---|
| `site_migrate.sh SITE PHASE` | One phase of a migration: `apply`, `deps`, `clean`, `fixaudit`, `audit`, `layout` or `verify`. `verify` runs the stale-reference scan, the style checker, lint, `npm audit` at high and up, the build, the built-CSS scan, the color audit and the layout audit |
| `color_audit.sh`, `color_audit.py` | Build the original (a commit before the migration) and the current site, and compare the colors each renders. `site_migrate.sh audit` runs them |
| `layout_audit.py` | Compares type, spacing and layout of the two builds at several widths. `site_migrate.sh layout` runs it with the Python in `LAYOUT_PY` (default `~/.venvs/layout_audit/bin/python`, a virtual environment with `playwright` and its Chromium). It reads `LAYOUT_AUDIT_TOLERANCE` and `LAYOUT_AUDIT_PROBE` |
| `layout_review.sh SITE MODE` | `gather` and `verify` print the remaining layout differences with their markup and rules; `grep` and `diff` search the original against the working tree; `accept "REASON"` writes the remaining differences into the site profile's `## 0.18 Layout audit exceptions` table and is the only mode that writes |

The audits read the original ref from `original_ref()` in
`site_migrate.sh` and the original theme from `original_theme()`; a new site
is added to both.

### Accessibility audit

`a11y_gather.sh` gathers WCAG 2.2 Level A and AA evidence for the sites in its `SITES` list.
It reads the sites and writes only its log, `logs/a11y_gather_<UTC timestamp>.txt`; the
terminal gets the path and the line count.

```bash
./scripts/a11y_gather.sh -i
./scripts/a11y_gather.sh -s SITE
./scripts/a11y_gather.sh -r
```

| Script | Purpose |
|---|---|
| `a11y_gather.sh [-s SITE] [-r] [-i]` | Per site: the style profile's accessibility rules and exceptions, the style checker's result, the static scan and, with `-r`, the rendered audit. `-s` limits the run to one site. `-i` downloads axe-core into `A11Y_AXE_DIR` (default `~/.cache/web-toolkit/axe-core`) and exits |
| `a11y_static.py SITE_DIR` | Scans the site's markup, scripts, styles and content for patterns that map to success criteria and prints one `FINDING`, `ABSENT`, `PRESENT` or `SUMMARY` line each. A `FINDING` is a candidate for review, not a verdict |
| `a11y_axe.py -d DIST -a AXE_JS` | Renders a built `dist/` in headless Chromium at 1280px and 375px in both color schemes, then at 320px for reflow, and reports the axe-core results, keyboard order, focus visibility, reflow and control sizes. `a11y_gather.sh -r` runs it with the Python in `LAYOUT_PY` (default `~/.venvs/layout_audit/bin/python`); `A11Y_BROWSER` names a Chromium or Chrome binary to use in place of the one Playwright installed |

Each site needs a `dist/` from `npm run build` before `-r`. A text and background pair listed in the table after the `**3.5.2**` paragraph of the site's style profile is reported as `EXCEPTION` and is not counted as a violation.

## Quick reference

Every `site_init.sh`, `site_update.sh` and `site_convert.sh` invocation needs
`--master-config ./configs/base` and one `--profile`; `site_verify.sh` needs
only `--target`. PROFILE is `vite-react`, `vite-react-themed`, `vite-react-cloudflare` or `astro-static`.
Substitute your own `--target`/`--source` paths; `--apply`
is omitted below (dry run); add it to actually write anything.

| Task | Command |
|---|---|
| New project | `./scripts/site_init.sh --master-config ./configs/base --profile PROFILE --target ../my-new-site` |
| Re-sync an existing project | `./scripts/site_update.sh --master-config ./configs/base --profile PROFILE --target ../my-existing-site` |
| Convert legacy site to `vite-react` | `./scripts/site_convert.sh --source ../old-site --target ../new-site --master-config ./configs/base --profile vite-react` |
| Convert legacy site to `astro-static` | `./scripts/site_convert.sh --source ../old-site --target ../new-site --master-config ./configs/base --profile astro-static` |
| Inventory a legacy site | `./scripts/legacy_inventory.sh --target ../old-site` |
| Same, plus a dump of its source files | `./scripts/legacy_inventory.sh --target ../old-site --dump` |
| Assess a project before changing it | `./scripts/site_preflight.sh --master-config ./configs/base --profile vite-react --target ../my-existing-site` |
| Verify a project (type check, build, lint) | `./scripts/site_verify.sh --target ../my-existing-site` |
| Same, running `npm install` first | `./scripts/site_verify.sh --target ../my-existing-site --install` |
| Drift of every project | `./scripts/site.sh drift` |
| Preflight of every project | `./scripts/site.sh preflight --skip-baseline` |
| Verify one project | `./scripts/site.sh verify PROJECT` |
| Start `npm run dev` for every project with changes | `./scripts/site.sh serve` (`--list` only prints them) |
| Inventory a project against its profile | `./scripts/site.sh inspect PROJECT` |
| Check that a change leaves the built CSS unchanged | `./scripts/site.sh csscheck record PROJECT`, then `./scripts/site.sh csscheck compare PROJECT` after the change |
| Convert the images of a project to WebP (dry run, then write) | `./scripts/site.sh images PROJECT`, then `./scripts/site.sh images PROJECT --apply` |
| Audit one site's accessibility, source only | `./scripts/a11y_gather.sh -s SITE` |
| Same, adding the rendered audit (after `npm run build` in the site) | `./scripts/a11y_gather.sh -s SITE -r` |
| Copy the master config to try a profile change | `./scripts/site.sh scratch /tmp/master`, then `./scripts/site.sh preflight --master-config /tmp/master` |
| Re-sync a project and enforce one pack | `./scripts/site_update.sh --master-config ./configs/base --profile vite-react-themed --target ../my-existing-site --pack scroll` |
| List shared-library candidates | `./scripts/shared_apply.sh --list` |
| Dry run of one candidate | `./scripts/shared_apply.sh footer-styles` |
| Apply it | `./scripts/shared_apply.sh footer-styles --apply` |

See "Usage" below for what each command actually does; see
"Master/child relationship" for why `--profile` isn't optional and
can't be stacked.
## Usage

### New project

```bash
./scripts/site_init.sh --master-config ./configs/base --profile vite-react --target ../my-new-site --apply
```

Runs the profile's `scaffold_command` (`npm create vite@latest ...
--template react-ts` for `vite-react`; `npm create astro@latest ...`
for `astro-static`), then brings `package.json` into parity (the
profile's scripts/dependencies win, child-only keys, none yet on a
fresh scaffold, would be preserved) and overwrites every file in the
profile's `manifest.json` `always_copy` list with the profile's
versions, and appends each line the manifest's `required_lines` names
that a file lacks (the `.env` lines in `.gitignore`). The scaffold tool
ships its own default config files;
`copy_template_file` always overwrites rather than skipping on an
existing file, so the profile's versions replace them. `site_init.sh` then
runs `npm install` itself once parity is applied (skipped in a dry
run), so there's no separate install step to run afterward. Stops
with a warning to hand-review each file in `manifest.json`'s
`hand_authored` list.

`--target` may be an existing directory that has no `package.json`, for
example a fresh clone holding only a `LICENSE`. `site_init.sh` then scaffolds
into a staging directory named `.<target-name>.init-stage.XXXXXX` beside
the target and moves each scaffolded entry into the target. An entry
whose name already exists in the target is kept, logged as skipped and
discarded with the staging directory, so the target's own files are never
overwritten by the scaffold. The profile's `always_copy` files are then
applied as usual and do overwrite. A directory that has a `package.json`
is refused: use `site_update.sh`.

After `site_init.sh --apply`, run the verification gate. `site_init.sh` has
already run `npm install`:

```bash
./scripts/site_verify.sh --target ../my-new-site
```

`site_verify.sh` runs the project's `type-check` script when its
`package.json` has one (else `tsc -b`), then `npm run build` and
`npm run lint`, reports each result, and exits non-zero if any fails.

The scaffold command runs from the target's parent directory with the
target's own name, because create-vite 9.3.4 created an absolute path
under the current directory. `vite-react`'s command passes
`--no-interactive`; without it create-vite prompts for a linter and an
immediate install and starts the dev server. `site_init.sh` runs the
command without `eval`, splitting its words on whitespace, so an
argument in `scaffold_command` must not contain a space.

The `astro-static` command prompts for nothing beyond npm's confirmation to install `create-astro`. The profile's `package.json` lists `typescript-eslint`, `@eslint/js` and `globals` (the config declares browser globals), so a fresh `astro-static` project passes `npm run type-check`, build and lint through `site_verify.sh`.

### Existing project

```bash
./scripts/site_update.sh --master-config ./configs/base --profile vite-react --target ../my-existing-site
```

Run without `--apply` first; it reports what's out of parity (which
`package.json` keys the profile would force to a different value,
which `always_copy` files don't byte-for-byte match the profile, which `required_lines` entries a project file lacks, and, for a profile whose `manifest.json` declares one, the route parity
check) without writing
anything. Add `--apply` to actually write the parity-enforcing changes.
`site_update.sh` does not run `npm install`; after `--apply`, run it in the
target and then `./scripts/site_verify.sh --target <dir>`.

`--apply` refuses to start in two cases. If the target has uncommitted
or untracked changes it stops, unless you pass `--allow-dirty`, which
first writes a backup tarball to `logs/backups/` (without `.git`,
`node_modules` or `dist`). If the profile declares `deploy_branch` and
the target's default branch differs, it stops until the branch is
renamed. Both checks are skipped when the target is not a git work
tree; a dry run only reports them.

For a project that is not yet on the profile, run
`./scripts/site_preflight.sh --master-config ./configs/base --profile
<name> --target <dir>` first. It reports the project's drift, verifies
an unmodified copy, applies the update to a second copy, lists the
files that changed, and verifies that copy again. It needs network
access for `npm install`, and `--keep` leaves the copies in place.
For a profile like `vite-react` or `astro-static`, whose `manifest.json`
declares `"route_parity_check": "none"`, that check is skipped outright with a
log line saying why, rather than silently no-op'd on missing files.

The route-parity check itself (when it runs) is grep-based, not a real
parser: it expects a flat string-literal `path="..."` style (as used
throughout this profile's own templates) and will miss a route path
built from a template literal or split across lines. It correctly
excludes dynamic segments (`:id`) and the catch-all (`*`) from the
comparison, since those can't appear in the static pre-render `routes`
array either.

### Legacy site: read-only inventory

```bash
./scripts/legacy_inventory.sh --target ../old-site --dump
```

Reports git state, `package.json`, top-level entries, files by
extension, gulpfile task names, templates with tag counts and
include/extends targets, data files and `CNAME`, scripts and styles, and
the 20 largest assets, then with `--dump` writes the gulpfile, readme,
`.gitignore`, `CNAME`, `dev/pages`, `dev/templates`, `dev/data`, `dev/js`
(files over 30000 bytes as their first 40 lines) and the `dev/scss`
entry files, so a port is written from the real files. Output goes to
the terminal and `logs/<target-basename>.inventory.log`. `site_convert.sh
--apply` runs it with `--dump` on its `--source`, so a conversion run
writes both this log and `site_convert.sh`'s JSON inventory (below), which
resolves each page's `extends`/`includes` and counts shared macros.

### Legacy gulp+nunjucks project

```bash
./scripts/site_convert.sh --source ../old-site --target ../new-site \
  --master-config ./configs/base --profile vite-react --apply
```

This does **not** attempt to auto-convert nunjucks templates into the
target profile's components; that's a semantic re-authoring task, not
a mechanical one, and treating it as automatable is how a conversion
script produces confidently wrong output. Instead it builds a
structured JSON inventory at
`logs/inventory/<target-basename>_inventory.json`:

```json
{
  "pages": [
    { "path": "pages/example.njk", "extends": "base.njk", "includes": ["header.njk", "card.njk"] }
  ],
  "shared_macros": [
    { "macro": "example_card", "used_in_files": 5 }
  ]
}
```

- `pages` resolves each template's `{% extends %}` parent and `{%
  include %}` children, so an LLM conversion pass gets one page's full
  assembled context at once instead of a base template and its
  fragments with no stated relationship.
- `shared_macros` is the highest-value signal in the inventory: a
  macro used across multiple templates is a de facto reusable
  component candidate, close to a mechanical mapping to a component
  with props under whichever profile is the conversion target.

This inventory logic is itself profile-agnostic: it describes the
legacy *source*, not the target profile, so nothing about it changes
based on `--profile`.

This is also a grep-based extraction, not a real nunjucks parser;
known limitation: a macro or include referenced via a computed/variable
path (not a literal string) won't be found.

With `--apply`, `site_convert.sh` writes the inventory, runs
`legacy_inventory.sh --dump` on the source (output in
`logs/<source-basename>.inventory.log`; a failure there is a warning,
not an abort) and then calls `site_init.sh` to scaffold the target project skeleton against the same
`--master-config`/`--profile` you passed in. That scaffold is at full
profile parity from the moment it's created; nothing left to do there.
What's left is entirely the content-porting work `site_convert.sh`
deliberately doesn't automate. In order:

1. **Read the inventory.** Open
   `logs/inventory/<target-basename>_inventory.json`. `shared_macros`
   is sorted by nothing in particular; re-sort or scan it yourself for
   the highest `used_in_files` counts first, those are your best
   component candidates.
2. **Author each shared macro as a real component before touching any
   page**, highest `used_in_files` first. Under `vite-react`, a
   component under `src/components/`; under `astro-static`, an
   `.astro` component under `src/components/`. Every page that used
   that macro will import this component instead of duplicating markup.
3. **For `astro-static` only: define the content-collection schema in
   `src/content.config.ts` before porting any page**, if pages will be
   stored as collection entries rather than standalone `.astro` files.
   This file is in `manifest.json`'s `hand_authored` list for exactly
   this reason: it has to exist and match your actual content shape
   before content depending on it can be added.
4. **Port pages one at a time, using `pages`' `extends`/`includes`
   fields to know what to gather.** For each entry, that page's real
   content is spread across its base template plus every included
   fragment; assemble all of them (or point an LLM conversion pass at
   all of them together) as one unit, not the base template alone.
   Route the ported result per profile: a new `<Route>` in
   `App.tsx` for `vite-react` (plus whatever SPA-fallback the project's
   own `vite.config.ts` needs for a direct link to that route); a new
   page file or collection entry for `astro-static`.
5. **Migrate the assets each page's template chain actually
   references** (images, fonts) to the profile's convention
   (`public/` for either profile, or `src/assets/` if the profile's
   own template already uses that pattern) as you port that page, not
   as a separate bulk pass afterward, so a missing asset surfaces
   immediately against the one page that needs it.
6. **Build after every page, not once at the end.** `npm run build`
   (both profiles use this script name). A break introduced by page 3
   should be caught before page 4 is ported on top of it.
7. **Run `site_update.sh` against the finished project once every page is
   ported.** This is the actual completion check: a clean, no-drift
   report means the converted project is genuinely on the profile with
   nothing project-specific left over from the conversion process
   itself, not just "the pages look right."
8. **Only after step 7 reports no drift**, treat the conversion as
   done and retire the legacy source.

Nothing enforces this order or tracks partial progress across
sessions; if a conversion spans multiple sessions, note which pages
are ported yourself (a checklist in the new repo, an issue, whatever
fits): `site_convert.sh` doesn't have a "half-converted" state of its own to
resume from.

## Master/child relationship

**A profile is the single source of truth for its category of site.
There is no drift between a profile and a child built under it, ever,
and profiles are never mixed within one project.**

A `vite-react` SPA and an `astro-static` prerendering site aren't two
variations of the same thing that happened to diverge; they're
different categories with different baselines by necessity (a
client-routed SPA produces one `index.html` for every route; a
prerendering generator produces a distinct file per route with its own
`<head>`, so no shared file set can honestly serve both). Forcing one
universal file set across every project is what would make "single
source of truth" too rigid to fit a project like this; letting each
project pick its own arbitrary config per-file is what reintroduces the
drift this toolkit exists to prevent. A profile is the resolution:
exactly one enforced baseline per category, chosen once per project, at
`site_init.sh` time, never layered or overridden afterward.

- For anything a profile declares (a script, a dependency and its
  version, `tsconfig.json`, `.oxlintrc.json`, `.nvmrc`), every child
  under that profile matches it exactly. If one child needs a new
  package that other children under the same profile will also need,
  it gets added to that profile directly, not pinned per-child, not
  layered on top via a second config. The profile is edited, and every
  child under it is re-synced via `site_update.sh`.
- A child may still declare `dependencies`/`devDependencies`/`scripts`
  entries its profile doesn't mention at all; those are genuinely
  project-specific (an MDX plugin for a blog, a payments SDK for a
  storefront) and are left untouched. **Exception:** a package or
  config file that fills the same role as something the profile already
  provides is not "unmentioned" just because its key name differs;
  see Tool roles below.
- `--master-config` takes exactly one directory (the profiles root),
  and `--profile` takes exactly one name, in every script. There is no
  overlay flag and no repeatable form for either: a single source of
  truth per category is the only way to guarantee no per-child version
  drift, and mixing pieces of two profiles on one project would be the
  same drift risk one level up.

### Manifest

`manifest.json` declares, per profile, which files are brought to byte-for-byte parity and which are
hand-authored and only warned about. It is not a fixed filename list: `apply_master_config` in `lib/common.sh`
reads the manifest of whichever profile was resolved for the run and has no file list of its own. An
`always_copy` entry whose file is missing from the profile only logs a warning and is skipped, so a typo in a
manifest fails quietly.

| Profile | `always_copy` | `hand_authored` |
|---|---|---|
| `vite-react` | `tsconfig.json`, `tsconfig.app.json`, `tsconfig.node.json`, `.oxlintrc.json`, `.nvmrc`, `.github/workflows/deploy.yml` | `vite.config.ts` |
| `astro-static` | `tsconfig.json`, `eslint.config.js`, `.nvmrc`, `scripts/check_styles.py`, `scripts/check_styles.sh` and the seven shared SCSS library files under `src/styles/base/` and `src/styles/utilities/` | `astro.config.mjs`, `src/content.config.ts` |
| `vite-react-cloudflare` | `tsconfig.json`, `tsconfig.app.json`, `tsconfig.node.json`, `.oxlintrc.json`, `.nvmrc`, `.github/workflows/deploy-cloudflare.yml`, `scripts/check_styles.py`, `scripts/check_styles.sh` | `vite.config.ts` |
| `vite-react-themed` | see "vite-react-themed: baseline" below | `vite.config.ts` |

`package.json` is merged field by field, never copied. The fields come from the manifest's optional
`merge_fields` list (default: `scripts`, `dependencies`, `devDependencies`; `vite-react` adds `engines` and
`type`). For an object field the profile's value wins on any shared key and child-only keys are preserved;
for a scalar field such as `type` the profile's value replaces the child's. The target's `name`, `version`,
`private` and every field not listed stay as they are. `package.json` must not be listed in `always_copy`:
the copy runs after the merge and would overwrite the child-only keys the merge just preserved.

The other manifest fields; each is a no-op when absent:

| Field | Effect |
|---|---|
| `merge_fields` | The `package.json` fields the merge covers (above) |
| `requires_files` | Files the target must have (`vite-react` requires `package-lock.json`, since its workflow runs `npm ci`); a missing one counts as drift |
| `review_patterns` | `{file, pattern, message}` entries that warn when the target's file matches the pattern (`vite-react` warns on `outDir` in `vite.config.ts`, because the workflow uploads `./dist`); a warning, not drift |
| `deploy_branch` | The branch the profile's workflow triggers on (`main`); `site_update.sh` compares it with the target's default branch (`origin/HEAD`, else the checked-out branch), counts a mismatch as drift, and refuses `--apply` until it is fixed, since the workflow would never trigger |
| `required_lines` | A map from a project file to lines it must contain (every profile requires at least `.env`, `.env.*` and `!.env.example` in `.gitignore`; a profile may require more); `site_update.sh` and `site_init.sh` append each missing line after the file's existing content, keep every other line, and count a file with a missing line as drift |
| `packs` | A map from a pack name to the pack's `files` and `seed` lists, enforced only for the packs a run names (see Packs below) |
| `structural_markers` | A map from a `hand_authored` file to the marker string it must contain, which catches a file that is still the scaffold tool's untouched default; `site_init.sh` reports a missing marker as a to-do reminder right after a fresh scaffold (and skips the check in a dry run, since the target does not exist yet), `site_update.sh` counts it as drift |
| `scaffold_command` | The `npm create ...` invocation `site_init.sh` runs, since a Vite scaffold and an Astro scaffold are different tools |
| `route_parity_check` | Which named check, if any, `site_update.sh` runs for this profile (see "The scripts" above) |

### Tool roles

A key-by-key merge has a blind spot on its own: if a child has
`"lint": "eslint ."` and an `eslint` devDependency, and the profile's
lint role is filled by `oxlint` instead, the merge forces
`scripts.lint` to the profile's value but has no way to know `eslint`
the *devDependency* is now an orphan: `eslint` isn't a key the profile
mentions, so a pure key-by-key merge preserves it as if it were a
legitimate, unrelated, project-specific package.

Each profile's own `tool-roles.json` closes this gap. It's optional
per profile (absent means this step is a no-op for that profile), and
maps a role name to the packages and config files that role
supersedes. `vite-react`'s:

```json
{
  "lint": {
    "superseded_packages": ["eslint", "typescript-eslint", "tslint", "standard"],
    "superseded_package_patterns": [
      "^@eslint/",
      "^@typescript-eslint/",
      "^eslint-plugin-",
      "^eslint-config-",
      "^eslint-import-resolver-"
    ],
    "superseded_package_json_fields": ["eslintConfig"],
    "review_script_patterns": ["eslint", "tslint"],
    "superseded_config_files": [
      "eslint.config.js",
      "eslint.config.mjs",
      "eslint.config.cjs",
      "eslint.config.ts",
      "eslint.config.mts",
      "eslint.config.cts",
      ".eslintrc",
      ".eslintrc.js",
      ".eslintrc.cjs",
      ".eslintrc.mjs",
      ".eslintrc.yaml",
      ".eslintrc.yml",
      ".eslintrc.json",
      ".eslintignore",
      "tslint.json"
    ]
  },
  "deploy_mechanism": {
    "superseded_packages": ["gh-pages"],
    "superseded_scripts": ["predeploy", "deploy"],
    "review_script_patterns": ["gh-pages"],
    "superseded_config_files": []
  }
}
```

`superseded_packages` matches exact names; the
`superseded_package_patterns` regexes cover the plugin, config and
resolver packages whose names vary by project (`eslint-plugin-*`,
`eslint-config-*`, `@typescript-eslint/*`). `globals`, which the Vite
scaffold's ESLint config imports, is not listed: it is not an ESLint
package and a project may import it directly.

This closes more than a linter-naming gap. `vite-react` deploys
through the `actions/deploy-pages` Actions-artifact flow, not the
`gh-pages` branch-publish CLI, so `gh-pages` is declared superseded
under a `deploy_mechanism` role and gets stripped from any child the
same way `eslint` gets stripped in favor of `oxlint`; its
`superseded_scripts` entry also removes the old `predeploy` and
`deploy` scripts. `astro-static`'s `tool-roles.json` strips `gh-pages`
under the same role but does not remove those scripts, because that
profile's manifest copies no workflow to replace them:

```json
{
  "deploy_mechanism": {
    "superseded_packages": ["gh-pages"],
    "superseded_config_files": []
  }
}
```

Each role in `tool-roles.json` can use these keys, all optional:

| Key | Effect |
|---|---|
| `superseded_packages` | Exact package names removed from `dependencies` and `devDependencies` |
| `superseded_package_patterns` | Regexes (jq `test`) matched against those names; a name already in `superseded_packages` is skipped |
| `superseded_scripts` | Exact names of the child's scripts removed, with each script's command logged (the old `predeploy` and `deploy` hooks of `gh-pages`); a name the profile itself declares in `scripts` is skipped |
| `superseded_package_json_fields` | Top-level `package.json` fields removed (for example `eslintConfig`) |
| `superseded_config_files` | Config files deleted from the target if present |
| `review_script_patterns` | Regexes matched against the child's own scripts; a match is a warning only, and scripts the profile itself declares are skipped, since the merge overwrites them |

`remove_superseded_tooling` in `lib/common.sh` reads the resolved
profile's `tool-roles.json` and applies these for every role before
`merge_package_json` ever reads the target's `package.json`, so in an
applied run a package removed here is never also logged as
"child-only, preserved". It runs automatically as the first step of
`apply_master_config`, so both `site_init.sh` and `site_update.sh` enforce it,
for whichever profile was resolved. An invalid `tool-roles.json` is logged as a warning
and its role checks are skipped; an invalid regex in it is logged and
skipped on its own. Neither stops the run, unlike an invalid
`manifest.json`.

**This is a maintained list, not a one-time setup, and that's expected
rather than a gap to eventually close.** `tool-roles.json` only detects
what it's told to detect: a newly-released competing linter, test
runner, bundler, or deploy mechanism that isn't yet added to the
relevant role's `superseded_packages`/`superseded_config_files` will
sit there undetected, the same blind spot this file exists to close for
the tools already listed. Keeping each profile's list current as its
ecosystem changes is an ongoing part of maintaining that profile, the
same way keeping `package.json`'s own pinned versions current is, not
a defect in the mechanism itself (style_guide_script.md §6: a keyword list
is only as complete as what's been added to it, and that's a real,
accepted tradeoff of matching by name at all, not a bug to fix later).

## Packs

A pack is a named set of files that a profile ships to the projects that
adopt it, so one implementation reaches every adopter byte for byte. A
profile defines its packs in the `packs` field of its `manifest.json`:

```json
"packs": {
  "scroll": {
    "files": ["src/components/ScrollToTop.tsx", "src/hooks/useScrolledPast.ts", "src/utils/scrollToTop.ts"],
    "seed": ["public/app/img/icon-arrow-up.svg"]
  }
}
```

- `files` are overwritten on every `site_update.sh --apply`, like `always_copy`.
- `seed` files are copied only when absent. After the first copy the site
  owns them: a config module with the site's values, a style tokens file,
  an image.
- A run enforces only the packs it names: `site_update.sh --pack NAME`
  (repeatable), also accepted by `site_init.sh`, `site_preflight.sh` and
  `site_convert.sh`. `PROJECT_PACKS` in `scripts/config.sh` lists each
  project's packs and `project_pack_args` turns that list into `--pack`
  arguments; a project absent from `PROJECT_PACKS` takes no pack.
  `PROJECT_PACKS` is the record of which project adopts which pack.
- A pack dropped from a project leaves its files behind.

| Pack | Files | Seed | Defined in |
|---|---|---|---|
| `theme` | `src/components/ThemeToggle.tsx`, `src/utils/theme.ts` | `src/utils/theme.config.ts` | themed, cloudflare |
| `scroll` | `src/components/ScrollToTop.tsx`, `src/hooks/useScrolledPast.ts`, `src/utils/scrollToTop.ts` | `public/app/img/icon-arrow-up.svg` | themed, cloudflare |
| `section` | `src/components/PageSection.tsx` | none | themed, cloudflare |
| `layout` | `src/hooks/useElementHeight.ts` | none | themed, cloudflare |
| `footer` | `src/components/Footer.tsx`, `src/components/Footer.astro` | `src/utils/footer.config.ts` | themed, cloudflare, astro |
| `header` | `src/components/Header.tsx`, `src/components/Nav.tsx` | `src/utils/header.config.ts`, `src/utils/nav.config.ts` | themed only |
| `footer-styles` | `src/styles/components/_footer.scss` | `_footer-tokens.scss` | themed, cloudflare, astro |
| `buttons-styles` | `src/styles/components/_buttons.scss` | `_buttons-tokens.scss` | themed, cloudflare, astro |
| `header-styles` | `src/styles/components/_header.scss` | `_header-tokens.scss` | themed, cloudflare |
| `nav-styles` | `src/styles/components/_nav.scss` | `_nav-tokens.scss` | themed only |
| `sections-styles` | `src/styles/components/_sections.scss` | `_sections-tokens.scss` | themed, cloudflare |
| `page-layout` | `src/components/Layout.tsx` | `src/utils/layout.config.ts` | themed only |
| `header-bar-styles` | `src/styles/components/_header-bar.scss` | `_header-bar-tokens.scss` | cloudflare, astro |
| `theme-toggle-styles` | `src/styles/components/_theme-toggle.scss` | `_theme-toggle-tokens.scss` | themed, cloudflare, astro |

`vite-react` defines no pack.

How a pack lets sites differ without a second copy:

- **Component packs** read the site's values from the seeded
  `src/utils/<pack>.config.ts`. `theme.ts` imports `THEME_TOGGLE` and
  `DEFAULT_THEME` from `theme.config.ts`; `Footer.tsx` imports
  `FOOTER_LINE_ONE` and `FOOTER_LINE_TWO` from `footer.config.ts`.
- **Style packs** hold `property: tokens.$name;` lines and load the
  site's seeded `_<component>-tokens.scss` with `@use '<component>-tokens'
  as tokens;`. The tokens file sets each token to a value or to `null`;
  Sass omits a declaration whose value is `null`, so a site that leaves a
  token `null` compiles exactly as before. The site's own `main.scss`
  keeps the `@use` line that loads the partial, because the load order is
  the cascade.
- **Requirements.** The `header` pack needs the `theme` and `scroll`
  packs; its candidate fails the gate for a project that does not list
  them. The `nav-styles` pack styles the menu of the `header` pack's
  `Nav.tsx`; a project lists it only when `nav.config.ts` names menu
  entries.
- **Variables.** A style pack reads Sass variables that the project's `src/styles/utilities/_variables.scss` defines (`$button-return-top`, `$header-container`, `$header-height-mobile`, the spacing and breakpoint tokens). `site_update.sh` runs `pack_check.py variables` for the packs it enforces and counts each variable the project does not define as drift.
- **Adoption never changes a page.** A candidate moves a project onto a
  pack only when the project's file equals the pack's copy apart from the
  values the seed holds, and, for style packs, when the project's compiled
  CSS is identical before and after (blank lines ignored).

### The 404 page

A site's 404 page is a centered notice with one copy pattern: the
heading `404`, one short line in the site's voice, and a link back to
the homepage. A site that adopts the `sections-styles` pack builds it
from the pack's classes. The under-construction page uses the same
markup with its own text.

```tsx
<div className="content content--center">
  <div className="section__container">
    <div className="section__content section__content--notice">
      <div>
        <h1>404</h1>
        <p>One short line.</p>
        <p><a href="/">Return to the homepage</a></p>
      </div>
    </div>
  </div>
</div>
```

- `.content--center` is the pack's centering modifier: it centers its
  child both ways and sets no height.
- `.content` is the site's own rule in `_page.scss`: a minimum height
  of the viewport less the footer reserve and any fixed header. The
  modifier centers inside that height.
- `.section__content--notice` is the pack's circle. A site sets its
  colors through the `$notice-*` tokens in `_sections-tokens.scss`.
- A site whose 404 page is not the circle keeps its own look. It uses
  the same copy pattern where it has copy, names its centering
  modifier `.content--center`, and gives the element that carries it a
  minimum height of the viewport less the header and footer space.

## Hand-authored files are never auto-applied

GitHub Pages has no server-side rewrite, so a hard refresh or direct
link to any route but `/` 404s unless something serves that route's
HTML directly. The `vite-react` baseline's `vite.config.ts` is the
React plugin only and does not handle this; a project with client-side
routes adds its own mechanism to its own `vite.config.ts` (for example
a plugin that copies `dist/index.html` to `dist/404.html`), which is
one reason that file is hand-authored.

Every profile's `manifest.json` names at least one file that mixes
structural and instance-specific concerns and is therefore never
copied, only warned about: `vite-react`'s `vite.config.ts` (the React
plugin is structural; image processing, dev-server proxies, hardcoded
ports, a project's own SPA-fallback plugin and its own routes are not)
and `astro-static`'s `astro.config.mjs` plus `src/content.config.ts`
(the latter's content-collection schema is inherently per-project: a
serial-fiction site's chapter frontmatter and a blog's post
frontmatter are different shapes). Copying any of these wholesale
would leak one project's specifics into every other one under the same
profile. Both `site_init.sh` and `site_update.sh` print a warning pointing at
each `hand_authored` file that exists in the profile, for manual
review instead of touching it; these are the files you edit by hand
every time, profile policy notwithstanding.

## vite-react: version and tooling baseline

What this profile pins and why it can be trusted, not a copy of the
values themselves, which live in
`configs/base/profiles/vite-react/package.json` and would only go
stale here if repeated.

The projects under this profile pass `tsc -b`, `npm run build` and
`npm run lint` and deploy through GitHub Actions. `./scripts/site.sh projects` shows which profile each
project is managed under. The original reasons for choosing each tool are not
recorded here: Unknown.

- **Vite 8 and `@vitejs/plugin-react` 6.**
  [rolldown/rolldown#9330](https://github.com/rolldown/rolldown/issues/9330)
  reports roughly 7× higher dev-server memory footprint than Vite 7
  (title: "rolldown 1.0.0-rc.18 in vite 8 dev mode"). As of
  2026-11-22 the issue page does not show whether it is open or
  closed, and no fix is confirmed. Whether the projects are
  affected is Unknown: dev-server memory was not measured. Re-evaluate
  if dev-server memory becomes a problem.
- **Node.** `engines.node` is `^20.19.0 || >=22.12.0`, merged into
  every child by `site_update.sh`. `.nvmrc` pins `24`, and the deploy
  workflow reads it through `node-version-file`.
- **TypeScript `~7.0.2`** with project references: `tsconfig.json`
  references `tsconfig.app.json` and `tsconfig.node.json`, and `build`
  is `tsc -b && vite build`.
- **oxlint is the linter** (`lint` is `oxlint`). `.oxlintrc.json`
  enables the `react`, `typescript` and `oxc` plugins, sets
  `react/rules-of-hooks` to error and `react/only-export-components`
  to warn, and sets `typescript/no-explicit-any` to error. That last
  rule is in oxlint's Restriction category and oxlint enables only
  correctness rules by default, so it has to be listed explicitly.
  ESLint is superseded; see Tool roles.
- **`react-router-dom` is not pinned by the profile.** A project that
  uses it keeps its own version (as a child-only key, preserved).
  Confirm routing after any major bump the project makes itself.
- **No `postcss.config.js`, `autoprefixer`, or `browserslist` field.**
  This is a decision, not a gap; add them only if a specific project
  needs a stated browser-support policy, don't add them by default
  just because their absence looks unusual.

### Authoring App.tsx

No script touches `App.tsx`: it isn't in any profile's `manifest.json`
at all, and it's the one file with real page content in it, not
infrastructure config. Two things worth knowing when writing it by
hand under `vite-react`:

- Entry-file naming isn't universal. Vite's own scaffold defaults to
  `main.tsx`; some projects use `index.tsx` with a two-tier stylesheet
  pattern instead (a base CSS import in the entry file, a separate
  Sass layer in `App.tsx`). Neither is a rule this profile enforces;
  match whatever convention the actual project already uses.
- If `App.tsx` ends up with a near-identical wrapper repeated per
  route (the same layout component around every page, only the path,
  title, and data differing), generate it from a mapped array of
  `{path, title, Component, data}` instead of reproducing that block
  once per route. The same rule as style_guide_script.md §3 for shell
  duplication, applied to a file this toolkit does not manage.

## vite-react-cloudflare: baseline

The `vite-react` baseline with a Cloudflare deploy in place of GitHub
Pages. Package versions live in
`configs/base/profiles/vite-react-cloudflare/package.json` and are not
repeated here.

- **Scaffold:** `npm create vite@latest {target} -- --template react-ts
  --no-interactive`, from the profile's `scaffold_command`.
- **Always-copy files:** `tsconfig.json`, `tsconfig.app.json`,
  `tsconfig.node.json`, `.oxlintrc.json`, `.nvmrc`,
  `.github/workflows/deploy-cloudflare.yml`,
  `scripts/check_styles.py` and `scripts/check_styles.sh`.
- **Hand-authored:** `vite.config.ts`. `site_update.sh` warns and does not
  copy it, and checks that it contains `@vitejs/plugin-react`. It also
  flags any `outDir` setting, because the deploy uploads `./dist`
  through wrangler's `assets.directory` and the two must match
  `wrangler.jsonc`.
- **Merged `package.json` fields:** `scripts`, `dependencies`,
  `devDependencies`, `engines` and `type`. `package-lock.json` is
  required.
- **Deploy:** `deploy-cloudflare.yml` lints, type-checks the Worker,
  builds, applies D1 migrations and deploys the Worker on a push to
  `main`. Pull requests run lint, type-check and build only. It
  expects a D1 binding named `DB` and Worker sources in `worker/` with
  their own `tsconfig.json`, both set in the project's `wrangler.jsonc`.
  Operational facts for the Worker, D1 and Access setup are in
  `runbook_cloudflare.md`.
- **Route parity check:** none.
- **Packs:** eleven (see Packs): the themed profile's thirteen without `header`, `nav-styles` and
  `page-layout`, plus `header-bar-styles`.

## vite-react-themed: baseline

The `vite-react` baseline plus the shared SCSS library of the base site
(`patrick-petrushonis`). Package versions live in
`configs/base/profiles/vite-react-themed/package.json`.

- **Always-copy files:** those of `vite-react`, plus
  `scripts/check_styles.py`, `scripts/check_styles.sh`,
  `src/styles/utilities/_functions.scss`,
  `_helpers.scss`, `_index.scss`, `_mixins.scss`, `_themes.scss`, and
  `src/styles/base/_app-root.scss`, `_base.scss`, `_grid.scss`. `_app-root.scss` exists
  only in React sites.
- **Packs:** thirteen (see Packs): the `theme`, `scroll`, `section`, `layout`,
  `footer`, `header` and `page-layout` components and hooks, and the
  `footer`, `buttons`, `header`, `nav`, `theme-toggle` and `sections` style partials.
- **Not in the profile:** `src/styles/utilities/_variables.scss`,
  `src/styles/main.scss`, the `components/` partials that are not packs
  and the site's `docs/style_profile_<site>.md`. They are the site's own
  customization, as are the seeded files of each pack.
- **Hand-authored, merged `package.json` fields, deploy, route parity
  check:** as in `vite-react`.

## astro-static: baseline

The prerendering profile: one `index.html` per route, each with its own `<head>`. Package versions live in
`configs/base/profiles/astro-static/package.json` and are not repeated here.

- **Scaffold:** `npm create astro@latest`, from the profile's `scaffold_command`, which passes `--no-git`.
- **Always-copy files:** `tsconfig.json`, `eslint.config.js`, `.nvmrc`, `scripts/check_styles.py`, `scripts/check_styles.sh` and the seven
  shared SCSS library files under `src/styles/base/` and `src/styles/utilities/`.
- **Hand-authored:** `astro.config.mjs` and `src/content.config.ts`. `site_update.sh` warns and does not copy
  them; the content-collection schema is per project.
- **Lint:** the profile's `package.json` lists `typescript-eslint`, `@eslint/js` and `globals`, which its
  `eslint.config.js` imports; a fresh project passes `npm run type-check`, build and lint through `site_verify.sh`.
- **Tool roles:** `gh-pages` is superseded under `deploy_mechanism`, and no script is removed, because the
  profile's manifest copies no workflow to replace them.
- **Deploy:** the profile ships no workflow.
- **Route parity check:** none.
- **Packs:** five (see Packs): `footer`, `footer-styles`, `buttons-styles`, `header-bar-styles` and
  `theme-toggle-styles`.

## Build and publish

The `vite-react` profile deploys through GitHub Actions, not a
`gh-pages` branch. `.github/workflows/deploy.yml` is in the profile's
`always_copy` list, so `site_update.sh --apply` puts the same workflow in
every child. On a push to `main` it runs `npm ci`, `npm run lint` and
`npm run build`, then uploads `dist/` and deploys with
`actions/deploy-pages`; pull requests run lint and build only. Nothing
in this toolkit triggers it: commit and push are separate, manual
steps.

One-time setup per repo, in GitHub (not scripted):

- Settings → Pages → Source is **GitHub Actions**. A custom domain is
  set on the same page, not through a `CNAME` file.
- If the first deploy is rejected by the `github-pages` environment's
  deployment-branch rule, allow `main` in that environment.
- A workflow error of "Resource not accessible by integration" or "Get
  Pages site failed: Not Found" means Pages is not configured or
  enabled for the repo; deleting a `gh-pages` branch can leave Pages in the
  "Not Found" state until Source is set again.

Locally, `npm run build` builds to `dist/`, and `site_verify.sh` runs the
whole gate (type check, build, lint).

**Submodule children: Unknown.** `deploy.yml` is profile-wide, so `site_update.sh --apply` copies it
into a submodule child too, and it would deploy from the child's own
repo on a push to `main`. A build-only workflow variant
(`deploy.build-only.yml`) is not part of
this profile, and a profile cannot select a different file per child.
Whether any project is such a child is Unknown.

**If a project scaffolded via `site_init.sh` is meant to become a submodule
of another repo, don't scaffold
it with `--target` pointed inside that parent repo's working tree to
get there.** No profile's `scaffold_command` initializes git on
its own (`create-vite` never does by default; `astro-static`'s command
already passes `--no-git` explicitly), so nesting the target there
doesn't create an embedded-repo warning: it just leaves plain files
sitting inside the parent's own tree with no `.git` of their own. The
real risk is `git add`/`git commit` inside the parent absorbing those
files directly into the parent's own tracked history before a
submodule relationship exists at all; untangling that afterward
(removing them from the parent's tracked tree without deleting the
actual files, then re-adding properly) is real, avoidable work. Push
the scaffolded project to its own remote first, then run
`git submodule add <remote-url> <path>` from inside the parent repo,
which clones fresh from that remote; only then does the parent's git
know what's meant to live at that path.

## Logging and `.gitignore`

Every script's `LOG_FILE`, and `site_convert.sh`'s inventory JSON, resolve
under `logs/` at the repo root (`logs/`) via `init_log_file` in
`lib/common.sh`: never `/tmp`, and never dependent on the caller's
current directory. This matches the same script-relative-default
principle already applied to `.nvmrc`/master-config resolution
elsewhere in these scripts (style_guide_script.md §4: a default output path
should resolve relative to the script's own location, not the caller's
cwd).

`site.sh` saves each project's full output to `logs/site/PROJECT.COMMAND.txt`.
`site_migrate.sh` writes `logs/migrate/SITE_PHASE.log`, `color_audit.sh` builds its two trees under
`logs/color_audit/SITE/`, and `layout_review.sh` writes `logs/layout_review/SITE_MODE.txt`.
The shared-library scripts write under `logs/shared/`, `logs/shared/shell/`,
`logs/shared/inspect/` and `logs/shared/css/`.

`site_images.py` writes each report to `logs/site_images_<UTC timestamp>.txt` and holds its run lock in `logs/site_images.lock`.

`a11y_gather.sh` writes each run to `logs/a11y_gather_<UTC timestamp>.txt`.

`logs/` is created automatically on first run and is gitignored as a
single directory entry (see `.gitignore` below) rather than as a set
of per-extension patterns, since everything under it is disposable
runtime output, not a mix of tracked and untracked files.

### `.gitignore`

```gitignore
# All toolkit-generated output (logs and the site_convert.sh inventory)
# lives under one directory, ignored as a whole rather than by
# per-extension pattern (see Logging above).
logs/

# Defensive: node_modules/dist should never legitimately appear in this
# repo (site_init.sh/site_convert.sh scaffold into a separate --target), but
# ignore them in case a target is ever pointed here by mistake
node_modules/
dist/

# OS / editor cruft
.DS_Store
*.swp
*~
```

`configs/` (including every profile under it) is **not**
covered by any of the above; it's source content the scripts read
from, not generated output, and stays tracked.

## Design notes

- **`site_init.sh`, `site_update.sh`, and `site_convert.sh` are independent
  entry points**, not subcommands of a dispatcher; `site.sh` is a separate wrapper that runs
  them over several projects.
- **`--master-config` names the profiles root; `--profile` selects
  which subdirectory under it is the effective master config for this
  run** (`PROFILE_DIR="${MASTER_CONFIG}/profiles/${PROFILE}"`, in
  every script). This is still exactly one source of truth per
  invocation, just addressed in two parts instead of one path; the
  two-part addressing is what makes adding a second profile a new
  directory plus a new `manifest.json`, not a code change to
  `apply_master_config` itself.
- **The parity-enforcement logic lives once, in `lib/common.sh`'s
  `apply_master_config`**, and both `site_init.sh` and `site_update.sh` call it
  directly rather than each re-implementing the package.json merge and
  the manifest-driven file copy loop. `site_init.sh` applies it to an empty
  target, `site_update.sh` applies it as a re-sync against an existing
  target, `site_convert.sh` applies it indirectly by calling `site_init.sh` with
  `--profile` threaded through; same underlying operation, three call
  sites, one implementation, working from whichever profile was
  resolved.
- **`apply_master_config` reads `manifest.json`'s `always_copy` and
  `hand_authored` arrays.** This is what lets `astro-static`
  declare a different hand-authored set (`astro.config.mjs` plus
  `src/content.config.ts`, versus `vite-react`'s single
  `vite.config.ts`) without any change to the function itself; a
  third profile with yet another file set is a manifest change, not a
  script change.
- **`manifest.json` is read via `jq`, so it needs `jq empty`
  validation like `tool-roles.json`**, for the same reason:
  `apply_master_config` reads it via `< <(jq -r '.always_copy[]?'
  ...)`, and a command's failure inside `< <(...)` isn't visible to
  `set -e` (see the caveat comment near the top of `lib/common.sh`).
- **Every script takes a non-blocking `flock` on its target** via
  `acquire_target_lock`, scoped to a hash of the target's canonicalized
  path, so two runs against the same target can't execute concurrently
  while runs against different targets never block each other.
  `site_convert.sh` locks `--source` rather than `--target`, since it
  invokes `site_init.sh` as a separate process against the same target at
  the end of its run; locking the target itself first would make
  `site_init.sh`'s own lock attempt fail every time.
- **`remove_superseded_tooling` runs first inside `apply_master_config`**,
  before `merge_package_json` reads the target's `package.json`. A
  package about to be removed as superseded must not also be logged as
  "child-only, preserved" by `report_package_changes` in the same run;
  ordering this any other way would produce a log that contradicts
  itself within a single invocation.
- **`reject_if_already_set` and `resolve_profile_dir` centralize
  `--master-config`/`--profile` validation** for every script that takes a profile.
  `resolve_profile_dir` sets `PROFILE_DIR` and is the only place that
  checks for a missing flag, a missing directory, or a missing
  profile, each with its own distinct error message, so no script's
  copy of this logic can drift from another's.
- **Node version checks extract the numeric major version and compare
  with `(( ))`**, never `[[ x < y ]]` string comparison: `"v9"` sorts
  after `"v22"` lexicographically, a real bug class documented in
  `style_guide_script.md` §12.
- **`site_verify.sh` is a fourth independent entry point**, not a step
  inside `site_update.sh`. `site_update.sh` answers whether the project matches
  the profile; `site_verify.sh` answers whether it still type-checks,
  builds and lints, which needs installed dependencies (it installs them when `node_modules` is missing) and writes
  build output, so it takes `--target` only (plus `--install`) and has
  no dry run. It shares `acquire_target_lock` with the others, so it
  cannot run during an `site_update.sh` against the same target, and it
  runs all three steps even after a failure so one run reports every
  result.
- **`merge_package_json` writes `package.json` only when the merge
  changes something**, and merges `engines` like the other three
  fields. The file is rewritten with `jq -S`, which sorts all keys, so
  the first write to a project reorders its top-level keys once.
- **`site_preflight.sh` composes `site_update.sh` and `site_verify.sh` instead of
  reimplementing them.** It works on temporary copies named
  `<project>.baseline` and `<project>.preflight`, so the logs it
  produces do not overwrite the real project's, and it takes no lock
  on the real target because the `site_update.sh` dry run takes its own.
- **New checks are manifest and tool-role data, not code per
  profile.** `merge_fields`, `requires_files`, `review_patterns`,
  `deploy_branch`, `required_lines` and the role keys above are read by shared functions
  in `lib/common.sh`; a profile without them behaves as before, which
  is why `astro-static` needed no change beyond its `always_copy`
  list. The pinned server setting check is the one exception: it is
  the same for every profile, so it is code in `site_update.sh`. A
  `port`, `strictPort` or `open` key in a site's `vite.config.ts` or
  `astro.config.mjs` counts as drift, because every site uses its
  tool's default ports and opens no browser.
- **Packs are manifest data, not code per profile.** A profile's `packs`
  field and the `--pack` flag decide what a run enforces; sites differ
  through seeded config modules and nullable style tokens, never through
  a second copy of the file.
- **`shared_apply.sh` is a registry with one gate per candidate.** A
  candidate refuses unless every site in scope passes its gate and every
  target file is committed and unmodified, so a partial apply cannot
  start. It writes files and commits nothing.
- **`site_inspect.sh` and `site_css_check.sh` are not tied to a profile.** They
  read the project's committed files and its build output, and take the
  profile from `config.sh`, so one script serves `astro-static`, `vite-react`
  and the React profiles with packs; a profile adds no script of its own.
