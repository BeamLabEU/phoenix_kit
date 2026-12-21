# PR #1114 — Fix focus rings cut off inside modals

**Author:** mdon · **State:** open (head `8071a324b`) · **Reviewed:** 2026-12-21 against main `632dcb0b1`

**Verdict:** safe to merge. One nitpick, in another package.

## Checked, fine

- **The layout does not move.** Measured in Chromium on a reduced copy of the modal's flex layout,
  before and after: the field keeps its position and width (24, 24, 352px), the actions row stays at
  the same height, and neither the box nor the body gains a scrollbar.
- **The top ring is covered too.** The first field of a modal without a title was cropped at the top
  as well as the sides; `p-1` on all four sides gives it room.
- **Both components that need it have it.** `<.confirm_modal>` is built on `<.modal>`. The media
  selector's scrolling body has its own `px-3 py-3`.
- **With `max_height` set**, the 8px of padding counts towards the limit, so a full body shows 8px
  less content. Not noticeable.

## Findings

### 1. NITPICK — a `sticky top-0` header inside a modal now rests 4px lower

Chromium keeps a sticky element inside the scroller's padding, so scrolled content shows in a 4px
strip above it (measured: gap 0 before, 4px after). A search of the workspace's packages found one
place, the "Choose a supplier" bar in `phoenix_kit_warehouse`'s
`web/components/supplier_order_preview.ex:120`. `-top-1` there closes the gap. It belongs in that
package and does not hold up this PR.

## Verification

Tested together with #1112 and #1113, merged onto main in a scratch worktree: compile with warnings
as errors, format and `credo --strict` clean; 1,630 tests and 1 doctest that touch modals, Leaf, the
viewer libraries or CSP, 0 failures. The focus ring itself was not re-checked with daisyUI's CSS;
the PR reports that check. Dialyzer and the full suite were not run.
