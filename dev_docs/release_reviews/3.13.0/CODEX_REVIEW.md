# PhoenixKit 3.13.0 release review — Codex

## Review of `d3005752b` and fix in `3cfadce29` on 2026-12-20

**Claude's three reported cases passed in Chromium. I fixed a related
CDATA regression in `3cfadce29`.** A real `<div>`, `<font color>` or
`</p>` inside SVG changes how Chromium reads the following script.
All three cases failed on `0156dca53` and passed on `d3005752b`. A
`<font>` without color, face or size kept the script in SVG on both.

### BUG - MEDIUM — Text in an SVG style could hide a changed script (fixed)

I saved this page fragment, changed the script URL to `/build-2.js` on
the server and saved again from the same tab.

```html
<svg>
  <style><![CDATA[/* <div> */]]></style>
  <script href="/build-1.js"></script>
</svg>
```

On `d3005752b` the worker interpreted the comment's `<div>` as an
element. It switched to HTML rules and missed the changed SVG `href`.
The second save reported three entries kept and zero failures. After
disconnecting and reloading, neither version of the script ran.
I also confirmed an older problem. A script example inside CDATA could
cause a permanent reload prompt on an unchanged page.

The [worker](../../../priv/static/assets/phoenix_kit_offline_sw.js#L549)
now skips CDATA text in SVG and MathML. It distinguishes declarations
directly inside `foreignObject` from declarations in its HTML children.
The stale tab now receives `reload` and the saved first script runs offline.

### Checks and limits

- I expanded the [reproducible Chromium check](CODEX_SVG_CHECK.cjs).
  With the same 21 cases, `0156dca53` passed 14, `d3005752b` passed 17
  and `3cfadce29` passed all 21. The 28 earlier browser cases also passed.
  Chromium 159 ran against localhost fixtures. The worker still uses a
  limited scanner. I did not test a full host app or other browsers.
- All three new worker tests failed on `d3005752b` and passed after the
  fix. The public bundle stayed at 551,752 bytes, 1,208 below its limit.
- All 69 tests across the eight offline Elixir files passed with PostgreSQL.
  The role lacks `CREATEROLE`. I did not repeat the full Elixir suite.
- `mix precommit` passed with 1,715 JavaScript tests. `mix prerelease`
  passed all seven release checks and removed the tarball. ExDoc still
  warns about references to filtered modules.

## Review of `5e59110b9` and fixes in `0156dca53` on 2026-12-20

**The SVG title fix holds. The script change could still report success with
a missing script.** I verified Claude's changes in Chromium 159, corrected
the script handling and fixed the `foreignObject` case in `0156dca53`.

### BUG - MEDIUM — SVG scripts could be missing offline (fixed)

1. Serve a page containing `<svg><script href="/build-1.js"></script></svg>`.
   Have the script set a value on `window`. Save the page with
   `PhoenixKitOffline.worker.keepPage([])`.
2. Leave the tab open. Change the script URL in the server's HTML to
   `/build-2.js`, keep both scripts available and save again.
3. On `5e59110b9` the second save succeeded. I disconnected Chromium,
   reloaded the page and found the value missing. With an extensionless
   URL the script was absent even on the first offline reload.

The simulated test assumed the browser never listed the SVG script.
Chromium ran it. Resource Timing supplied the first URL when it ended
in `.js`. The worker ignored the second URL because it only read `src`.
The same failure occurred with `xlink:href`.

The [tab](../../../priv/static/assets/phoenix_kit.js#L12528) and
[worker](../../../priv/static/assets/phoenix_kit_offline_sw.js#L517)
now read HTML scripts by `src` and SVG scripts by `href`, falling back to
`xlink:href` only when `href` is absent. This also lets the host require a
cross-origin SVG script with `data-pk-offline-required`. The stale tab now
asks for a reload and the original script still runs offline.

### BUG - LOW — HTML inside SVG could cause a permanent reload prompt (fixed)

A `textarea` inside `<svg><foreignObject>` contained a script example.
The worker treated it as a live script and refused an unchanged page.
It now tracks where HTML resumes inside SVG and MathML. Nested SVG can
switch back to SVG rules without changing how later elements are read.

### Checks and limits

- Seven of the 11 [Chromium checks](CODEX_SVG_CHECK.cjs) failed with
  the worker and bundle from `34d5a9ede`. All 11 passed on `0156dca53`,
  along with the 28 earlier browser cases. I used temporary localhost
  fixtures. I did not test a full host app or other browsers.
- Four regression tests failed on `34d5a9ede` and passed after the fix.
  I replaced the test that expected an SVG script to be ignored with
  separate HTML and SVG assertions.
- All 69 tests across the eight offline Elixir files passed with PostgreSQL.
  The role lacks `CREATEROLE`. I did not repeat the full Elixir suite.
- `mix precommit` passed with 1,708 JavaScript tests. `mix prerelease`
  passed all seven release checks and removed the tarball. ExDoc still
  warns about references to filtered modules.
- The worker scans tags and attributes without a full HTML parser. Hosts
  should still version asset URLs when code or imports change.

### Repeating the browser check

From the repository root, with the project dependencies installed, make
`playwright-core` available to Node (via `NODE_PATH` for an external
installation) and set `CHROME` to the Chromium executable. The check
uses the compiled worker, the public bundle on disk and two loopback
servers. It runs separately from `mix precommit`.

```sh
MIX_ENV=test mix compile
node dev_docs/release_reviews/3.13.0/CODEX_SVG_CHECK.cjs
```

## Review of `8461c6789` and fixes in `a5e77d42b` on 2026-12-20

**Claude's examples passed. I reproduced and fixed two further regressions.**
I compared the worker before Claude's change, the worker on `c21e9c21f`
and the updated worker in Chromium 159. The ordinary `<noscript>` stylesheet
and `<template>` script no longer prevent a save. A CORS response can
replace an opaque optional copy, and an opaque response cannot replace a
checked one.

### BUG - MEDIUM — The deployment check could skip a live script (fixed)

I saved a page containing
`<template-panel><script src="/build-1.js"></script></template-panel><template></template>`.
I changed the server's HTML to name `build-2.js` and saved from the open
tab. The worker treated the custom element as the start of a template and
skipped everything through the real template's closing tag. It reported
success. The new script was missing offline. Conversely, an unchanged
nested template could cause a permanent reload prompt, as Claude noted.

The [worker](../../../priv/static/assets/phoenix_kit_offline_sw.js#L524)
now reads complete tag names, tracks template depth and skips text such as
the contents of a textarea. The stale tab now receives `reload` and the
first script still runs offline. The nested template saves successfully.

### BUG - MEDIUM — An optional refresh could overwrite another page's required script (fixed)

I saved two paths under one account. The first marked a cross-origin
script `data-pk-offline-required`. The second used the same URL without
the marker. Its background refresh received a 200 HTML sign-in page with
CORS headers. The worker replaced the script and the first page lost it
offline. The prior worker preserved the script.

The [worker](../../../priv/static/assets/phoenix_kit_offline_sw.js#L451)
now marks optional requests only in Cache Storage. A required save removes
the marker. An optional refresh cannot replace a required entry. I verified
that a checked optional script still refreshes and that the required page
retains its script. Older caches lack the marker, so checked entries stay
protected even if they were optional. Older opaque entries can still be
replaced. This protects shared entries across pages. It does not validate
the contents of an arbitrary 200 response when first saving a required URL.

### Checks

- All 16 earlier Chromium scenarios passed. I also ran eight host markup
  and cache cases and four worker upgrade cases using temporary localhost
  fixtures, the generated worker and the shipped public bundle.
- Five of seven added [worker tests](../../../test/js/offline_worker.test.cjs#L545)
  failed on `c21e9c21f`. The other two cover quoted attributes and an
  empty SVG title. All seven passed after the fixes.
- All 69 tests in the eight offline Elixir test files passed with
  PostgreSQL. The role lacks `CREATEROLE`. I did not repeat the full
  Elixir suite.
- `mix precommit` passed with 1,702 JavaScript tests. `mix prerelease`
  passed all seven release checks and removed the tarball. ExDoc still
  warns about references to filtered modules.

## Fixes and verification of `cbac041e3` on 2026-12-20

**All three findings from the review of `820f91ed9` are closed.** This
supersedes the hold below. I fixed the worker, browser code and Media
dialog in `cbac041e3`, added regression tests and updated the changelog
and [offline guide](../../guides/2026-12-11-offline-foundation.md#the-offline-service-worker).

1. **Interrupted writes.** The [worker](../../../priv/static/assets/phoenix_kit_offline_sw.js#L434)
   writes the replacement page and assets to an inactive cache. It
   switches the account's saved pointer only after every required write
   succeeds. Concurrent saves take turns. A partial response and a
   `Vary: *` rejection both left B incomplete and A usable offline.
   I also closed Chromium while the new bundle was partly written,
   shut down both servers and reopened the same profile offline.
   A still loaded its controls and opened page two.
2. **Deployments.** The [worker checks](../../../priv/static/assets/phoenix_kit_offline_sw.js#L494)
   the required URLs in the fetched HTML and the library filenames in
   generated install facts against the open tab. With either a changed
   digest or changed admin filename at the same install-script URL, the
   stale tab refused the download. A fresh tab succeeded. Media asks
   the user to reload and retry in all supported languages.
3. **Slow optional scripts.** The [worker replies](../../../priv/static/assets/phoenix_kit_offline_sw.js#L592)
   before trying missing optional files. Their fetches have a six-second
   limit. With analytics delayed for 33 seconds, the folder was ready
   in 49 ms on localhost and opened page two offline.

### Verification and limits

- All 16 original Chromium scenarios passed, including the four that
  failed before. The two additional cases with an unchanged install-script
  URL and the browser restart check passed too. Chromium 159 ran the
  generated service worker and shipped bundles against temporary
  localhost fixtures with synthetic accounts and pages.
- In an extra check I stopped the worker through DevTools during the
  partial write and shut down both servers. Reload and page two worked.
  Adding Playwright offline emulation to that forced stop stalled the
  reload even in a control with a completed download. I could not verify
  that combination. The full browser restart above used offline
  emulation successfully.
- The [worker regression tests](../../../test/js/offline_worker.test.cjs#L470)
  cover failed response bodies, cache and pointer write failures, cold
  starts, overlapping saves, deployment changes and delayed analytics.
  Eight of nine targeted checks failed against the previous code. The
  concurrent save check passed both before and after the change.
- `mix precommit` passed, including 1,692 JavaScript tests. All 504 tests
  in the 26 Elixir test files changed since `d1605ad4d` passed with
  PostgreSQL, seed 608469 and six concurrent cases. The database role
  lacks `CREATEROLE`. I did not rerun the full Elixir suite.
- `mix prerelease` passed all seven release checks and removed the
  tarball. ExDoc still warns about filtered references.
- Budget space for two copies of the saved page and its assets. Photo
  packs remain separate. Hosts should version asset URLs when changing
  code or imports. Arbitrary host code changes behind identical URLs
  cannot be inferred from the kit's install facts.

## Verification of `820f91ed9` on 2026-12-20

**Hold 3.13.0.** The Chromium cases from the previous review now pass.
Two release blockers remain. A download interrupted while
writing the cache can still break another folder. A tab left open across
a deployment can report success with mismatched HTML and scripts. I also
found a timeout caused by an optional script. This section covers
`30600c5e8..1ae3a8db4` and supersedes the earlier verdicts.

### BUG - HIGH — A partial write still breaks a ready folder

1. Download folder A. Its cached page loads the first admin bundle.
2. Change the admin bundle URL and open folder B in another tab for the
   same account. Let the new script load normally online.
3. During B's download, return 200 and the full `Content-Length` for the
   new bundle, send 2,000 bytes and close the connection.
4. B correctly reports failure. A is still marked complete. Disconnect
   and reload A. The cached HTML now names the new bundle, but only the
   old bundle is present. The controls never start and page two is unreachable.

I got the same result with a complete 200 response carrying `Vary: *`,
which Chromium refused to cache. A 503 instead preserved A, as did the
previous 404 without CORS. A complete, cacheable 200 let both folders work.

[`fetchKept`](../../../priv/static/assets/phoenix_kit_offline_sw.js#L401)
checks the status before the body finishes. The worker then starts
[independent writes to the live cache](../../../priv/static/assets/phoenix_kit_offline_sw.js#L446).
A rejected write reports zero kept, but other writes can still finish.
Stage a complete set in a separate cache, wait for every required write,
then switch the active reference in one operation. Leave the previous
set available if any step fails. Cover both body interruption and cache
rejection in a test. The [changelog](../../../CHANGELOG.md#added) and
[offline guide](../../guides/2026-12-11-offline-foundation.md#the-offline-service-worker)
currently promise that every failure preserves earlier folders.

### BUG - HIGH — A download can mix two deployments and report success

I kept A, opened B and left its tab open. I then changed the server's
HTML to reference a new digest of `phoenix_kit_modules.js` naming a new
admin bundle. Both versions remained available. I downloaded B without
reloading that tab. All requests succeeded and both folders said ready.
The cached HTML referenced the new digest, but the cache held only the
old scripts. A reopened offline without controls. With no deployment,
or with B opened after the deployment, A opened page two offline.

[The tab lists its loaded scripts](../../../priv/static/assets/phoenix_kit.js#L12614)
while [the worker fetches fresh HTML](../../../priv/static/assets/phoenix_kit_offline_sw.js#L424).
Neither checks that the two belong together. Compare a build identifier
covering the required assets on the open page and the fetched response.
On a mismatch, preserve the previous download and ask for a reload.
Staging writes alone cannot catch this case because every write succeeds.

### BUG - MEDIUM — Slow optional analytics can block readiness

The worker [waits for optional requests](../../../priv/static/assets/phoenix_kit_offline_sw.js#L441)
and their [cache writes](../../../priv/static/assets/phoenix_kit_offline_sw.js#L448)
before replying. An unmarked analytics script on an unrelated origin
loaded online. Its offline download returned 503 after 33 seconds.
[The page timed out](../../../priv/static/assets/phoenix_kit.js#L12595)
after 30 seconds. Five seconds later all six required entries were cached,
but the folder remained incomplete and page two would not open. With an
immediate 503 the folder worked. Let required files determine the reply
and handle optional files separately with a bounded lifetime.

### Confirmed fixes and checks

- The original two-tab case passed for a 404 with and without CORS.
  B stayed incomplete and A retained its verified admin script and navigation.
- Native imports worked on the page's origin and a second origin.
  The module script URL was captured. A 503 for the kit module, the
  separately hosted install facts (including a digested name) or a host
  script marked `data-pk-offline-required` prevented success. The
  corresponding 200 responses worked offline.
- Account switching and sign-out still passed across a worker
  restart. Image retries fetched restored bytes at the same version.
  Page 200 opened offline and a 201-page folder was refused.
- `mix precommit` passed, including all 1,684 JavaScript tests.
- `mix prerelease` passed all seven release checks and removed the tarball.
  ExDoc still warns about filtered references.
- With PostgreSQL, 504 tests across the 26 Elixir test files changed since
  `d1605ad4d` passed with `--seed 608469 --max-cases 6`. The database role
  lacks `CREATEROLE`. I did not repeat the full Elixir suite.
- In a repeat run of 16 Chromium cases, 12 passed and four failed.
  The two write failures above account for two of the four.
- Chromium 159 ran the generated worker, shipped bundles and admin loader
  against temporary localhost fixtures with synthetic accounts, pages and
  asset versions. I did not run a full host application. Only this review
  document changed in the repository.

## Verification of `d644acf89` on 2026-12-20

**Hold 3.13.0 for two offline readiness bugs.** All three original reproductions from
[the previous review](#verification-of-4b3ca8124-on-2026-12-20) now pass.
I also verified the new CORS warning. Further Chromium tests showed
that a folder marked ready can still lose its controls when disconnected.
This review covers `838458610..d405d0b97` and supersedes the earlier verdicts.

### BUG - HIGH — A failed download can break another folder that was ready

1. I downloaded folder A with the admin bundle on a second origin.
   The bundle returned 200 with CORS. Media marked A complete.
2. In another tab for the same person, I opened folder B. During its
   download the asset server returned 404 without CORS for that same
   admin script. B correctly showed the CORS warning and stayed incomplete.
3. I closed the second tab, disconnected Chromium and reloaded A.
   A still had `complete: true`, but the admin bundle and offline controls
   failed to load. Clicking page two left page one open.

The [worker writes the opaque response](../../../priv/static/assets/phoenix_kit_offline_sw.js#L404)
over the verified script in the [same per-person cache](../../../priv/static/assets/phoenix_kit_offline_sw.js#L426)
before it counts unverified files. With CORS on the same 404, the worker
could check the status, B stayed incomplete and A still opened page two.
Both downloads succeeded when the server returned 200.

Keep unverified responses out of the active cache. Stage new page and
script entries until the required files pass, so a failed refresh also
leaves the previous working set intact. Test the first folder after
the second download fails.

### BUG - HIGH — Media can miss scripts needed to start offline

The [public bundle](../../../priv/static/assets/phoenix_kit.js#L635)
gets its URL from `document.currentScript`. That value was null during
ES module execution. [The download list](../../../priv/static/assets/phoenix_kit.js#L12540)
then relied on script tags and their origins. I reproduced three cases
with the kit's [own admin loader](../../../priv/static/assets/phoenix_kit.js#L7102).

| Browser setup | Result |
|---|---|
| A same-origin `<script type="module" src="/app.js">` ran `import "/phoenix_kit.js"` in the browser. All requests succeeded online. | The worker cached `app.js` and missed its import. The folder was ready but the public bundle never ran offline. |
| A module tag loaded `phoenix_kit.js` on its own CORS-enabled origin. Its initial load succeeded and the worker's request returned 503. | Media treated it as optional and reported success. With a classic script tag, the same failure correctly prevented success. |
| Only `phoenix_kit_modules.js` came from a separate CORS-enabled origin. The worker's request returned 503. | Media reported success. Offline, the public bundle ran but lacked [the file names](../../../priv/static/assets/phoenix_kit.js#L694) needed to start the admin bundle. |

In every failing case page two was unreachable offline. Both separate-origin
controls worked with 200 responses. The first case uses a native browser
import. A build that inlines the kit into one classic script avoids that case.

Have the installer and host identify the required scripts explicitly,
including the install facts and any separately loaded kit module.
If the worker cannot account for them, keep the folder incomplete.
A 503 for a separate analytics script correctly left page two usable.

### Confirmed fixes

- **Account switching.** I held a host navigation from A until a later
  page identified B, then repeated with `anon`. The [worker](../../../priv/static/assets/phoenix_kit_offline_sw.js#L105)
  kept B or nobody respectively. Both A's kit and host pages were refused
  offline before and after I stopped the worker and saw Chromium restart it.
- **Images.** The [file route](../../../lib/phoenix_kit_web/controllers/file_controller.ex#L72)
  returned 409 with `private, no-store` during pending and failed edits.
  The controller tests also cover missing sizes and ordinary viewer
  requests. Chromium rejected both 409s and the previous server's two
  marked SVG responses. In each case a retry fetched the restored bytes
  at the same version.
- **Scripts and translations.** A separate classic public script now
  counts as required. Media refused a required admin script served without
  CORS for both 200 and 404 responses. The warning passed the nine
  translation checks. A successful CORS response let the page work offline.
  The [changelog](../../../CHANGELOG.md#added) explains the new requirement.

### Independent checks at `d405d0b97`

- `mix precommit` passed, including all 1,679 JavaScript tests.
- `mix prerelease` passed all seven release checks and removed the tarball.
  ExDoc still warns about filtered references.
- All 504 tests in the 26 Elixir test files changed since `d1605ad4d`
  passed with PostgreSQL, `--seed 608469 --max-cases 6`. The database
  role lacks `CREATEROLE`. The full 19,606-test run is [Claude's result](CLAUDE_REVIEW.md).
- Headless Chromium 159 ran the generated worker and shipped scripts on
  localhost with synthetic accounts and pages. I replayed real controller
  responses from a separate database test. I did not run a full host app.
- The public script measures 549,332 bytes, 3,628 bytes below the new
  540 KiB limit. Only this review document changed.

## Verification of `4b3ca8124` on 2026-12-20

**Hold 3.13.0.** The four Chromium cases from the previous review now
pass. I found three more ways the current code can fail, including an
account switch in two tabs that exposes the previous person's saved pages.
This section covers `7ab80c0a6..54a6d052b` and supersedes the earlier verdicts.

### BUG - HIGH — A late response can restore the previous account

With the kit at `/kit`, A kept stamped pages at `/kit/board` and
`/host/board`. A second tab started a slow host navigation as A. I held
its response until the first tab had switched to B and received B's
stamped `/kit/home`. When the old response finished, `pk-sw-state`
contained A again. I closed the slow tab and disconnected the browser.
Fresh tabs opened **both of A's pages with HTTP 200**. The unstamped
page stayed unavailable. This happened in all three runs.

The [navigation handler](../../../priv/static/assets/phoenix_kit_offline_sw.js#L233)
calls [`noteUser`](../../../priv/static/assets/phoenix_kit_offline_sw.js#L106)
in response order. An earlier request can overwrite a later identity for
the whole browser. Guard identity updates across navigations, shell saves
and Etcher's first save. Discard older observations once a newer request
has established the account, including when persisting the state. Test
both B and `anon` with A's response arriving last.

### BUG - HIGH — An edit placeholder counts as a downloaded photo

I took a versioned `large` entry from a real folder manifest, then set the
photo's edit state to `pending` and separately to `failed`. For both
`pk_download=1` requests, [the controller](../../../lib/phoenix_kit_web/controllers/file_controller.ex#L72)
returned a gray SVG with HTTP 200, `no-store` and `x-variant-status` of
`editing` or `edit-failed`. That branch runs before the version check.

I replayed each response in Chromium. Media reported **Ready**, set
`complete: true` and stored the SVG with the photo's version. After I
restored the photo at that version, retrying fetched zero files. The
[downloader](../../../priv/static/assets/phoenix_kit.js#L12680) accepts the
200 and [skips matching versions](../../../priv/static/assets/phoenix_kit.js#L12736)
on the next run.

For offline requests, refuse placeholders and [pending substitutes](../../../lib/phoenix_kit_web/controllers/file_controller.ex#L256)
before serving or redirecting. Keep the ordinary viewer's placeholder.
Also reject `editing`, `edit-failed` and `pending` responses in the
downloader. Test that a retry fetches the real image at the same version.

### BUG - HIGH — The public bundle can still be counted as optional

I served `phoenix_kit.js` from a second origin with CORS enabled and set
`PHOENIX_KIT_LIB_BASE` to the page's origin. The public script loaded
online, then its download for offline use returned 503. Media reported
**Ready** with five cached entries. Offline, the admin bundle raised
`phoenix_kit_admin.js must load after phoenix_kit.js` and page two would
not open. With a 200 response all six entries were present and page two
opened.

[`shellUrls`](../../../priv/static/assets/phoenix_kit.js#L12537) treats
everything outside the page and viewer library origins as optional.
Require the [script that loaded the kit](../../../priv/static/assets/phoenix_kit.js#L635)
even when the host serves it separately. Keep unrelated analytics optional.

**Documented limitation confirmed.** Without CORS, the [opaque fallback](../../../priv/static/assets/phoenix_kit_offline_sw.js#L368)
also counted a 404 for the admin bundle as success. The page reopened
without controls. The same 404 with CORS correctly left the pack incomplete.
A required script needs a verifiable response or an explicit warning that
offline readiness could not be verified.

### What passed

| Change | Independent result |
|---|---|
| Host pages | With sequential requests, A reopened its stamped host page. After switching to B, both host pages and A's kit page were refused offline. An uncached 6.25-second navigation finished online. |
| Version redirects | PostgreSQL tests passed for current and stale versions, including a private file. Chromium sent `pk_download=1` without the old header. A 409 and a same-origin redirect to version B both left A uncached. A separate storage origin received one GET and its version A bytes were saved. |
| External assets | Hosting the admin bundle and viewer libraries together on another origin worked with and without CORS when every script was available. |
| Pagination | Chromium opened page 200 offline. A 201-page listing returned the limit error and created no pack. The translation checks passed in all nine translated locales. |
| Concurrent drawing saves | The [offline write](../../../lib/modules/storage/offline_folders.ex#L392) passes the checked rows to the viewer. The [interleaving test](../../../test/integration/storage/offline_folders_test.exs#L320) preserved the online addition and applied the offline edit. Concurrent changes to the same shape still use the last save. |
| Release notes | The [changelog](../../../CHANGELOG.md#added) now warns 3.12 users to sync before upgrading and describes the page limit, CORS and drawing conflicts. Account isolation and readiness still need the qualifications above. |

### Independent checks at `54a6d052b`

- `mix precommit` passed, including all 1,672 JavaScript tests.
  `mix prerelease` passed all seven release checks and removed the tarball.
  ExDoc still warns about filtered references.
- With PostgreSQL, 476 tests passed across the 25 Elixir test files changed
  since `d1605ad4d` (`--seed 608469 --max-cases 6`). All eight tests in
  `ListPaginationTest` also passed separately. I did not repeat the full
  suite or establish the cause of the session pagination failure in [Claude's run](CLAUDE_REVIEW.md).
- Headless Chromium 159 ran the generated worker and shipped scripts
  against temporary localhost fixtures with synthetic accounts. The edit
  responses came from a separate PostgreSQL-backed controller test.
  I did not run a full host application. Only this review document changed.

## Verification of `7b31f3448` on 2026-12-20

**Hold 3.13.0.** I reviewed the fix and [Claude's follow-up](CLAUDE_REVIEW.md)
at `467f0ae2a`. The regression tests passed, but Chromium reproduced
four cases the fixes miss. The most serious is a cached host page that
opens under a different account. This section supersedes the earlier verdicts.

| Original finding | Result on the revised code |
|---|---|
| 1. Account isolation | **Partial.** First offline reload and account switching worked under the kit prefix. Host pages outside it still crossed accounts. Drawing keys and thumbnail caches now include the person. |
| 2. Lost drawings | **Fixed for two offline saves.** The stale PUT returns 409 and the client retries the merge. The online viewer still writes without the same lock. |
| 3. File versions | **Partial.** An older cached fallback is refused during download. A network redirect can still put the wrong bytes under a version. |
| 4. Download readiness | **Partial.** Missing views and failed worker replies prevent success. Required scripts on a separate origin are silently omitted. |
| 5. Hidden libraries | **Fixed.** The four offline operations now use the Media listing rule. PostgreSQL coverage includes all four listing choices. |
| 6. Slow navigation | **Fixed.** Chromium waited for an uncached page that answered after 6.25 seconds. |
| 7. Pagination | **Partial.** Page two opened offline. Page 201 was omitted from a pack marked complete. |
| 8. Host guidance | **Original corrections made.** The role and UUID examples, feature notes and guide were updated. The release notes still need the limits below. |

### BUG - HIGH — The account check stops at the kit prefix

With the kit mounted at `/kit`, account A saved three pages through Etcher.
An online navigation to `/kit/home` identified account B. With the network
off, Chromium refused A's `/kit/board` as expected. It served A's HTML with
HTTP 200 at both `/host/board` (stamped with A's `x-pk-user`) and
`/host/unstamped` (no identity header). Each navigation ran in a fresh tab
of the same browser context.

The worker has scope `/`. Its [navigation listener](../../../priv/static/assets/phoenix_kit_offline_sw.js#L298)
returns early outside the kit prefix, leaving Etcher's own listener to
serve its shared cache without [the identity check](../../../priv/static/assets/phoenix_kit_offline_sw.js#L169).
Adding the header alone cannot fix this. Enforce ownership wherever the
combined worker serves saved HTML, including host routes. Leave ordinary
uncached host requests alone. Test both header cases across a switch.

### BUG - HIGH — A version redirect stores the wrong image

The [file controller](../../../lib/phoenix_kit_web/controllers/file_controller.ex#L190)
redirects a stale version URL to the current one. I modeled that response
on localhost. The manifest requested A, the server redirected to B and
the browser followed it. [The downloader](../../../priv/static/assets/phoenix_kit.js#L12627)
reported success and cached B's body with `x-pk-v: A`. The new check
only compares a version when the response includes `x-pk-v`. Ordinary
network responses can omit it.

For `x-pk-download` requests, have the file controller refuse a stale
version so the caller can refresh the manifest. Also reject an unexpected
version on a redirect and test a change between manifest and file fetch.
Preserve legitimate storage redirects for the requested version.

### BUG - HIGH — A separate asset origin leaves a ready folder unusable

I set `window.PHOENIX_KIT_LIB_BASE` to a second localhost origin and
served the viewer libraries and admin bundle there with HTTP caching
disabled. Media reported success and
`complete: true`. The shell cache contained just the page and public
bundle. On an offline reload the HTML opened, but neither the admin bundle
nor `PhoenixKitOfflinePage` loaded. With the same assets on the page's
origin, all six entries were cached and the offline controls loaded.

[`pageFiles()`](../../../priv/static/assets/phoenix_kit.js#L12510) and
[`keepShell()`](../../../priv/static/assets/phoenix_kit_offline_sw.js#L341)
drop other origins before counting failures. [Media accepts](../../../priv/static/assets/phoenix_kit_admin.js#L12097)
the resulting zero failures. Verify every required asset against the
worker's receipt or report the folder as incomplete when the asset
configuration cannot support an offline reload.

### BUG - MEDIUM — The last page is silently capped at 200

The [folder downloader](../../../priv/static/assets/phoenix_kit_admin.js#L12044)
uses `Math.min(lastPage, 200)`. In Chromium a listing advertising 201 pages
produced 200 saved views and `complete: true`. Selecting page 201 offline
left page one open. A two-page control opened page two and updated the URL.
The photo limit does not bound listing pages because page size varies and
other file types can occupy the listing. Download every advertised page or
refuse an over-limit folder before marking it ready.

### Remaining write and upgrade risks

- The [offline transaction](../../../lib/modules/storage/offline_folders.ex#L373)
  checks the revision under an advisory lock. The
  [viewer reloads the rows](../../../lib/phoenix_kit_web/components/media_canvas_viewer.ex#L1914)
  before replacing the list. An online save can commit between those reads,
  so the offline save can still delete a newly added shape. This is the
  mixed-writer race Claude disclosed. I verified the code paths by inspection.
  Use the same concurrency rule for both writers and test that interleaving.
- The [changelog](../../../CHANGELOG.md#added) promises complete downloads,
  account isolation and no overwrites. Qualify those claims until the above
  cases pass. Include the [3.12 upgrade warning](../../guides/2026-12-11-offline-foundation.md#the-page-offline)
  in the shipped notes. Older drawings have no recorded owner and will
  never sync through the new keys. Users should sync pending work before
  upgrading because logout deletes those copies.

### Independent checks at `467f0ae2a`

- `mix prerelease` passed all seven release checks and removed the tarball.
  ExDoc still warns about hidden and filtered references.
- Compilation with warnings as errors and `mix test.compile` passed.
- All 464 tests in the 24 Elixir test files changed since `d1605ad4d` passed
  with PostgreSQL and `--seed 608469 --max-cases 6`. All 1,662 JavaScript tests
  passed. The full 19,601-test run is Claude's result.
- Headless Chromium 159 ran the worker generated by `PhoenixKit.Offline.worker_script/0`
  and the shipped bundles against temporary localhost fixtures. These used
  synthetic accounts, HTML and file responses. I did not run a full host
  application or test a Bluetooth device. Only this review document changed.

## Follow-up on 2026-12-20 at `d3fdc9dd7`

**Hold 3.13.0.** Offline Media can show a previous account's page, lose
acknowledged edits and mark stale or incomplete downloads ready. Offline
mode defaults to off, but sites that already enabled offline annotations
in config pick up the new worker on upgrade. The findings below are open.

I reviewed `d1605ad4d..d3fdc9dd7`, starting at the last package check so
the Console changes in `0c91a89d5` are included. The range also covers the
API switches and organization search, offline mode and Media (#1109),
module sign-in methods (#1110), storage, geolocation, dashboard navigation
and recorder changes (#1111), the post-merge fixes and the usage rules.
V176 only changed a documentation link. The manifest hash was updated
and the schema still ends at V241.

### BUG - HIGH — Offline copies and pending edits can follow the wrong account

The [worker](../../../priv/static/assets/phoenix_kit_offline_sw.js#L146)
checks that *someone* is signed in, then looks up the URL in the shared
`etcher-offline-v1` cache. In the worker harness, A kept a page through
Etcher, a network navigation identified B, and an offline navigation to
that URL returned A's HTML with A's `x-pk-user`. Switching accounts does
not log out. The opposite failure occurs on first registration. Etcher
reported one page kept and zero failures, but the first offline reload
failed because the worker had never observed a navigation to learn A's
identity.

The [sync loop](../../../priv/static/assets/phoenix_kit_admin.js#L12716)
selects pending `file:<uuid>` keys across the device without an owner check.
The page harness sent a GET and PUT for a drawing outside the current pack.
If B can also edit that file, A's changes can be submitted as B. The server
checks B's permission but receives no identity for the author of the
offline work.

Bind Etcher's kept pages, pending drawings and thumbnails to the account
that saved them. Learn that identity from the network response on the first
keep, reject mismatched copies and check the owner again on sync. Test a
first offline reload and a switch between two accounts that share a file.

### BUG - HIGH — Two successful saves can lose a drawing

I simulated two devices reading the same empty drawing and each adding a
different rectangle. Both calls to `OfflineFolders.save_shapes/3` returned `:ok`.
PostgreSQL held only the second rectangle. The client merges against its GET, but
[`save_shapes/3`](../../../lib/phoenix_kit_web/components/media_canvas_viewer.ex#L1903)
reloads the rows at PUT time. [`sync_annotations/3`](../../../lib/phoenix_kit_web/components/media_canvas_viewer.ex#L1551)
then deletes every current row absent from the submitted list, including
additions the device never saw.

Return a revision with the GET and compare it atomically with the write.
On a conflict, keep the local changes pending and repeat the merge. Cover
an intervening addition, edit and new comment thread.

### BUG - HIGH — An interrupted refresh can label old bytes as the new version

I connected the pack downloader to the worker harness, cached version A,
then took the network offline after obtaining a manifest for B.
[`file()`](../../../priv/static/assets/phoenix_kit_offline_sw.js#L201)
returned A as a fallback. [`fetchFile()`](../../../priv/static/assets/phoenix_kit.js#L12621)
wrote those bytes with `x-pk-v: B` from the manifest. The refresh reported
success and the next attempt fetched zero files. A viewer can now draw on
the wrong revision even after reconnecting.

Require the requested version for a download. Keep the older fallback for
display only, and leave the refresh pending until the correct bytes arrive.

### BUG - HIGH — Media reports success without a usable offline page

[`MediaOffline.views`](../../../priv/static/assets/phoenix_kit_admin.js#L11995)
silently skips failed requests and missing viewer or folder elements.
[`download`](../../../priv/static/assets/phoenix_kit_admin.js#L12045)
reports success as soon as the files are stored, without waiting for
`keepPage`. With both view requests failing and no worker available, the
hook returned success. The pack had `complete: true`, one image and no
viewer or folder HTML.

Check that every requested view is present and wait for the worker to
confirm the page and required assets. Keep incomplete packs retryable and
withhold the ready badge until those checks pass.

### BUG - MEDIUM — Offline Media ignores a module's library listing choice

In PostgreSQL, a hidden system library with the default `:none` listing
returned false from `Libraries.listed_for?/2` for an Admin. Offline summary,
the manifest with one picture and the shapes read all succeeded for that
same scope. [`may_open_library?/2`](../../../lib/modules/storage/offline_folders.ex#L201)
checks the Media permission and trash status but skips the
[listing rule](../../../lib/modules/storage/libraries.ex#L302).
This is a mismatch with what Media offers. The Admin already has direct
file access. Apply the listing rule before the viewer filter and cover
`:none`, `:admins`, `:uploaders` and `:own_only` on both paths.

### BUG - MEDIUM — An uncached navigation still fails after six seconds

`f7120547d` fixed a cold worker cutting off long-poll requests.
[`navigation()`](../../../priv/static/assets/phoenix_kit_offline_sw.js#L181)
still applies the deadline to every navigation under the kit prefix.
An uncached page taking 6.2 seconds failed at six seconds in the harness.
With a root prefix this includes host pages. If there is no usable cached
response, keep waiting for the original request.

### BUG - MEDIUM — A downloaded folder has only one browsable page

[`folderPage()`](../../../priv/static/assets/phoenix_kit_admin.js#L12020)
drops `page` and keeps one listing per folder. Offline clicks reject the
pagination bar's `set_page` event and [Next and Previous](../../../priv/static/assets/phoenix_kit_admin.js#L12519)
use only cards in the DOM. With 26 downloaded pictures and 25 cards, the
page harness showed “Needs a connection” for page two. Pressing the right
arrow on picture 25 left picture 25 open.

Keep all listing pages or build navigation from the downloaded items.

### IMPROVEMENT - MEDIUM — Correct the host guidance before release

- [Usage rules](../../../usage-rules.md#role-management) recommend
  `assign_role/3` and passing `actor:`. The third argument is the user
  credited with the change. Show `Roles.assign_role(user, name, admin, actor: admin)`
  so [the role check](../../../lib/phoenix_kit/users/roles.ex#L102) runs.
  The database examples also still refer to `user_id` and a default
  foreign key to `id`. The current tables use `user_uuid` and `uuid`.
- The [3.13.0 notes](../../../CHANGELOG.md) cover the switch but omit the
  folder download and logout behavior, the new Etcher minimum of 0.33.0,
  `sign_in_methods/0` and the change to HTTPS geolocation providers.
  The [offline guide](../../guides/2026-12-11-offline-foundation.md)
  still opens by saying nothing uses the feature.

### Follow-up verification

| Check | Result |
|---|---|
| Full PostgreSQL suite, `PGPOOL=20 mix test --max-cases 8 --seed 608469` | 102 doctests, 19,595 tests, zero failures, 34 skipped and one excluded because the role lacks `CREATEROLE`. The four earlier timeouts did not recur. |
| Changed Elixir test files | All 458 tests in 24 files passed serially with seed `608469`. |
| `mix precommit` | Passed, including all 1,639 JavaScript tests. |
| Translation catalogues | All 50 new singular messages had nonempty translations and matching placeholders in each of the nine translated locales. |
| `mix prerelease` | Passed on clean `d3fdc9dd7` after the draft triggered the first run's clean-tree check. All seven release checks passed, including the 107-file chain and package contents. ExDoc still warns about hidden and filtered references. The task removed the tarball. |

I ran the additional PostgreSQL cases and Node harness checks from temporary
files outside the repository. The JavaScript checks used the repository's
simulated browser and worker environments. I did not run a real browser
or Bluetooth device. This follow-up changes the review document only.

## Original review on 2026-12-20

The review began at `5197f345e` and covered changes
since `v3.12.0`. The final package check ran at `d1605ad4d`. The later Console
changes in `0c91a89d5` are covered in [Gemini's review](GEMINI_REVIEW.md).

### Verdict

All seven release checks passed on the reviewed revision. The full PostgreSQL
run had four timeouts. All four passed on a serial rerun with the original
seed. The parallel run remains a reliability concern.

The review covered the Console agent and CLI rename, V240 and V241,
organization relationships, the API and MCP switches, the Modules page,
the permissions matrix, OAuth sign-in, translations and Hex packaging.

### Findings fixed in `051e24cf4`

#### BUG - HIGH — Console sharing could resume before the console released a hold

A failed heartbeat replaced a fork or quarantine verdict with `error`.
Pausing locally could also overwrite the verdict. The next check-in could
then include shared data. A socket running on another node could renew its
lease because the disconnect message only reached the local node.

The agent now preserves the hold during failures and pause/resume. Live
lease acquisition, renewal, reconnects and data collection all check the
stored verdict. The first acknowledged heartbeat clears the hold.

#### BUG - MEDIUM — Stale Console actions could change a newer link state

An old confirmation could reactivate a paused link. An old pause or resume
could override a revocation. A settings update could raise after another
administrator forgot the link. State changes now check the stored status
and last reply in the update, and a missing row returns `{:error, :gone}`.

Five regression tests in `test/integration/console_agent_test.exs` cover
these cases, including a late failure and a lease held by another node.

#### IMPROVEMENT - HIGH — The nginx examples left a forwarded header unchecked

PhoenixKit gives a trusted proxy's `X-Forwarded-Host` precedence over `Host`.
The original examples set only `Host` and the forwarded scheme for OAuth.
The README and [OAuth guide](../../../guides/oauth-and-magic-link-setup.md#reverse-proxy-configuration)
now set `proxy_set_header X-Forwarded-Host $host;` and advise accepting only
the site's public hostnames. Existing deployments need to update nginx
themselves. The examples were checked in generated HTML, without a live
nginx deployment.

#### IMPROVEMENT - MEDIUM — Console translations were present but empty

The Gettext extraction check passed with 82 blank Console messages in each
of nine translated locales. Filled all 738 entries and checked placeholders
for all 161 new singular messages in each locale. Added
`test/phoenix_kit_web/live/settings/console_translations_test.exs` to check
the Console page against the template and every translated catalogue.

### Release documentation

The release notes now cover Console enrollment, the deprecated
`PhoenixKit.Console` delegates, the migration steps and OAuth upgrade behavior.
Commit `d1605ad4d` fixed broken HexDocs references, including the changelog
link, callback links and references to removed functions. ExDoc still warns
about references to hidden functions and filtered modules.

### Verification

| Check | Result |
|---|---|
| Full PostgreSQL run, seed `608469`, eight cases | 102 doctests, 19,453 tests, four failures, 34 skipped, one excluded because the role lacked `CREATEROLE` |
| `mix test --failed --max-cases 1 --seed 608469` | All four passed. Two queries had timed out and two tests had timed out loading modules. |
| Focused reruns | 224 tests passed in isolation. A later 143-test run passed, including OAuth, Console, translations, V240, V241 and named-schema migrations. |
| `mix precommit` | Passed, including 1,568 JavaScript tests |
| `mix prerelease` | Passed production compilation, quality checks, audits, docs and local Hex build. All seven release checks passed, including the 107-file migration chain and package contents. The task removed the tarball. |
