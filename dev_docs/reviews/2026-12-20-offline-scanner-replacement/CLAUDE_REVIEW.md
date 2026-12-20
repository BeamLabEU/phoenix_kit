# The offline worker's HTML scanner replaced by the browser's parser

Date: 2026-12-20, after the 3.13.0 release. Unreleased.
Plan: the 3.13.0 entry of `dev_docs/todos.md` (removed with this change), from
the outside review that ended the 3.13.0 rounds
(`dev_docs/release_reviews/3.13.0/CLAUDE_REVIEW.md`, "Release on 2026-12-20").

## Why

Before keeping a page offline, the worker checks that the page it fetched
names no script or style that the asking tab does not have (a tab opened
before a deployment). A worker has no HTML parser, so 3.13.0 read the HTML
with a regex scanner (`pageMatches`, `childNamespace`, `tagAttributes`,
`BREAKOUT`, `VOID_HTML`). Each review round found markup that the scanner
read differently from the tab's browser (templates, `<noscript>`, SVG
`href`, `<foreignObject>`, breakout tags, CDATA) and added a rule. Two
parsers kept disagreeing.

## What changed

- **Worker** (`priv/static/assets/phoenix_kit_offline_sw.js`): after fetching
  the page and checking whose it is, `askTab` posts
  `{type: "pk-offline:check", check, html, url}` to `event.source` and waits
  `CHECK_WAIT_MS` (10 s) for `pk-offline:checked` with the same `check`
  from the same client id. `freshMatches` keeps the 3.13.0 rule: every file
  of the site's origin, of `kitOrigins`, of the kit by name (`KIT_FILE`), or
  marked `data-pk-offline-required` must be in the tab's list, and inline
  facts must pass `factsMatch`. No answer, or an answer without the three
  arrays, is `reason: "reload"`. The worker stores the HTML it sent. The
  scanner is gone; `factsMatch` stays (it reads the kit's own facts).
- **Tab** (`priv/static/assets/phoenix_kit.js`): `check(e)` parses the HTML
  into an inert `<template>` and lists files with `pageFiles`, now taking a
  parsed root and a base. It ignores tags inside `<noscript>` and resolves
  URLs against the first HTML `<base href>` outside `<noscript>`, itself
  resolved against the fetched URL. Resource Timing is read only for the
  live page. It answers from any pending `ask`; a parse error answers with
  no lists.
- **Why not `DOMParser`**: it parses a whole document with scripting off.
  In `<head>`, an `<img>` inside `<noscript>` ends the noscript early, so a
  `<link>` or `<script>` after it becomes a live tag. The live page, with
  scripting on, reads the whole noscript as text. The template's fragment
  parse also has scripting off, but it never enters the head state, so those
  tags stay inside `<noscript>` and are filtered out. In Chromium, the
  `headNoscript` case below fails with `DOMParser` and passes with the
  template. Neither one fetched anything: the probe saw no image requests.
- **Size budget** for `phoenix_kit.js`: 540 → 544 KiB (553 622 B), with a
  note in `test/js/admin_split.test.cjs`.

## Evidence

- **Unit tests.** The worker suite drops 19 scanner test cases (66 → 47);
  the real browser check below covers that markup. It adds 10 tests of the
  protocol (→ 57):
  - the tab reads exactly the page that gets kept;
  - a refusal, with nothing kept, for each kind of required file the tab
    lacks (site origin, marked, kit by name, kit origin, inline facts);
  - a file of another origin is not required;
  - no answer, an answer without lists, and an answer from another tab
    are each refused.
  The tab suite adds 2 tests, with a fake template: the noscript filter, the
  first HTML base, SVG `href`, the marked subset, inline facts, no Resource
  Timing, and a parse error answered with no lists. 11 of the 12 new tests
  fail when `phoenix_kit.js` and the worker are swapped back to HEAD
  (`751f40f45`). The 12th, "a file of another origin … is not needed",
  guards against a regression, so it passes on both versions.
- **Real browser:**
  `dev_docs/reviews/2026-12-20-offline-scanner-replacement/browser_check.cjs`,
  Chromium 159 headless shell. For each markup the check:
  1. keeps the page;
  2. moves the deployment on and asks again, expecting `reason: "reload"`;
  3. reloads offline, expecting the first script to run.

  It covers Codex's 3.13.0 SVG cases, plus comment, noscript, template,
  nested template, textarea, unquoted, upper case, base, two bases, SVG base,
  head noscript, entity, script escape and plaintext.

  | Code | Result |
  |---|---|
  | This change | 36 / 36 |
  | The same with `DOMParser` in place of the template | 35 / 36: `headNoscript` refused every time |
  | 3.13.0 scanner (HEAD) | 33 / 36: `entity` (`&#39;` in a script URL), `scriptEscape` (`<!--<script>` inside an inline script), `plaintext` refused every time |

  One Chromium detail: its preload scanner treats an SVG `<base>` as a base
  and fetches a guessed URL. Resource Timing then lists it, and the tab keeps
  it as an extra file (`svgBase` keeps 4). The check accepts that.

## Limits that remain

- A file loaded without a tag (an import, a script that adds a script) is
  known only from the tab's own Resource Timing, not from the fresh HTML.
- A `<noscript>` with a comment or raw-text element (`<textarea>`,
  `<style>`, …) left open across its own `</noscript>`: the fragment parse
  (scripting off) and the live page (scripting on) end the noscript in
  different places.
- A tab still on the 3.13.0 bundle does not answer, so its download waits
  10 s and is refused with "reload". Reloading loads the new bundle.

Both are in `guides/offline-media.md`, "Deployments". The contributor guide is
`dev_docs/guides/2026-12-11-offline-foundation.md`, "Deployments".

## Running the browser check

```bash
MIX_ENV=test mix compile
NODE_PATH=<playwright-core's node_modules> CHROME=<chromium or chrome-headless-shell> \
  node dev_docs/reviews/2026-12-20-offline-scanner-replacement/browser_check.cjs
```

In this container the headless shell needs some Debian libraries unpacked
next to it (`LD_LIBRARY_PATH`): libatk, libatk-bridge, libatspi, libgbm,
libxkbcommon, libXcomposite, libXdamage, libXfixes and libXrandr, from
bookworm, with their dependencies.
