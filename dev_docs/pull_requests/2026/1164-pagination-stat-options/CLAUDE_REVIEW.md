# PR #1164: Add cursor paging, has-more load_more, plain stat cards, and search/tabs/badge options

**Author:** mdon
**Reviewer:** Claude
**Date:** 2026-12-30
**Reviewed at:** 9d84759a4, merged onto `main` at 070e06394 together with #1161, #1162 and #1163
**Verdict:** merged, no code change needed

No bugs found.

## Checked

- **Existing callers:** `stat_card` without `color` is still info; `load_more` with `total` shows and hides as before; `status_badge` and `search_toolbar` without the new options keep their markup.
- **Name clashes:** no `phoenix_kit_*` package defines `cursor_pager`, which `use PhoenixKitWeb` now imports. Host applications were not searched.
- **`load_more` with `has_more`:** the hook and the button follow the same value, so the scroll stops when the button goes.
- **The ✕ of a clearable search** sends the field's name as given. It shows only for text the server already has, so it cannot run ahead of a debounced change.

## NITPICK, not changed

- A `Decimal` given as `delta` shows nothing: only integers and floats are drawn, as the attribute says.
- `format_delta/2` writes a decimal point in every language. `Number.separators/1` (#1161) could give the page's mark; the numbers next to it are not localized either, so it is one change for all of them.

## IMPROVEMENT - MEDIUM: the guide did not mention the new paging (fixed)

Added `has_more` and `<.cursor_pager>` to `core-components.md`.

## Verification

The four PRs and the review fixes together:

- Full suite in five parts: 20 667 tests, 3 failures, on a machine under heavy load. Two were 60 s timeouts (`ComponentAssignsTest`, `FileHashTest`), one a page not updated in time (`StorageHistoryTest`). None is in code these PRs touch, and all three files pass when run again (32 tests).
- `mix precommit` passes; `node --test` 1778 tests, run again on the final bundle.
- `generate_module_manifest.exs --check` passes. No translation is fuzzy or missing.
- Not checked in a real browser.
