# PR #1114 — Fix focus rings cut off inside modals

**Author:** mdon · **State:** merged at `2e1de0205` · **Reviewed:** 2026-12-22 by Mistral Vibe
(at HEAD)

**Verdict:** the fix is in place where it is needed (both `modal.ex` and
`resizable_modal.ex`; `<.confirm_modal>` is built on `<.modal>`), the content box size is
unchanged (no new horizontal scrollbar, no child moves), and no other in-core overflow
case regressed that reading the code could show. One nitpick inherent to the technique,
recorded not fixed.

## Finding (recorded, not fixed)

### NITPICK — the clip boundary moved 4 px outward on all four sides
- **Where:** `lib/phoenix_kit_web/components/core/modal.ex`,
  `lib/phoenix_kit_web/components/core/resizable_modal.ex`
  (`class="flex-1 min-h-0 overflow-y-auto overscroll-contain p-1 -m-1"`)
- `p-1 -m-1` correctly keeps the content box (and every child) exactly where it was
  while growing the scroll container's clip region by 4 px per side — that is what gives
  edge focus rings room. The side effect: partially scrolled rows are now cut 4 px
  *outside* the content box, so a half-scrolled row peeks as a 4 px sliver into the
  title's `mb-4` gap, the actions row's `mt-4` gap, and the box's padding. Cosmetic, but
  it applies to **every** titled modal in core, not only the sticky-header case the
  earlier review measured. Also already noted: with `max_height` set, border-box sizing
  makes the 8 px padding count against the limit (the content area is 8 px shorter).
- **Why not changed:** the 4 px sliver is the price of the technique; removing it means
  giving the rings room another way (a wrapper with its own padding), a visual-design
  decision for the owner.
