# PR #1084 — Add the admin lists' footer and a screen-fitting page size to the media browser

**Author:** timujinne · **State:** merged at `d075ff7ed`, review fixes at `de974cc75` · **Re-reviewed:** 2026-12-03 at `de974cc75` by Mistral Vibe (second pass)

**Verdict:** all nine findings of the first pass (`GEMINI_REVIEW.md`) are fixed at HEAD — I
re-verified each in code and by test, not just by diff: `replace: true` threading
(`media_browser.ex` `list_page/3` → `notify_viewer_nav/2` → `embed.ex:207`), the
`auto_anchor_index/2` + `refresh_viewer_siblings/1` pair, the inline
`load_clamped_nav_files/8` clamp with the empty-folder arm and the URL rewrite, the
`pngettext("of a total", ...)` footer, `library_uuid` in `folder_key/1`, the
`tileHeight > 0` guard in `gridSize()`, the `picker: true` early clause, and
`put_page/3`'s per-page guard. One new nitpick fixed in this pass; one reported
finding turned out to be already correct.

## Findings

### 1. NITPICK — rows-mode `PageSizeAutoFit.measure()` ignored page scroll
- **Where:** `priv/static/assets/phoenix_kit.js` (`PageSizeAutoFit.measure`, the non-`grid` branch)
- **Problem:** `available = window.innerHeight - table.getBoundingClientRect().top - reserve`
  goes *larger* when the window is scrolled past the table's top (a negative `top`), so a
  resize or reconnect measured while scrolled picked a page size that needs scrolling.
  Pre-existing for admin lists, but the same hook now drives the media list view.
- **Fix applied:** the table's top is now measured in its scroll area's content space when
  it scrolls inside one (`scrollBox(table)`, same arithmetic as `gridSize()`), else clamped
  at the viewport's top edge (`Math.max(0, rect.top)`); the height is the box's
  `min(clientHeight, innerHeight)` when there is a box. Three new tests in
  `test/js/fit_page_size.test.cjs` (plain, scrolled-past, inside a scroll area).

### 2. NITPICK (reported, not changed — already correct) — `msgstr[0]` of the `"of a total"` plural
- **Where:** `priv/gettext/{de,es,et,fr}/LC_MESSAGES/default.po`, `msgctxt "of a total"`
- A second-pass reviewer suggested the singular forms ("Datei", "archivo", "fichier",
  "fail") were wrong for an "of N" phrase. They are not: n = 1 takes the singular in those
  languages ("von 1 Datei", "de 1 archivo", "sur 1 fichier", Estonian partitive "1 faili"),
  and the plural/genitive forms for the reachable n ≥ 2 are `msgstr[1]`/`msgstr[2]` and are
  correct (verified for all 10 locales against each locale's nplurals). No change made.

## Checked, fine

- Pagination math re-derived empirically (`page_entries/3` ends, `total_pages/2` floor,
  clamps for `?page=0/-3/"2abc"`, `?per_page=0/junk`, picker caps, `per_page` only beside
  `page > 1`).
- URL/history: Auto re-measures replace, manual picks push; `?page=N&per_page=M` translates
  by first item under both Auto-measured and hand-picked sizes; the viewer anchors across
  re-measures and `viewer_siblings` refreshes; the echo queue bounds at 20.
- Scope/permission paths: the new events carry no UUIDs, so the `viewer_uuid` boundary has
  nothing to refuse; every listing still goes through `lib_opts/1`; `fetch_viewable_file/2`
  gates the `file` URL param (uuid validity, not system-managed, scope, library,
  `viewer_can_see_file?/2`, type lock).
- JS lifecycle/CSP/i18n: `destroyed()` clears timer, window listener, ResizeObserver;
  footer-growth oscillation guarded; no inline script/style/handler added
  (`csp_inline_tags_test`, `declared_handlers.test.cjs` green); the selector form has a
  unique id; all new msgids present in `default.pot` + 10 locales with correct plural counts.
- Tests at HEAD: `fit_page_size` 24, `admin_split` 59, `declared_handlers` 18, full
  `test/js` 1363/1363; `pagination_ends` + `media_browser_page_size` 34 unit,
  `media_page_size` + `media_duplicate` + `media_browser_link` + picker-subtree
  integration green; `test/phoenix_kit_web/components/` 1938 + 14 doctests, 0 failures
  (one flake seen once in a seeded run, not reproduced in 4 re-runs).
