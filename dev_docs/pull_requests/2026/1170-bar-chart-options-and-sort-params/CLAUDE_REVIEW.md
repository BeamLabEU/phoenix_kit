# PR #1170: Add bar_chart readout, axis and keyboard options, and SortParams for sort headers

- **Author:** Max (mdon)
- **Reviewed:** 2026-12-31, head `d029918be`
- **Verdict:** good; one bug fixed on top.

## Checked

- Without the new options `bar_chart` renders its old template.
- The scale: whole values, fractions, zeros, tiny and very large values, mixed signs.
- `SortParams` never makes an atom from a param; a list or map sent as `sort_by`
  names no field and falls back to the default.

## Findings

### BUG - MEDIUM: a chart with no positive value got an empty step above zero (fixed)

`round_scale/4` forced the top of the scale to at least one step, which is needed when
every value is zero. For `[-3]` it drew a scale from -3 to 1, and for `[-10, -5]` up to 5,
so the bars were squeezed under an empty band. The extra step is now added only when
the scale would otherwise have no height. A test covers it.

### NITPICK: the example in the `SortParams` moduledoc drops other params (not fixed)

It patches to the sort params alone. A list that also has a search or a page in the URL
has to merge them.

## Runs

With the eight PRs of this batch (#1155, #1165 to #1171) merged together:

- Full suite in five parts: 20,763 tests. Two sitemap tests failed because parts
  running side by side write to one folder; their files pass on their own.
- `mix precommit`: passed, 1789 JavaScript tests included.
- Not checked: a real browser.
