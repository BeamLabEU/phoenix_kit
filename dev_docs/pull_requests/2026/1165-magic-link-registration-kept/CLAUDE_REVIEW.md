# PR #1165: Fix saving the authorization settings switching magic-link registration off

- **Author:** Tim (timujinne)
- **Reviewed:** 2026-12-31, head `22f28902c`
- **Verdict:** correct, no changes.

## Checked

- **The locked box submits the stored value.** While registration is closed the
  hidden fallback is the stored `"true"` or `"false"`; a `disabled` box sends
  nothing itself, and Space cannot toggle it.
- **Opening and closing registration in the same form** before saving: the page's
  settings follow the form, so the box unlocks with the stored value, and a box
  unticked before closing registration stays off.
- The corrected example in `Core.Checkbox`: the old `!x == "true"` was never true.

## Findings

None.

## Runs

With the eight PRs of this batch (#1155, #1165 to #1171) merged together:

- Full suite in five parts: 20,763 tests. Two sitemap tests failed because parts
  running side by side write to one folder; their files pass on their own.
- `mix precommit`: passed, 1789 JavaScript tests included.
- Not checked: a real browser.
