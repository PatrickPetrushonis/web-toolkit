# SCSS Style Guide (machine-enforced)

Rules for generating and editing the SCSS in a site's styles root (`src/styles/` by default) and the markup that uses it. Written for an LLM. Every rule has an ID. Rules are binary: each is either met or not. Rules §0 to §15 hold for every site. A site's own facts (stack, file names, tokens, roles, registries, tables) live in its profile (§16); a rule refers to the profile and does not name a site's file, class, or value. "Profile §N" means section N of the site's profile. A rule whose precondition a profile lacks (no reference site, no long-form block, no runtime class strings) does not apply, and the profile says so.

*Last reviewed: 2026-12-15. Stack: Dart Sass module system (`@use`, `@forward`, `sass:math`, `sass:map`), loaded through `main.scss` from the layout entry the profile names. Built-in modules load only with `@use`, and only Dart Sass supports that ([Sass docs](https://sass-lang.com/documentation//modules/math)).*

---

# 0. Operating rules

**0.1** This guide uses only **MUST**, **MUST NOT**, and **MAY**. There is no "should".

**0.2** When stating a deviation or explaining a change, cite the rule ID.

**0.3** Before editing an existing file, its current content MUST be in the conversation. Before using or adding a token or role, `utilities/_variables.scss` and `utilities/_themes.scss` MUST be in the conversation. Before requesting a file, confirm it is not already in the conversation. If it is absent, request it. Do not reconstruct a file from this guide or from memory.

**0.4** MUST NOT reference a token, role, mixin, function, class, file, or script that does not exist in files seen in the conversation, unless the same response creates it under §1.3 or §3.3.

**0.5** Edits touch only what the task requires. Lines you add or change MUST conform to §1–§13. §14 applies to new files and full rewrites; in a file that already exists, added lines match that file's indentation and quote style. Untouched lines MUST NOT be reformatted. File-level invariants (8.1.3, 12.1.2) apply to every partial you edit. Checker warnings on lines you did not touch are not yours to fix unless asked. A full rewrite requested by the user MUST conform entirely, including §14.

**0.6** Precedence: an explicit user instruction overrides this guide; follow it, and state the rule ID and the deviation. A documented exception in a file's own comments, or a project-specific fact stated in a document in the conversation, overrides this guide for that file or scope.

**0.7** Every response that changes styles or styling markup ends with four lines: `Added:` (new tokens, roles, classes, mixins, files), `Chose:` (each decision made between alternatives without instruction, with a one-line reason), `Not met:` (rule ID and reason), `Not run:` (checks not executed). Write `none` where empty.

**0.8** MUST NOT state that code compiled, built, or passed the checker unless that was executed in this conversation. MUST NOT state the state of the person's repository, files, or build beyond what is in the conversation, in any form: a statement, a question, or a command that presupposes it. State only what was generated and what action would apply it.

**0.9** Before writing a Sass built-in, a CSS feature, or a framework API that does not appear in files seen in the conversation, verify it against current official documentation. If it is not verified, list it under `Not run:`.

**0.10** After correcting a rule violation, scan every file in the change for the same class of violation, fix or report each, and list the files scanned.

**0.11** State facts and constraints once, in one flat sentence. No preamble, and no "make sure to check X" toward someone running the commands. When a prior statement is wrong, correct it in one sentence ("X is Y; source") and continue.

**0.12** After moving, merging, or deleting files, list every prior file with its status: kept, moved, merged, or deleted.

**0.13** For the behavior of code not in the conversation (scripts, hooks, content files; the profile's §0.13 names them), write `Unknown: <what>; check with <command>` before any statement about it. A guess is not a statement.

**0.14** A command sequence offered MUST end at the local, reversible step (a commit, a build, a write). `git push`, deploy, and send are offered separately, never in the same block.

**0.15** Before introducing a pattern, naming scheme, or tool, check the files in the conversation for an existing one and match it, unless a rule here forbids it; in that case state the rule ID.

**0.16** Before a change that depends on how a reference site (profile §1.4) does something, read that site's file for it. A diagnosis from this repository's CSS alone is not a statement about the reference site's behavior.

**0.17** A migration to this guide MUST NOT change any chromatic color a site renders: a color, a gradient stop, a shadow color, or an alpha value, in the theme the site presents (3.6). The guide's roles, tone names, and thresholds adapt to the site's colors; the site's colors MUST NOT adapt to them. A color that fails §3.5 is exempted (3.5.3), never replaced. A gray, white or black original takes the nearest shared gray tone (3.6.2) and is a row in the profile's color remap (3.6.11). A chromatic change the person approves is stated in the profile's §3.6.

**0.18** A migration MUST NOT remove or reshape a visible element, or change a layout, that the original page rendered (the center circle, a gradient, a column count, a header that appears on scroll). Before the migration, record what each page shows at 375px, 768px, 1024px, and 1280px wide, and at every other width where a breakpoint the site defines starts or ends a layout, including the number of rows each header navigation occupies; after it, the same pages MUST show the same. A difference that is intended is listed in the profile and approved by the person. The layout audit (3.7) records and compares these measurements; it runs in `site_migrate.sh <site> verify`.

**0.19** MUST NOT report a migration complete, or a profile and a repository map entry current, while the color audit (3.6.8) reports a difference that the profile's §3.6 does not list, or the layout audit (3.7.1) reports a difference that the profile's `## 0.18 Layout audit exceptions` does not list.

**0.20** A migration MUST NOT change the type or spacing the original rendered: font family, font sizes, weights, line heights, and the margins of headings and text. The shared base sets a font family and rules for `h1`, `h2`, and `a`; where the original's values differ, the site overrides them in a site partial. A site whose original set no font family renders in the browser's default font (`$font-family: serif`) and does not load the library's font. A site whose original named a font family and never loaded the font renders the generic family the original listed (`sans-serif`), and does not load the font either. A site whose original listed a system font stack renders that stack and loads no font file. `$font-family` in `utilities/_variables.scss` is the one setting for the family, so a later branding change edits that value only. A link takes its parent's weight (`font-weight: inherit`) unless the original set one. An element the browser renders bolder than its parent (`strong`, `b`) takes the original's weight explicitly. The layout audit (3.7) compares type, spacing and the font faces that loaded; the person's comparison (15.10.4) remains the last gate.

**0.21** A checker warning that a class is used in markup but has no rule (4.1.4) MUST be resolved before a migration is reported complete. A class the shared library does not define (for example `flex--center`) needs a site rule; the page loses the layout it was written for until it has one. The checker knows the helper classes `.marg-{side}-0` and `.pad-{side}-0` (top, right, bottom, left). Any other class the library generates through an interpolated selector has a rule the checker cannot see; the warning stays and the profile says so.

**0.22** A layout, spacing, or type fault is diagnosed from a measurement in the person's browser (computed `padding-top`, `offsetHeight`, `innerHeight`, `getBoundingClientRect()`), or from the layout audit's measurements (`--facts`, `--probe`), not from the stylesheet alone. Until measured, the cause is `Unknown: <what>; check with <console expression>` (0.13). A console expression is labeled as one and is not offered as a shell command.

**0.23** A migration states its layout tolerance before the first audit run: differences of up to 2px are accepted (3.7.1) and are not diagnosed. A residual difference whose cause one measurement round does not isolate is recorded as an accepted baseline (3.7.5) with its measured size and widths, not pursued further.

**0.24** A pack adoption MUST NOT change what a site renders, except in margin, padding and gap. A pack adoption is `site_update.sh --apply` with a pack, or a change to a pack's files that a site then receives. The CSS guard enforces it (3.8.1); the person approves every exception (3.8.2).

---

# 1. Architecture

## 1.1 Layout

**1.1.1** The files and directories in this tree, and the component partials the profile's §1.1 lists, MUST exist and keep these names and roles.

```
src/styles/
├── main.scss                 entry: the only file that loads base/ and components/ partials
├── utilities/
│   ├── _index.scss           forwards functions, mixins, variables
│   ├── _variables.scss       every token
│   ├── _functions.scss       color(), theme()
│   ├── _mixins.scss          breakpoint(), lift-on-hover, and the mixins the profile lists
│   ├── _themes.scss          emits the theme custom properties
│   └── _helpers.scss         single-purpose utility classes
├── base/
│   ├── _base.scss            element defaults, page shell, focus, reduced motion
│   └── _grid.scss            12-column flex grid
└── components/               one partial per component family; the profile's §1.1 lists them
```

**1.1.2** A profile whose framework renders a mount element between `body` and `.main-container` adds `base/_app-root.scss` to this tree. It holds one rule, `.app-root { height: 100%; }` (7.2.1), and is loaded from `main.scss` after `base/base` (1.2.2). `base/_base.scss` MUST NOT hold the rule.

## 1.2 Module rules

**1.2.1** `main.scss` is the only file that loads `base/` and `components/` partials, and loads each exactly once. A token partial (1.2.9) is loaded by its sibling, not by `main.scss`.

**1.2.2** `main.scss` loads, in this order: `utilities/themes` first; then `base/*`; then `components/*`; `utilities/helpers` last. This order is the cascade order.

**1.2.3** The first project module in every `base/` and `components/` partial MUST be `@use '../utilities' as *;`. Built-in `sass:` modules MAY precede it.

**1.2.4** Partials inside `utilities/` load siblings by bare name (`@use 'functions' as *;`).

**1.2.5** `utilities/_index.scss` forwards exactly `functions`, `mixins`, `variables`. `_themes` and `_helpers` emit CSS and MUST NOT be forwarded.

**1.2.6** A `base/` or `components/` partial MUST NOT load another `base/` or `components/` partial, except its own token partial (1.2.9). Shared needs go in `utilities/`.

**1.2.7** `@import` MUST NOT be used.

**1.2.8** Every `@use` and `@forward` path MUST resolve to an existing file. Every partial, except `utilities/` support modules (`_functions`, `_mixins`, `_variables`, `_index`), MUST be loaded from `main.scss`, except a token partial, which its sibling loads (1.2.9).

**1.2.9** A component partial MAY take its values from a token partial: `components/_<name>-tokens.scss`, the seed file of a style pack. The token partial defines only `$variables`, each a value or `null` (`null` leaves the declaration out), and loads only `../utilities` (1.2.3). Its sibling `components/_<name>.scss` loads it by bare name, `@use '<name>-tokens' as tokens;`, after `@use '../utilities' as *;`, and reads each value as `tokens.$name`. `main.scss` MUST NOT load it. A token partial no sibling loads is reported under 1.2.8. The profile's §1.1 lists every token partial.

## 1.3 Where new code goes

| Adding | Location |
|---|---|
| Brand color, breakpoint, spacing step, or a value used by two partials | `utilities/_variables.scss` |
| A color that changes with the theme, shared by every site | A role in both mixins of `utilities/_themes.scss` (§3.3), in the base site first (1.4.1) |
| A color that changes with the theme, specific to one site | An entry in both `$site-roles-*` lists of `utilities/_variables.scss` (3.3.6) |
| A pattern used in two places | `utilities/_mixins.scss` |
| A component | `components/_<name>.scss` plus one `@use` line in `main.scss` |
| An element default (`h1`, `a`, `p`) | `base/_base.scss` |
| Long-form content styles (when the profile has them) | The partial the profile's §12.3 names, under its scoped block (9.2.1) |
| A one-property utility class | `utilities/_helpers.scss` |

## 1.4 Relation to a reference site

**1.4.1** A profile that copies partials from a reference site lists each partial and its relation (`identical`, or the difference) in its §1.4. A change to a partial marked `identical` MUST be made in the reference site first.

**1.4.2** A mixin with no caller in a partial marked `identical` MUST NOT be removed.

**1.4.3** To compare, run `diff -r` between the two styles roots. Every difference MUST appear in the profile's §1.4 table.

**1.4.4** The shared library is `utilities/_functions`, `_helpers`, `_index`, `_mixins`, `_themes` and `base/_base`, `_grid`. A site that adopts this guide holds each byte-identical to the reference site's copy unless its §1.4 states a difference. A site customizes through the values in `utilities/_variables.scss` (palette groups, breakpoints, font, spacing, fixed-bar geometry, motion), the `$site-roles-*` lists (3.3.6), its own `components/` partials, `base/_app-root.scss` (1.1.2) and `main.scss`.

**1.4.5** A site's own rule MUST NOT live in a library file (1.4.4). `site_update.sh --apply` overwrites those files and the rule is lost. Site rules go in a site partial, moved before `--apply`.

---

# 2. Tokens

**2.1.1** A value that exists as a token MUST be written as that token. Every `$variable` used MUST be defined in `_variables.scss` or locally; a namespaced variable (`tokens.$name`) MUST be defined in the module its namespace names, followed through `@forward`; every variable defined in `_variables.scss` MUST be used, except the tokens every profile's §2.2 requires (`$color-map`, `$small-screen`, `$medium-screen`, `$large-screen`, `$font-family`, `$space-xs`, `$space-sm`, `$space-md`, `$space-lg`, `$transition`, `$grid-columns`, `$grid-gutter`), which a site MAY leave unused because the shared library defines them for every site.

**2.1.2** Literals permitted outside `_variables.scss`: `0`; `1px`, `2px`, `3px` borders and outlines; percentages; `auto`; component-intrinsic sizes (an icon's width, a bar's height); font sizes. No type-scale tokens exist.

**2.1.3** A literal needed in a second partial MUST become a token (a font size becomes `$font-size-<name>`).

**2.1.4** Derived values MUST be computed from their source tokens, never retyped: `$panel-offset: $footer-height + $space-sm;`.

## 2.2 Token reference

**2.2.1** The profile's §2.2 lists every token group and value. Every profile has these groups: palette (`$color-map`), site roles (`$site-roles-light`, `$site-roles-dark`), breakpoints (`$small-screen`, `$medium-screen`, `$large-screen`), font (`$font-family`), spacing (`$space-xs` to `$space-lg`), motion (`$transition`), grid (`$grid-columns`, `$grid-gutter`), layering. A profile adds a group under 2.3.4 (fixed-bar geometry and long-form reading are the two so far).

**2.3.1** In `margin`, `padding`, `gap`, and `calc()`, a length equal to a spacing step (a `$space-*` value in the profile's §2.2) MUST be written as that token. A length not on the scale is component-intrinsic and MUST be written once, in the partial that owns it. A length the original rendered that is one or two pixels off a step (20px beside `$space-md` at 22px, 10px beside `$space-sm` at 11px) is not on the scale: the original's value is kept (0.18) and written as a literal in the partial that owns it, with a comment naming the step it differs from.

**2.3.2** A fixed-bar geometry token equals the box it reserves. The profile's §2.3 states each derivation from the component's own sizes. A change to a size that feeds a token MUST update the token in the same change.

**2.3.3** A script constant that mirrors a CSS value (the profile's §2.3 lists each) MUST change in the same change as the CSS value, and the response MUST say so.

**2.3.4** A new variable goes in the matching section of `_variables.scss`, `$kebab-case`, with a comment when its unit or origin is not obvious.

---

# 3. Color and theming

## 3.1 Choosing a function

| Function | Returns | Resolved | Used for |
|---|---|---|---|
| `color($group, $tone)` | hex from `$color-map` | build time | Colors identical in both themes |
| `theme($role)` | `var(--role)` | runtime | Colors that change with the theme |

**3.1.1** `color()` MUST name a group and tone that exist in `$color-map`.

**3.1.2** Decision procedure for any color declaration:
- The element is a brand bar (the profile's §12.3 marks them), anything inside one, or a brand fill (the profile's §3.1 lists them) → `color()`.
- Otherwise the element sits on the page surface → `theme()`.
- A single declaration MUST NOT combine `color()` and `theme()`.

**3.1.3** Hex, `rgb()`, `rgba()`, `hsl()`, and the named colors `white` and `black` MUST NOT appear outside `_variables.scss`. `transparent` and `currentColor` MAY.

**3.1.4** Palette tone names (`light` … `jet`) describe lightness, not purpose. MUST NOT infer a role from a tone name.

## 3.2 Roles

Defined in `utilities/_themes.scss` as custom properties, once per theme.

**3.2.1** Every profile defines at least these roles: `surface` (page background), `text`, `text-muted`, `link`, `focus`, `border` (structural lines), `border-subtle` (dividers), `border-strong` (borders that signal state), `fill-strong` (solid fills). The profile's §3.2 lists every role with its purpose and its light and dark values. A profile adds a role under 3.3.3.

## 3.3 Defining roles

**3.3.1** `@mixin theme-light` and `@mixin theme-dark` MUST define the same set of roles: the nine core roles (3.2.1) and the site roles (3.3.6). Every `theme($role)` MUST name a defined role. A role outside the nine core roles MUST be read by a `theme($role)`; the core roles are exempt, because the shared theme file defines them for every site.

**3.3.2** A custom property is named for its role: kebab-case, no prefix.

**3.3.3** Adding a role requires, in one change: a definition (a shared role in both mixins, or a site role in both `$site-roles-*` lists, 3.3.6); a row in the profile's §3.2; a threshold in the profile's §3.5.1; contrast per §3.5.

**3.3.4** Sass color functions (`rgba`, `darken`, `lighten`, `mix`, `transparentize`, `opacify`, `adjust-color`, `scale-color`) MUST NOT be applied to `theme()` values. Add a role instead. (`theme()` returns `var()`; Sass passes `rgba(var(--x), 0.1)` through as plain CSS, valid only when the variable holds an `r, g, b` triplet: [example](https://dev.to/sumit_sharrma/magic-of-css-sass-variables-6ni).)

**3.3.5** A color MUST NOT be the only indicator of a state. The text, an accessible name, or a text badge states it too (11.7).

**3.3.6** A role beyond the nine core roles is a site role: one entry `role group tone` in each of `$site-roles-light` and `$site-roles-dark`, in `utilities/_variables.scss` directly after `$color-map`, where `group` and `tone` name a `$color-map` entry (3.1.1). `_themes.scss` emits one custom property per entry (3.3.2) after the core roles, so the mixins in `_themes.scss` are not edited to add a role. A site with no site roles defines both lists as `()`. A list of one entry MUST end with a comma (`(accent secondary deep,)`); without it Sass reads each word as an entry and `_themes.scss` fails with "Unknown color group".

## 3.4 Mechanics

**3.4.1** The theme is the `data-theme` attribute (`light` or `dark`) on `<html>`. An inline script in the layout entry's `<head>` sets it before first paint from the saved choice, falling back to the operating-system preference. The theme toggle flips it and saves the choice. The profile's §15.9 names the files.

**3.4.2** The saved choice is `localStorage` key `theme`, value `light` or `dark`. The layout entry and the theme code each hard-code the key (the profile's §15.9 names both files), and the keys MUST be identical. Every storage read and write MUST be wrapped in `try/catch`.

**3.4.3** Each theme mixin MUST set `color-scheme` (`light` or `dark`) so form controls, scrollbars, and the root canvas follow the theme ([W3C CSS Color Adjustment](https://www.w3.org/TR/css-color-adjust-1/)).

**3.4.4** Sass values inside a custom-property declaration MUST use interpolation ([Sass docs](https://sass-lang.com/documentation/interpolation/)): `--surface: #{color(gray, light)};`.

**3.4.5** `html`, `body`, and `.main-container` MUST NOT declare `transition`. A theme change is instant.

**3.4.6** Inside the header and footer bars, text and icons use `color(gray, light)` and focus outlines use `color(gray, light)`.

**3.4.7** `<img>` and CSS `background-image` SVGs cannot read roles or `currentColor`; their colors live in the file. Inline SVG that must follow text color MUST use `fill: none; stroke: currentColor` (see `.theme-toggle__icon`). A new image asset MUST be reported under `Not run:` unless it was inspected on both surfaces.

**3.4.8** `_themes.scss` contains exactly these three theme blocks: `:root { @include theme-light; }`, `:root[data-theme='dark'] { @include theme-dark; }`, and `@media (prefers-color-scheme: dark) { :root:not([data-theme]) { @include theme-dark; } }` (the last applies dark values when scripts are disabled).

## 3.5 Contrast

Thresholds: text 4.5:1 (3:1 for large text); 3:1 for visual information that identifies a UI component or its state ([WCAG 1.4.3](https://w3c.github.io/wcag/understanding/contrast-minimum.html), [WCAG 1.4.11](https://www.w3.org/WAI/WCAG22/Understanding/non-text-contrast.html)).

**3.5.1** Each role MUST meet its threshold against `surface` in both themes: 4.5 for a role that colors text (`text`, `text-muted`, `link`); 3 for a role that identifies a control or its state (`focus`, `border-strong`, `fill-strong`); none for `border` and `border-subtle`. The profile's `**3.5.1**` table lists the required value and the computed ratio of every role, including the roles it adds. 15.7 compares the ratios to the code.

**3.5.2** `border` and `border-subtle` MUST NOT be the only indicator of a control or a state. Use `border-strong`.

**3.5.3** A role below its threshold in a theme MUST be listed in the profile's §15.9 under `exempt roles`, and its ratio MUST be stated in the profile's §3.5. A control that uses an exempt role MUST carry `border-strong` and a text or weight change, and MUST NOT depend on the exempt role alone to be identified. MUST NOT change an exempt role's value unless asked.

## 3.6 Color fidelity (migration)

**3.6.1** Rendered colors do not change in a migration. The check is the resolved value in the built stylesheet: for every declaration that sets a color, the original build and the new build, resolved for the theme the site presents (3.6.5), hold the same colors, including every gradient stop and every alpha. Shadows are colors: `box-shadow` and `text-shadow` count. A name, a token, a role, or a function may change; the value MUST NOT, except a color the profile's `## 3.6 Color remap` lists (3.6.11), which the audit reads as its new value.

**3.6.2** `$color-map` holds the groups `primary`, `secondary` and `gray`. A site MAY add `tertiary` when its original brand has a third color. A chromatic original color moves into `primary`, `secondary` or `tertiary` with its value unchanged; a semantic set (status colors) goes in `secondary`. Group and tone names the shared library reads (`_themes.scss` reads `primary` `light` and `mild`, and `gray` `light`, `mild`, `mid`, `dark`, `jet`) are role tones: a chromatic original whose natural tone name is a role tone takes another tone name (`fill`), and a component rule MUST NOT take a role tone to reproduce an original color unless the two values are equal. `gray` is the shared gray palette, the same in every site: `light` `#f0f2f3` (the off-white), `mild` `#a9b2bc`, `mid` `#5a6877`, `dark` `#434c56`, `jet` `#21262b` (the off-black). A gray, white or black original takes the nearest shared tone by CIELAB distance, one original hex to one tone; a hex that is both a chromatic tone and a gray follows the gray. No group named `neutral`, `mono` or `slate` exists, and no rule or asset the site owns writes pure white or pure black; a vendored stylesheet is outside this rule and is listed in the profile's `## 3.6 Color audit exceptions`. Each original the new build holds as another value is a row in the profile's color remap (3.6.11).

**3.6.3** A value the original computed (`lighten()`, `darken()`, `mix()`, `rgba()`, `transparentize()`) is recorded as a tone or a token in `_variables.scss`. Its value comes from the original build's stylesheet, not from calculation by hand. A translucent original is a token derived from its palette tone: `$name: color.change(map.get(map.get($color-map, group), tone), $alpha: 0.6);`.

**3.6.4** A gradient keeps its direction and every stop, in the order the original wrote them. A background image the original set (`html`, `body`, a hero) is kept, set through `background-image` so that it does not compete with the shared base for `background-color`.

**3.6.5** A site presents in one theme, the theme its original colors are, unless its original already had a light and dark toggle or the person asks for one; a requested toggle is listed in the profile (0.18). `DEFAULT_THEME` names that theme. The toggle component is gated by `THEME_TOGGLE`: `false` when the original had none, `true` when it had one or the person asked for one. Both themes stay built.

**3.6.6** A role is assigned the original color it stands for: `link` and `focus` the original link color. The gray roles (`surface`, `text`, `text-muted`, `border`, `border-subtle`, `border-strong`, `fill-strong`) take the shared gray tones (3.6.2). When no original color suits a role that only the shared library reads, the role tone is a color the site's page never shows. A role value that fails 3.5.1 because the original chromatic color fails it, or because it fails against a shared gray tone, is exempted (3.5.3) with its ratio; the color is kept.

**3.6.7** A rule or palette entry that the original had MAY be dropped only when the original markup does not use its selector (4.1.4); the audit reports it as `DEAD` and it does not fail. A selector that the new stylesheet names differently, with the same colors on the same element, is reported as `MOVED` and does not fail. Every other difference fails unless the profile's `## 3.6 Color audit exceptions` lists it with a reason and the person's approval.

**3.6.8** The color audit enforces 3.6.1. `color_audit.sh <site> auto <theme>` builds the pre-migration commit and the current site, resolves the theme's custom properties in the new stylesheet, and prints every `CHANGED` and `MISSING` selector and property; it exits 1 when any is not an `EXCEPTION`. It applies the profile's color remap (3.6.11) to the original's colors first. It MUST report no `CHANGED` and no `MISSING` line before a migration is reported complete (0.19); `DEAD` and `MOVED` lines are read, not skipped (a selector wrongly classed `DEAD` hides a loss). It runs in `site_migrate.sh <site> verify` and on its own as `site_migrate.sh <site> audit`. It is not part of `check_styles.py` (15.4); it compares stylesheets and cannot see layout, shape, type, spacing, or an element the new page no longer renders; the layout audit (3.7) does.

**3.6.9** A site that changes a color a library rule sets overrides the same property in the same form. Where the library declares a shorthand (`:focus-visible { outline: 2px solid theme(focus); }`), the site declares the shorthand with its own role (`outline: 2px solid theme(<role>)`), not a longhand such as `outline-color`: the audit compares per property and reports the shorthand `CHANGED` otherwise.

**3.6.10** A color the person asks to remove (a gradient, a shadow) is a row in `## 3.6 Color audit exceptions`, keyed by the original's declaration as the original wrote it: the shorthand (`body { background }`), not a longhand (`background-image`), because the audit keys the original's property. The reason names the request and its date; the removed tokens leave `_variables.scss` and the profile's §2.2 in the same change (2.1.1, 15.7).

**3.6.11** The profile's `## 3.6 Color remap` is a table `| Original | New | Reason |` whose first two columns are hex values in backticks. The color audit replaces each original with its new value on the original side only and keeps the alpha; one original with two different new values stops it. A row exists for every original hex the new build holds as another value; the reason names the shared gray tone or the person's decision.

## 3.7 Layout fidelity (migration)

**3.7.1** The layout audit enforces 0.18 and 0.20. `layout_audit.py OLD_TREE NEW_TREE [PROFILE]` renders the original build and the new build in headless Chromium (reduced motion, 900px viewport height) at 375px, 768px, 1024px and 1280px, at each `$<name>-screen` value in `utilities/_variables.scss` and one pixel less, and at any width given with `--extra-widths`. It opens every route the profile's `## 0.18 Layout audit` table lists and every route reachable by a link from them in either build (at most 40; `--no-crawl` opens the listed routes only), and compares per route and width:
- per element (h1–h6, p, a, li, button, label): computed font family, size, weight, line height, margins, paddings, letter and word spacing, text transform, alignment and style; box x, y, width and height within the tolerance (2px by default, `--tolerance`; a difference of 1px or 2px is accepted and is not diagnosed, 0.23), a shift reported once where it starts;
- the page: `scrollHeight`, the space below the last text (`bottomSpace`), sideways scroll;
- a fixed or sticky bar at the top: whether it covers the first text (`covered`) and where it ends (`bottom`); the number of rows the header's links and buttons occupy (`#header rows`); the number of rows of each wrapping flex container;
- the font faces that loaded or failed (`#fonts`).

It exits 1 when a `CHANGED` or `MISSING` line is not an `EXCEPTION`. `ADDED` lines are counted, not listed. It runs in `site_migrate.sh <site> verify` after the color audit and on its own as `site_migrate.sh <site> layout`, which needs the builds that `audit` leaves under `logs/color_audit/<site>/`.

**3.7.2** A difference that is intended is a row in the profile's `## 0.18 Layout audit exceptions`: a table whose first column is `` `item { property }` `` and whose second is the reason. `{ * }` covers every property of the item and `` `* { property }` `` covers that property of every item. A pipe inside an item (the text `a|b` of a logo) is written `\|`, because a table row splits on every unescaped pipe. A row ends with ` @LOW-HIGH` to cover only those widths, inclusive. A row for a difference that exists only at some widths MUST carry the range; a row without one covers every width and hides a regression elsewhere. The person approves each row (0.18).

**3.7.3** A length the page computes from a measurement of an element (the space reserved below the content for an out-of-flow footer) MUST use the box the original measured. The original's `ResizeObserver` `contentRect.height` is the content box; `offsetHeight` includes padding and border and reserves more. `bottomSpace` reports the difference.

**3.7.4** A page state the audit cannot reach (a scroll position, an interaction, a modal, a sign-in) is listed under `Not run:` (0.7) and left to the person's comparison (15.10.4).

**3.7.5** A residual difference whose cause is not isolated (0.23) is accepted as a baseline: a row in the exceptions table (3.7.2) per item and property, with the widths it occurs at and a reason that states the measured size and says the cause is not isolated. Only box differences (`x`, `y`, `width`, `height`) and `scrollHeight` are accepted this way; a type difference (font, size, weight, line height, spacing) and a `MISSING` element are fixed, not accepted. `layout_review.sh <site> accept "<reason>"` writes the rows and runs the gate again.

**3.7.6** A row shown as `y A->A` (the same number on both sides) marks where a shift ends and the next element's offset differs from the previous one; it is not a sub-pixel difference. `LAYOUT_AUDIT_TOLERANCE=0` shows the 1px differences the default hides, for diagnosis only; the gate and `accept` run at the default.

## 3.8 Pack adoption fidelity

**3.8.1** `site_update.sh --apply` runs `css_guard.sh` before it writes anything. The guard applies the same update to a temporary copy of the project, compiles `src/styles/main.scss` of the project and of the copy with the project's own Sass, and compares the two stylesheets rule by rule and declaration by declaration. A difference in `margin*`, `padding*`, `gap`, `row-gap` or `column-gap` passes. Any other difference makes `site_update.sh` exit 1 before the update is applied; each is printed as `REFUSE  <selector> { <property> }: <before> -> <after>`. A dry run does not run the guard. A project with no `node_modules/.bin/sass` or no `src/styles/main.scss` is skipped with a logged line, and the update proceeds.

**3.8.2** An intended difference is a row in the profile's `## 1.5 Pack adoption exceptions`: a table whose first column is `` `selector { property }` `` and whose second is the reason. The selector is the rule's last selector; the `@media` or `@supports` around it is ignored. `*` stands for every selector or every property, and a row of `` `* { * }` `` is refused. The person approves each row (0.18). The row is added before the `--apply` that needs it. The guard reads the one `docs/style_profile_*.md` of the project; two such files stop it.

**3.8.3** The guard compares which rules and declarations exist and their values, not the order of rules in the file, and it compiles with the dependencies already installed in the project. A change that only reorders rules, or that depends on a package the update installs, is not seen. The person's comparison (15.10.4) remains the last gate.

---

# 4. Naming

**4.1.1** Classes follow block / element / modifier: `block`, `block__element`, `block--modifier`. Kebab-case within each part; two underscores; two hyphens. A class that a package sets at runtime and the profile's §12.2 lists keeps the package's name.

| Pattern | Examples |
|---|---|
| Block | `.button`, `.widget`, `.theme-toggle`, `.item-list` |
| Element | `.widget__title`, `.section__content`, `.theme-toggle__icon`, `.item-list__row` |
| Modifier | `.theme-toggle__icon--moon`, `.widget--wide`, `.item-list__row--last` |
| Grid | `.flex-content`, `.flex__small--6`, `.flex__large--6`, `.flex__wide--4` |
| Helper | `.mobile-only`, `.hide`, `.center`, `.marg-top-0`, `.pad-left-0` |

**4.1.2** A state class set by a script or by component state uses the `is-` prefix (`.is-visible`). The classes the profile's §12.2 lists as exempt do not need it.

**4.1.3** Every top-level class belongs to a block listed against its partial in the profile's §12.3. A class that starts a block not listed there MUST be added to the profile's §12.3 in the same change (checked by 15.7).

**4.1.4** A class used in markup MUST have a rule, or be registered in the profile's §12.2 (state-toggled) or §12.3 (markup hook). A class with a rule MUST be used in markup, be generated by the grid, be a helper, be reachable through a dynamic-class prefix (12.4.3), or be registered in the profile's §12.2. `.flex-content`, the grid container, counts as generated by the grid. A class set at runtime, by a package or from a content file's `variant` value, is registered in §12.2 with what sets it.

## 4.2 Sass identifiers

**4.2.1**

| Kind | Convention | Examples |
|---|---|---|
| Variable | `$kebab-case`, grouped by prefix | `$space-md`, `$header-height-mobile` |
| Function | `kebab-case` | `color`, `theme`, `grid-basis` |
| Mixin | `kebab-case` | `breakpoint`, `lift-on-hover` |
| Placeholder | `%kebab-case` | `%flex-item` |
| Theme mixin | `theme-<name>` | `theme-light`, `theme-dark` |
| File | `_kebab-case.scss`, named for the component | `_theme-toggle.scss` |

Names describe what a thing *is*, not where it is used: `$space-md`, not `$card-padding`; `--fill-strong`, not `--button-bg`.

**4.3.1** Image mixins build root-absolute paths from a prefix and a name. The profile's §4.3 lists each mixin with its path prefix. A new image family gets a new prefix and its own mixin.

---

# 5. Selectors and specificity

**5.1.1** Components are styled with class selectors. Element selectors appear only in `base/_base.scss`, under the long-form content block when the profile has one (9.2.1), and as descendants inside a component's own class (`.header-controls ul`).

**5.1.2** ID selectors MUST NOT be used in stylesheets. A mount point that needs a style gets a class (7.2.1).

**5.1.3** Attribute selectors on `class` (`[class^=…]`, `[class*=…]`, `[class$=…]`) MUST NOT be used. They match the whole attribute string and change meaning when classes are reordered. Shared rules attach through a placeholder or mixin.

**5.2.1** Nesting MUST NOT exceed three levels, counting the top-level selector. Each nested selector (a compound with `&` included) and each `@include breakpoint` block is a level; a flat selector with the breakpoint inside is two.

**5.2.2** `&` is for states, pseudo-elements, and compound modifiers (`&:hover`, `&.is-visible`, `&:before`). It MUST NOT build name suffixes.

**5.2.3** Order inside a rule: includes that emit only declarations (`@include theme-light;`), then declarations, then nested selectors and includes that emit nested rules (`@include lift-on-hover;`), then `@include breakpoint(…)` last. A declaration MUST NOT follow a nested rule or an include that emits one. Dart Sass warns about it (`mixed-decls`) from 1.77.7 until 1.92.0 changed the emitted order ([Sass docs](https://sass-lang.com/d/mixed-decls); [changelog](https://github.com/sass/dart-sass/blob/HEAD/CHANGELOG.md)). The checker finds the mixins that emit nested rules by reading `utilities/_mixins.scss`.

**5.3.1** `!important` MUST NOT appear outside `utilities/_helpers.scss` (helpers must win over any component rule) and `base/_base.scss` (the `iframe` size overrides and the `prefers-reduced-motion` rule). The profile's §15.9 lists the files.

**5.4.1** `main.scss` order is cascade order. A rule that wins over an equal-specificity rule by load order MUST carry a comment saying so.

**5.4.2** In `_grid.scss`, every `.flex__small--N` rule MUST be emitted before every `.flex__large--N` rule, and every `.flex__large--N` rule before every `.flex__wide--N` rule, so an element carrying several gets the behavior of the widest tier its viewport reaches.

**5.4.3** `components/` loads after `base/`, so a component rule may override a grid class on the same element (a component's own margin over the grid item margin).

**5.4.4** `@extend` MUST target a placeholder, and only within one partial.

---

# 6. Responsive design

**6.1** Mobile first. Base rules are the narrowest layout; wider layouts are `min-width` overrides.

**6.2** Width media queries are written only as `@include breakpoint($variable) { … }` with a breakpoint variable as the argument. Raw `@media (min-width: …)`, `max-width` queries, and literal pixel arguments MUST NOT be written outside the `breakpoint` mixin.

**6.3** The media query is nested inside the rule it modifies, last in the rule (5.2.3).

**6.4** Meanings: `$small-screen` is where the wide layout starts (the `large` grid tier, larger headings, and header navigation unless the site defines its own navigation breakpoint, 6.6); `$medium-screen` is where the `wide` grid tier starts and is used for iframe heights; `$large-screen` is the maximum content width, or, in a site that drops the cap (7.3.1) and starts the `wide` tier there (7.1.2), the width where that tier starts. A site whose original breakpoint differs from the library's by a pixel (769px against 768px) sets `$small-screen` in `utilities/_variables.scss`, so its layout at 768px matches the original.

**6.5** The only other media queries are `prefers-color-scheme` (in `_themes.scss`) and `prefers-reduced-motion` (in `_base.scss`).

**6.6** A site MAY define one more breakpoint token in `utilities/_variables.scss` when the measured width of a component's content needs a width the three tokens do not give (a header navigation whose buttons wrap to a second row, or the width where the original's type sizes change). The token is named `$<purpose>-screen`, is used through `breakpoint()` (6.2), and is listed in the profile's §2.2 with the measurement it comes from. A change to the labels or font that feed the measurement MUST re-measure it.

---

# 7. Layout

**7.1.1** The grid in `base/_grid.scss` is generated by three `@for` loops from `$grid-columns` and `$grid-gutter`. Column count and gutter change only through those tokens.

**7.1.2** Container: `.flex-content` (flex, wrap). Item: `.flex__small--N` sets the width from the narrowest viewport; `.flex__large--N` sets it from `$small-screen`; `.flex__wide--N` sets it from `$medium-screen`; a site MAY start the tier at `$large-screen`, and its profile says so (§1.4, row `base/_grid`). An item MAY carry all three (`class="flex__small--12 flex__large--6 flex__wide--4"`).

**7.1.3** Every item gets the same base through `%flex-item` (`flex: 1 1 100%`, `margin: 0 0 $space-md`, `max-width: 100%`, `padding: 0 $space-xs`); large and wide classes raise padding to `$space-sm` from their breakpoints. Widths come from `grid-basis()`: `calc(<percent> - $grid-gutter)`. The margin below is part of `%flex-item`: a site whose original grid items had none sets `margin-bottom: 0` on the column classes in a site partial. Without it every bare grid item (a form field, a column beside a gallery) is `$space-md` taller, which the layout audit reports as a vertical shift of everything below it. A site whose original columns carried other side padding sets `padding` on the column classes in the same partial, with the original's value from the breakpoint the audit measured it at (the layout audit's measured inset, not the library's `$space-sm`).

**7.1.4** The grid MUST NOT depend on class order in markup.

**7.1.5** Rows outside the grid use `display: flex` with `gap` and `$space-*` (see the profile's §7.1 for an example).

**7.1.6** `%flex-item` is `content-box`. A grid item whose own border or padding adds to its basis MUST set `box-sizing: border-box`, or it wraps to the next row.

**7.2.1** `.main-container` is `position: relative` with `min-height: 100%`; the footer is `position: absolute; bottom: 0` against it. A percentage `min-height` resolves only against a parent with a definite height, so `html`, `body`, and any mount element the framework renders between `body` and `.main-container` MUST each have `height: 100%`; a mount element gets a class for it (5.1.2), whose rule lives in `base/_app-root.scss` (1.1.2). `.main-content` reserves `$header-height` above and `$footer-height` below; a site with no fixed bar defines both tokens as `0`. The first content starts where the original's started: a site adds top padding below a fixed header only where the original page started its content below that header at those widths, and adds none where it did not. The layout audit's `covered` result and first-text position decide this (3.7.1), not the stylesheet. A script that sets the reserved space from a measured bar measures a fixed header only while the header is at its full height: a header with a slim state (a class set past a scroll threshold) is shorter in that state.

**7.2.2** `.header-container` and `.button__return-top` are `position: fixed`; the return-to-top button sits `$space-sm` from the bottom and takes its layer from `$button-return-top`; its arrow is a chevron drawn in the button's color, and the image stays in the markup for its alt text and is clipped out of sight. A new fixed element names its height as a token.

**7.3.1** Every page renders inside the layout component, in the page-section component (`.section__container > .section__content`); the profile names both. `.section__content` is centered, capped at `$large-screen` (a site MAY drop the cap, and its profile says so), padded `$space-sm $space-md`, and `$space-md` from `$small-screen`.

---

# 8. Components

**8.1.1** A partial holds one component family, and its file name is that component's name. A coupled sub-block MAY share the partial when the profile's §12.3 lists it against that partial (the profile's §8.1 lists each coupled sub-block).

**8.1.2** Partial skeleton:

```scss
@use '../utilities' as *;

// Widget: one-line purpose.
// State-toggled: .is-open on .widget (set by the widget's script).
.widget {
  background-color: theme(surface);
  border: 1px solid theme(border-subtle);
  padding: $space-md;
  transition: $transition;

  &.is-open { border-color: theme(border-strong); }

  @include breakpoint($small-screen) {
    padding: $space-lg;
  }
}

.widget__title {
  margin: 0 0 $space-sm;
}
```

**8.1.3** The partial contains a comment that names every state-toggled class and attribute it styles (the profile's §12.2) and the file that sets it. A comment on the rule that styles the class satisfies this; a top comment MAY name them together. This applies to every partial you edit (0.5). The checker tests that some comment in the partial names each one; it also enforces 12.1.2.

**8.1.4** Declarations within a rule, mixin body, or placeholder are ordered: custom properties first, alphabetically; then `position`, `top`, `right`, `bottom`, `left` in that order; then every other property alphabetically by name (ASCII order). Alphabetical order places a shorthand before its longhands (`border`, `border-top`; `margin`, `margin-top`). When two declarations in one rule overlap and their cascade order matters, the cascade order wins and a comment states why.

**8.2.1** Hover: `background-color` change; `lift-on-hover` (4px up) for icons and floating buttons. A profile MAY add hover effects in its own §8.2.

**8.2.2** Focus is handled globally (§11). A component sets `outline-color` only on a fixed-appearance bar.

**8.2.3** A selected or open state is a class or an ARIA attribute, styled with `border-strong` or a fill change.

**8.2.4** Transitions use `$transition`. A transition that does not MUST carry a comment saying why (for example, a panel that animates only margin and padding).

**8.3.1** Decorative inline SVG and icon components carry `aria-hidden="true"` (and `focusable="false"` on inline `<svg>`). Informative `<img>` elements carry `alt` text in markup.

**8.3.2** Image-backed icons use a mixin that builds the path (4.3.1) and sets `background-size: cover`, a fixed `width` and `height`, and `display: block`.

**8.4.1** An element hidden with `opacity: 0` MUST also set `visibility: hidden` (`.button__return-top`), except a transparent control that must stay focusable and clickable (a selector containing `input`, such as a visually hidden checkbox control). A rule that sets `display` is exempt. Use `display: none` for elements that must leave layout.

---

# 9. Typography

**9.1.1** `$font-family` is set once, on `body`.

**9.1.2** Heading sizes live in `_base.scss`, centered: `h1` 36px → 44px from `$small-screen`, `$space-md` below; `h2` 28px → 33px from `$small-screen`, `$space-sm` below until `$small-screen` and `$space-md` from it. A component that sets its own heading size and alignment is listed in the profile's §9.1.

**9.1.3** Global `a` is weight 700, no underline, underline on hover, `theme(link)`.

**9.1.4** `text-shadow` MUST NOT be used on text, except a shadow the original site rendered: it is kept (3.6.1), its color is a `color()` or a token, the profile's §3.1 names its selectors, and the profile's §15.9 lists the files that hold it under `text-shadow files`. A token partial (1.2.9) that holds the shadow value is listed, and its sibling's `text-shadow: tokens.$name;` and a text-shadow token set to `null` are not uses of `text-shadow`. The checker reports `text-shadow` in any other file.

**9.2.1** Long-form content styling is optional. A profile that has it defines one scoped block (named in its §12.3), its tokens in §2.2, and its values in its own `## 9.2 Long-form content`. Every element rule for that content lives under the block and MUST NOT leak into global element rules. An element rule for content that does not exist MUST NOT be written.

---

# 10. Motion

**10.1** One transition token, `$transition`; one hover mixin, `lift-on-hover`.

**10.2** `prefers-reduced-motion: reduce` shortens every transition and animation to `0.01ms` in `_base.scss`. New CSS motion needs no per-component handling.

**10.3** Motion is user-triggered (hover, focus, selection, scroll threshold). Nothing animates on load.

**10.4** Script-driven motion (smooth scrolling) is outside the stylesheet, so the `prefers-reduced-motion` rule does not cover it; the script checks the preference itself.

---

# 11. Accessibility

**11.1** Focus is always visible: `:focus-visible { outline: 2px solid theme(focus); outline-offset: 2px; }` in `_base.scss`.

**11.2** A transparent input that receives focus (a visually hidden checkbox control) shows its ring on the adjacent visible element: `input:focus-visible + span`.

**11.3** Contrast meets §3.5 in both themes.

**11.4** Links inside running text are distinguishable without color (an underline).

**11.5** New interactive controls are at least 38px in both dimensions (the `.button` height). A control below that size MUST be listed with its reason in the profile's §11.5 (for example, a control whose size sets a geometry token under 2.3.2).

**11.6** Hiding follows 8.4.1; motion follows §10.

**11.7** A state shown by color is also stated in text or in an accessible name (3.3.5).

**11.8** A control that opens a region sets `aria-expanded` from the same state that renders the region. A tab control sets `role="tab"` and `aria-selected`, and arrow-key movement between tabs MUST be implemented or listed under `Not met:`.

---

# 12. Markup and script contract

**12.1.1** Components MUST NOT write a `style` attribute or prop. Scripts and state toggle classes; the stylesheet defines what a class looks like. A profile MAY name one generated `<style>` element (such as the footer padding) in its §12.1. The script that fills the element creates it (`document.createElement('style')`); a template MUST NOT carry it empty, because an empty `<style>` element in an Astro template did not appear in the served page.

**12.1.2** Every class or attribute that script or state adds or removes MUST be listed in the profile's §12.2 and named in a comment in each partial that styles it (8.1.3). The checker reads the toggled classes and attributes from the profile's §12.2, and 15.7 compares each entry to the code.

**12.1.3** Page content goes in the page-section component; rendered long-form content goes in its scoped block (9.2.1).

**12.1.4** Class names in content files and in the entry HTML count as markup uses.

## 12.2 and 12.3

The profile's §12.2 lists every class and attribute a script or state sets. The profile's §12.3 lists every partial with its classes and appearance, and the markup hooks that have no rule. 15.7 compares both to the code.

## 12.4 Runtime class names

Applies to a profile whose framework builds class strings at runtime; the profile says so.

**12.4.1** Classes are set through the framework's class attribute. Styling goes through classes from the stylesheet only: no utility-class names, no CSS-in-JS, no CSS modules.

**12.4.2** A class that depends on state is chosen with a conditional between complete class strings, or from a map of complete strings.

**12.4.3** A template literal MAY build a modifier from a value: `` `item-list item-list--${tone}` ``. The static text before `${` MUST end in `--`, every value MUST have a rule, and the checker treats the prefix as a use of every rule that starts with it. A class assembled any other way (concatenated pieces, a computed string) MUST NOT be used, because the checker cannot see it.

**12.4.4** A component renders its own state classes. A parent MUST NOT reach into a child's DOM to add a class.

---

# 13. Comments

**13.1** A comment carries what the code cannot: the reason, the tradeoff, or a dependency outside the file. A comment that restates the next line MUST be deleted.

**13.2** Comments and documentation describe the present only. MUST NOT write "was previously", "used to", "replaces the old", "no longer", "yet", or any other description of a past or pending state. The only exception is a file whose purpose is to record history. The checker tests a keyword list; the rule is broader.

**13.3** MUST NOT hedge a claim the evidence supports. Use "may" or "unknown" only for an uncertainty that can be named.

**13.4** If a rule exists because a script toggles a class or reads a number, the comment names the script.

**13.5** A comment that names a file, class, or variable MUST name one that exists in this repository, not one that exists only in a reference site.

**13.6** MUST NOT leave commented-out code or empty rule blocks.

**13.7** Examples and comments MUST NOT use real products, people, or titles. Use placeholders (`widget`, `.example`).

**13.8** Explanations use `//` comments in SCSS and script files, and the markup language's comment form elsewhere.

```scss
// COMPLIANT: states the dependency and the reason.
// Fixed circle shown once the page is scrolled past the threshold that
// the widget's script sets (.is-visible). The arrow is an <img> whose
// color comes from the SVG file; `color` below applies only to the
// alt text if the image fails to load.

// NON-COMPLIANT (13.1): restates the code.
// set the background color to the surface role

// NON-COMPLIANT (13.2): describes history.
// this used to be 16px before the redesign

// NON-COMPLIANT (13.3): hedges without a named uncertainty.
// probably needed for older browsers
```

---

# 14. Formatting

**14.1** Indentation is 2 spaces per nesting level in `.scss` and in every markup file the profile's §15.9 lists. Tabs MUST NOT be used.

**14.2** Strings use single quotes in SCSS and script files; markup attributes use double quotes: `url('…')`, `[data-theme='dark']`, `content: ''`, `@error '…'`, `@use 'sass:map'`.

**14.3** One declaration per line, `property: value;`, trailing semicolon always.

**14.4** One selector per line in a selector list; one space before `{`.

**14.5** One blank line between rules.

**14.6** Units: `px` for lengths; `ch` for measure; `em` for text-relative offsets; unitless `line-height`; `0` without a unit.

**14.7** Hex values are lowercase and appear only in `_variables.scss`.

**14.8** Interpolation in `calc()`: `calc(#{$a} - #{$b})`.

**14.9** Lines are at most 100 characters in SCSS; wrap long values onto indented continuation lines.

---

# 15. Compliance procedure

**15.1** Write to the rules in §0–§14. Do not write first and audit later.

**15.2** If code execution is available: save the files, run `python3 scripts/check_styles.py --profile <path to the profile>` from the repository root, and fix every `ERROR` before returning. For each `WARN` on lines you added or changed, fix it; for each `WARN` you leave, list it under `Not met:` with its rule ID (0.5 covers warnings on untouched lines).

**15.3** If code execution is not available: write `checker not run` under `Not run:` (0.7, 0.8) and audit by inspection the rules in §15.4's second sentence.

**15.4** The checker enforces these rule IDs: 1.1.1, 1.2.1–1.2.8, 2.1.1, 2.3.1, 3.1.1, 3.1.3, 3.3.1, 3.3.3, 3.3.4, 3.4.2–3.4.5, 3.4.8, 3.5.1, 4.1.1, 4.1.4, 4.2.1, 5.1.2, 5.1.3, 5.2.1, 5.2.3, 5.3.1, 5.4.4, 6.2, 6.5, 8.1.3, 8.1.4, 8.4.1, 9.1.4, 12.1.1, 13.2 (keyword list), 13.5, 13.6, 14.1, 14.2, 14.6–14.9, 15.7, 16.2, 16.3, and `syntax` (unbalanced delimiters). Every other rule MUST be verified by inspecting your output against its text. Rules that depend on judgment and cannot be mechanized: 0.16, 1.4.1, 3.1.2, 3.1.4, 3.3.5, 3.4.1, 3.4.6, 3.4.7, 3.5.2, 7.2.1, 8.2.x, 8.3.x, 9.2.x, 11.x, 12.4.1, 12.4.2, 12.4.4, 13.1, 13.3, 13.4, 13.7.

**15.4a** The color audit (3.6.8) and the layout audit (3.7.1) are further gates and are not part of the checker. A migration passes only when the checker has no `ERROR`, the color audit has no unlisted difference, and the layout audit has no `CHANGED` or `MISSING` line that is not an `EXCEPTION`. A pack adoption passes only when `site_update.sh --apply` ran without a refusal from the CSS guard (3.8.1).

**15.5** The checker is `scripts/check_styles.py`, one copy shared by every site and kept outside this guide. If it is not in the conversation, request it (0.3). With no path argument it checks `../src` relative to itself; pass the `src` path as the first argument when it is saved elsewhere. It reads the markup the profile's §15.9 lists. Messages begin with the rule ID. It prints, per rule, items checked and violations, then every `ERROR` and `WARN`. `ERROR` exits 1; `WARN` does not. It does not compile Sass.

**15.6** After any change to the checker, run `python3 scripts/check_styles.py --self-test`. All fixtures MUST pass. A rule newly enforced by the checker MUST add a fixture case that triggers it.

**15.7** `--profile` compares the profile's tables to the code and reports every mismatch as an `ERROR`: §1.1 (files), §2.2 (tokens and values), §3.2 (roles and values), §3.5.1 (contrast), §12.2 (script-affected selectors), §12.3 (partials and classes). A change to a file, token, role, state-toggled selector, or partial class MUST update the matching table in the same change, and the table formats MUST NOT change. A class a partial defines, including a new one in an existing partial, MUST be listed for that partial in §12.3. The profile's §1.4 table is not compared; 1.4.3 covers it.

**15.8** Common substitutions:

| Instead of | Write |
|---|---|
| `#212121`, `rgba(0, 0, 0, 0.1)`, `white` | `color(gray, jet)` (fixed bar) or `theme(text)` (page); add a role if none fits |
| `@media (min-width: 768px)` | `@include breakpoint($small-screen) { … }` |
| `padding: 11px 22px` | `padding: $space-sm $space-md` |
| `transition: all 0.3s ease` | `transition: $transition` |
| `transform: translateY(-0.25rem)` on hover | `@include lift-on-hover;` |
| `[class^='flex__'] { … }` | A placeholder (`%name`) extended by each class |
| `rgba(theme(surface), 0.5)` | A new role defined in both themes |
| `#section-top { … }` | A class selector |
| A `style` attribute or prop in markup | A class; a role or token in the stylesheet |
| A utility-class name in markup (`class="flex gap-2"`) | A class from the profile's §12.3 |
| `.nav .nav__item .nav__link .nav__icon { … }` (4 levels) | Flatten: `.nav__icon` |
| `opacity: 0;` alone to hide | `opacity: 0; visibility: hidden;` |
| An original chromatic color changed to pass a role threshold | Keep the original; list the role under `exempt roles` (3.5.3, 3.6.6) |
| A gray, white or black original (`#393939`, `#fff`) | The nearest shared gray tone (3.6.2) and a row in the profile's color remap (3.6.11) |
| `lighten()` or `darken()` of an original, retyped by hand | The tone recorded from the original build (3.6.3) |

## 15.10 Migration procedure

**15.10.1** Before any file changes: record the commit that holds the original, the theme it presents, and its pages at the widths in 0.18. Write the original chromatic palette and the shared gray tones into `$color-map` first (3.6.2) and map the roles to it (3.6.6). List every route the site has in the profile's `## 0.18 Layout audit` table (3.7.1). A site whose `_themes.scss` was in its first commit, or that had none, names the original commit in `original_ref()` of `site_migrate.sh`; `auto` takes the parent of the commit that added `_themes.scss`.

**15.10.2** Order of work: palette and roles; then each partial, color by color, taking the original value from the original build (3.6.3); then layout and elements (0.18); then the profile.

**15.10.3** Gates, in order: `check_styles.py` with no `ERROR`; lint, audit, and build; `site_migrate.sh <site> audit` with no unlisted difference; `site_migrate.sh <site> layout` with no unlisted difference. `site_migrate.sh <site> verify` runs all of them. Each gate that was not run is listed under `Not run:` (0.7).

**15.10.4** The person's visual comparison of the pages is the last gate and MUST NOT be reported as done by Claude (0.8).

**15.10.5** The shared page shell pads the top of `#section-top` by `$header-height`. A site whose header is `position: fixed` sets `$header-height: 0`. The gate: with content shorter than the viewport, at 1280px wide, `#section-top`'s `offsetHeight` equals `innerHeight` and the page has no scrollbar; `getComputedStyle(document.querySelector('#section-top')).paddingTop` reads `0px`. A footer that measures one pixel more than `$footer-height` makes `.content`'s `min-height` from the measured footer necessary (`eidetus`, `petlia`). The second gate, for a site whose header is `position: fixed`: at 375px and at the widths in 3.7.1, the layout audit's `covered`, `bottom` and first-text position equal the original's; the page takes no top offset that the original did not have (7.2.1). Where the original did start its content below the header, the offset is the header's measured height, not a fixed pixel value.

**15.10.6** Migration loop for the layout audit, in this order: run `site_migrate.sh <site> verify` once; read the diagnosis it prints; write one script that fixes every cause the data explains; run `verify`; when the rows that remain are box or `scrollHeight` differences whose cause one more round does not isolate, run `layout_review.sh <site> accept "<reason>"` (3.7.5). Each fix script guards its own precondition and aborts on a second run.

---

# 16. Profiles

**16.1** A site adopts this guide through a profile: one document per site, named `style_profile_<site>.md`, that holds every site-specific fact the rules refer to. A rule in §0 to §15 MUST NOT name a site's file, class, token value, or script.

**16.2** A profile has these sections, under these headings (15.7 and the checker parse them): `## 1.1 Layout` (the tree), `## 2.2 Token reference`, `## 3.2 Roles`, `**3.5.1**` (the contrast table, under `## 3.5 Contrast`), `## 12.2 Script-affected selectors`, `## 12.3 Components and hooks`, `## 15.9 Checker settings`. A missing heading stops the checker (16.2). A profile adds the sections its site needs, under the number of the rule they extend: `## 0.13 Code outside the styles`, `## 0.18 Layout audit` (a table whose first column is a route in backticks, `/` or `/about`; 3.7.1), `## 0.18 Layout audit exceptions` (3.7.2), `## 1.4 Reference site` (when it has one), `## 1.5 Pack adoption exceptions` (a table whose first column is `` `selector { property }` `` and whose second is the reason; 3.8.2), `## 2.3 Derived values` (geometry derivations and mirrored script constants, 2.3.2 and 2.3.3), `## 3.1 Brand elements`, `## 3.4 Theme mechanics`, `## 4.3 Image mixins`, `## 5.4 Cascade order`, `## 7.1 Rows outside the grid`, `## 7.2 Mount point`, `## 8.1 Coupled sub-blocks`, `## 8.2 Hover and transitions`, `## 9.1 Heading exceptions`, `## 9.2 Long-form content` (when it has any), `## 11.5 Control sizes`, `## 11.7 Status text`, `## 11.8 Expanding regions and tabs`, `## 12.1 Layout components and generated rule`, `## 12.4 Runtime class names`, `## 3.6 Color audit exceptions` (a table whose first column is `` `selector { property }` `` and whose second is the reason; `` `selector { * }` `` covers a selector; the color audit reads it, 3.6.7), `## 3.6 Color remap` (a table whose first two columns are an original hex and its new hex in backticks; the color audit reads it, 3.6.11).

**16.3** `## 15.9 Checker settings` is a table of `` `key` | value `` rows with these keys, all required: `stack` (text), `markup extensions` (`.tsx`, `.ts`, and so on), `markup roots` (directories or files, relative to the `src` directory the checker is given; `.` is that directory), `theme key files` (the file that reads the saved key with `getItem('<key>')`, then the file that declares `STORAGE_KEY = '<key>'`; `none` when the site has no theme toggle), `exempt roles` (`theme:role` pairs such as `dark:fill-strong`, or `none`), `!important files` (3.5.3, 5.3.1). One more key is optional: `text-shadow files` (9.1.4; paths relative to `src/styles`, such as `components/_typography.scss`; absent when the site has no text shadow). The checker reads the table.

**16.4** The checker derives its other settings from the profile: state-toggled classes and attributes from §12.2, markup hooks that have no rule from the line in §12.3 that begins `Markup hooks with no rule:`, thresholds from the Required column of §3.5.1, spacing steps from the `$space-*` values in `_variables.scss`, and roles from `_themes.scss` and the `$site-roles-*` lists in `_variables.scss`. A core role's required value in §3.5.1 MUST equal the minimum in 3.5.1; 15.7 reports a difference.

**16.5** A change to a site fact is a change to its profile, in the same change as the code (15.7).

**16.6** A profile records the theme the site presented before its migration, and the commit before the migration, in `## 3.4 Theme mechanics`. The color audit and `site_migrate.sh` take the theme from there and from `original_theme()` in `site_migrate.sh`; the two MUST agree.

---

# References

- Sass interpolation, including custom property values: <https://sass-lang.com/documentation/interpolation/>
- Sass math module (`math.div`, `math.percentage`): <https://sass-lang.com/documentation//modules/math>
- Sass numeric operators: <https://sass-lang.com/documentation/operators/numeric/>
- CSS Color Adjustment Module Level 1 (`color-scheme`): <https://www.w3.org/TR/css-color-adjust-1/>
- WCAG 1.4.3 Contrast (Minimum): <https://w3c.github.io/wcag/understanding/contrast-minimum.html>
- WCAG 1.4.11 Non-text Contrast: <https://www.w3.org/WAI/WCAG22/Understanding/non-text-contrast.html>
- Sass mixed declarations (`mixed-decls`): <https://sass-lang.com/d/mixed-decls>
