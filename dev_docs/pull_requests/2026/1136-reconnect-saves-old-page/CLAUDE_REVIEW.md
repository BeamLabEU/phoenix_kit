# PR #1136: Fix a reconnect saving what an old page still shows

- **Author:** timujinne
- **Reviewed at:** `0fa09ef96`, 2026-12-28, based on current `main` (`bc1619835`)
- **Verdict:** good to merge, no blocking finding. One small addition made in review.

## What was checked

- **The cause is real.** LiveView 1.2.18 collects every form with an id and `phx-change` when the socket drops and
  replays its change event on rejoin, unless `phx-auto-recover="ignore"` (`getFormsForRecovery`, `pushFormRecovery`).
- **`SiteBot.select/2` and `deselect/2`** decide from the row under `FOR UPDATE`, not the cache. "Not the chosen bot"
  writes nothing. History, cache and broadcast still run after the commit.
- **`SiteBot.clear/1`** has no caller left in `lib/`; it stays as public API.
- **The missing default integration** kept in the select cannot be saved again: the event accepts only "None" or a
  connection the page lists.
- **The other `phx-change` forms in core.** Most only hold a draft or a filter. The library dialogs ("Renditions",
  member roles) do save at once, but the open dialog lives in the component's state and is gone after a reconnect, so
  the form has nothing to be recovered into.

## Findings

### NITPICK: two sitemap forms were missed (fixed)

`sitemap-style-form` and `sitemap-interval-form` on Settings -> Sitemap have the same shape. Core's page is read-only
since the move to `phoenix_kit_seo` and its events are refused, so nothing is overwritten, but a reconnect answers with
the "The sitemap has moved" error although nobody touched the page. Both now carry `phx-auto-recover="ignore"`, with a
test in `test/integration/sitemap/seo_step_aside_test.exs`.

### Follow-up outside this repository: `phoenix_kit_seo` (BUG - MEDIUM, not fixed here)

The same two forms in `lib/phoenix_kit_seo/sitemap/web/settings.html.heex` are live there. An old page that reconnects
saves its old style and interval over newer ones. The same attribute fixes it.

## Tests

- Full suite in four parts, each on its own database: 20,207 tests and 104 doctests, 3 failures, all in one part.
  None is caused by the PR, and all three files pass when run again:
  - my new sitemap test did not switch the sitemap on first (corrected);
  - `ComponentAssignsTest` passed its 60 s limit while credo and dialyzer ran beside it;
  - `StreamingSourceTest` lost its file; the likely cause is that all parts write sitemap files to the same `priv`
    directory.
- The site bot tests, the two-session race test included, passed three times in a row.
- Compile with warnings as errors, format, credo and dialyzer pass.
- Not done: a reconnect in a real browser on the settings pages. The tests assert the attribute.
