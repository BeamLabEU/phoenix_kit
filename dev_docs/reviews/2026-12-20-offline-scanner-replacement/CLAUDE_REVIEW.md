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

## Follow-up: Codex's review and fix (`1cb1dbb11`, `e1094929f`)

Codex reviewed `d2b1b31c7` and found real gaps in it. I re-ran its claims
instead of taking the counts as given, then probed shapes its tests do not
use. Chromium 159 (`chrome-headless-shell`), loopback, `test/browser/offline.cjs`.

### Its findings hold

| Assets under test | Suite result | Failing cases |
| --- | ---: | --- |
| `d2b1b31c7` (mine) | 41/51 | openParagraph, openComment, svgNoscript, movedBase, whitespace, multiple, buildChanged, buildAdded, buildRemoved, excessiveDepth |
| `e1094929f` (Codex's fix) | 51/51 | — |

So the six failures of my commit are reproduced (noscript left open, a
comment across `</noscript>`, an SVG `noscript`, a base moved after the
script, two `rel` token forms), and the four build-id and parser-escape
cases are new behaviour that goes red without the fix. The approach of the
fix is sound: the noscript path parses inside template content of the live
document, so scripting-on parsing is kept and nothing in it is live; every
`</template` in the input adds one wrapper, and an end tag can pop only one
template, so the response cannot reach the live document. The build id is
compared before the tab is asked, and an equal id still checks the files.
CHANGELOG entries are under `## Unreleased`, as they should be.

### BUG - MEDIUM — An SVG `<link>` became a required file (fixed)

The new selector is `link[rel][href]`, and the `rel` token check ran only
for `tagName === "LINK"`. Inside `<svg>` or `<math>` the parser makes a
foreign `link` whose `tagName` is `link`, so it skipped the check and fell
through to the SVG branch, which counts its `href`. The browser never
fetches it; the worker does, and a URL that does not answer fails the save:

```html
<svg><link rel="icon" href="/kit/nothing"></link></svg>
<script src="/build-1.js"></script>
```

`e1094929f`: first save `kept 0, failed 1`, the page can never be saved.
`d2b1b31c7` and `v3.13.0`: saved. Fixed by skipping every `link` that is not
an HTML one (`tagName !== "LINK"`, which is upper case only for HTML
elements), before the `rel` check. New suite case `svgLink`: red on
`e1094929f`, green after. A unit test in `offline_logout.test.cjs` cannot
show it: the mini DOM's selectors match upper-case tag names only, so a
foreign `link` is never found there; the Chromium case is the check.

### Other probes, all fine

- `rel="alternate stylesheet"` is now counted; Chromium fetches it, so both
  saves behave (`alternateCss` probe passed).
- A `<base>` in `<body>` after the script: the script keeps the document URL
  on both sides (`bodyBase` probe passed).
- A `<base href>` that is not a URL (`http://[`): Chromium then loads no
  relative script at all, so the page is broken online too; the check refuses
  it (the parse throws). Not worth handling.

### Also changed

- `AGENTS.md` (`CLAUDE.md`) "Publish" listed the prerelease steps without the
  new `test.browser`; added, pointing to `CONTRIBUTING.md` for the setup.

### Verification

- `node test/browser/offline.cjs`: 52/52 (with `svgLink`).
- `mix precommit`: passed, 1,711 JS tests.
- `mix test test/phoenix_kit/offline_foundation_test.exs`: 21 tests, 0 failures
  (build id and header stamping). The full Elixir suite was not re-run: this
  follow-up changes no Elixir code.
