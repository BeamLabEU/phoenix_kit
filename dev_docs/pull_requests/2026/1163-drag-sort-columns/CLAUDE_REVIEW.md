# PR #1163: Add drag handle, sortable scope/group/empty, string sort fields and a column filter toggle

**Author:** mdon
**Reviewer:** Claude
**Date:** 2026-12-30
**Reviewed at:** 1a6d512d4, merged onto `main` at 070e06394 together with #1161, #1162 and #1164
**Verdict:** merged, no code change needed

No bugs found.

## Checked

- **Name clashes:** `use PhoenixKitWeb` imports these component modules whole, so a new public function breaks a module that defines the same one. No `phoenix_kit_*` package defines `drag_handle/1`. Dashboards has a private `scope_attrs/2`; the new one is `scope_attrs/1`, so they do not collide. Host applications were not searched.
- **Column filters:** an id from the browser counts only when it is a `filterable` column; the write is a field of the user's own `ViewPrefs` row. Without `filters:` the event does nothing.
- **Sort headers:** an atom and a string match by text, and `nil` matches nothing.
- **The empty list:** `.sortable-ignore` is outside the hook's item selector, so it is not counted or dragged.

## IMPROVEMENT - MEDIUM: the guide did not mention the new options (fixed)

Added to `core-components.md`: `<.drag_handle>`, `scope` / `group`, and the column filter toggle.

## Merge notes

Conflicts with #1161 and #1164: the catalogs (both sides' entries kept, then `mix gettext.extract --merge`), and in `table_default.ex` and its test two additions at the same place, both kept.

## Verification

See #1164's review.
