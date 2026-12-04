# PR #1085 — Add resizing to the media viewer window by its edges and corners

**Author:** timujinne · **State:** merged at `c1bd9d5a1`, review fixes at `de974cc75` · **Re-reviewed:** 2026-12-03 at `de974cc75` by Mistral Vibe (second pass)

**Verdict:** all fixes of the first pass (`GEMINI_REVIEW.md`) are present at HEAD — corrupt-JSON
guard in `PK_RESIZABLE.read/apply`, `prevSize` no-op restore, the `"pk:media-viewer"`
namespaced size key, the 6 px grip clearance on the sidebar/PDF iframe, the `_lastSize`
refit on same-orientation window resize, the `[data-viewer-pane]` board guard, apply-after-
reveal in `InstantViewer`, the `matchMedia` fallback. This pass fixed one real API gap and
one timer leak; one reported item was considered and deliberately left.

## Findings

### 1. IMPROVEMENT - MEDIUM — `<.resizable_modal>` could not forward the hook's box attributes
- **Where:** `lib/phoenix_kit_web/components/core/resizable_modal.ex`
- **Problem:** `{@rest}` lands on the `<dialog>`, but `PkResizable` reads `data-min-viewport`,
  `data-portrait`, `data-important` and `data-swallow-drag-click` from the **box**. A host
  passing them to the component got them on the dialog where the hook never looks — the
  attributes `resize_grips`' own doc tells callers to pair silently no-opped.
- **Fix applied:** the component now takes `min_viewport`, `portrait_top`, `important`,
  `swallow_drag_click` and `grip_breakpoint` as named attributes rendered on the box
  (`data-portrait="top"` only when `portrait_top`), and passes `breakpoint` /
  `portrait_top_anchored` to its `<.resize_grips />`. Rest attributes stay on the dialog.
  Moduledoc says so. Two render tests added in `resizable_modal_test.exs`.

### 2. NITPICK — `InstantViewer.destroyed()` left the `_closeGrace` timer running
- **Where:** `priv/static/assets/phoenix_kit_admin.js` (`InstantViewer.destroyed`)
- **Problem:** `_timer` and `_pillTimer` were cleared, but a 400 ms `_closeGrace` armed by a
  mid-step close was not — `self._hide` could fire on a detached element.
- **Fix applied:** `destroyed()` now clears `_closeGrace` too; test added in
  `test/js/instant_viewer.test.cjs` (harness `clearTimeout` now records cleared ids).

### 3. NITPICK (considered, not changed) — the `[[data-size-key]_&]` margin variants match any ancestor
- **Where:** `media_canvas_viewer.html.heex`, `browser.html.heex`
- The 6 px grip-clearance margins key off any ancestor carrying `data-size-key`. The only
  ancestors of the viewer sidebar/iframe are the viewer's own box, so the theoretical
  collision (another resizable modal wrapping the lightbox) does not occur in the shipped
  markup, and the standalone lightbox box carries no `data-size-key` at all — it correctly
  gets no margin. Scoping the variant to `'pk:media-viewer'` would add churn for no reachable
  gain; left as is. The fact that the standalone lightbox is not resizable (it never reads
  the kept `pk:resizable:pk:media-viewer` size) is a design property, not a bug.

## Checked, fine

- Hook registry three-way agreement verified programmatically: `ADMIN_HOOKS` in
  `phoenix_kit.js` == `window.PhoenixKitAdminHooks.*` keys in `phoenix_kit_admin.js` == the
  `ADMIN` list in `test/js/admin_split.test.cjs`.
- `PkResizable` drag math re-derived (centred box 2× travel, portrait bottom-edge-only,
  per-axis threshold latch, bounded-before-write, orientation-swapped storage keys,
  corrupt/empty/non-finite JSON → `null`, swallow-click lifecycle, `destroyed()` cleanup) —
  all correct, 40+ targeted tests green.
- CSP: no inline handlers/scripts added; the one `<style>` carries the nonce;
  `csp_inline_tags_test` and `declared_handlers.test.cjs` pass.
- Tests at HEAD: `pk_resizable`, `resizable_size`, `instant_viewer` (40), `viewer_pane_fit`,
  `admin_split` all pass; `resizable_modal_test` 15, `media_browser_viewer_resize_test`,
  `viewer_split_orientation_test` pass; full `test/js` 1363/1363.
