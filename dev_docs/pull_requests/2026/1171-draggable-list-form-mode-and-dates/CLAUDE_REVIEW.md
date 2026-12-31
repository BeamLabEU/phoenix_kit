# PR #1171: Add draggable_list form mode, keyboard moves and touch delay; in-date month names and translated AM/PM

- **Author:** Max (mdon)
- **Reviewed:** 2026-12-31, head `d8eb2ccd5`
- **Verdict:** good; gettext references refreshed, no code changes.

## Checked

- **Existing lists.** The payload, scope and `from*` keys and the LiveComponent target
  of a drop are as before; the two lists in core use none of the new options.
- **Form mode.** The input is the item's own direct child, so a nested list's input is
  not touched; an item moved between lists takes or drops its input.
- **Keyboard.** Keys pressed inside an item's own fields are left alone. After a move the
  server renders the order the page already shows, so the focus stays.
- **Dates.** `format_date/2` with `"F j, Y"` has the month before the day and keeps the
  standalone name, which is what the date field of #1161 reads back. `format_time/2`
  stays English for the same reason.
- The month names in ru, uk, pl, et, es and zh.

## Findings

### IMPROVEMENT - MEDIUM: keyboard items have no accessible name or role (not fixed)

With `keyboard` each item is a Tab stop, but a screen reader hears only its content, not
that it can be moved, and a move is not announced. It needs translated text and a live
region, so it is better done as a change of its own.

### NITPICK: catalog line references were stale (fixed)

Refreshed with `mix gettext.extract --merge`. No fuzzy entries.

## Runs

With the eight PRs of this batch (#1155, #1165 to #1171) merged together:

- Full suite in five parts: 20,763 tests. Two sitemap tests failed because parts
  running side by side write to one folder; their files pass on their own.
- `mix precommit`: passed, 1789 JavaScript tests included.
- Not checked: a real browser.
