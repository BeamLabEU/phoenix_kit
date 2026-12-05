# PR #1085 — Add resizing to the media viewer window by its edges and corners

**Author:** timujinne · **State:** merged at `c1bd9d5a1` · **Reviewed:** 2026-12-05 at `4762ffc15`, after the Gemini, Mistral and Codex rounds

**Verdict:** no new defect. I read the drag code as it stands after the three rounds, including
Codex's last change (`d31782e0c`: a drag starts only on an axis the grip can resize), and found
nothing to fix in the code. One documentation gap is closed (finding 1).

Run at this head: `node --test test/js/*.cjs` 1367 passed (`pk_resizable`, `resizable_size`,
`instant_viewer`, `viewer_pane_fit` among them); `test/phoenix_kit_web/components` with the
browser's integration tests on a scratch database: 2100 tests and 14 doctests, 0 failures.

## Findings

### 1. IMPROVEMENT - MEDIUM — the guide did not say where the hook's options go

- **Where:** `dev_docs/guides/2026-09-11-core-components.md`, "Resizable modal".
- **Problem:** the paragraph listed the attributes the component had before this PR. An author who
  wanted the viewer's behaviour in another dialog had to find `min_viewport`, `portrait_top`,
  `important`, `swallow_drag_click` and `grip_breakpoint` in the source, and to know that a
  `data-*` attribute passed to the component lands on the `<dialog>`, where the hook does not look.
- **Fix applied:** the paragraph names the five attributes and says that a box which is not the
  component carries the hook, the same `data-*` attributes and `<.resize_grips />` itself.

### 2. NITPICK (not changed) — a corner pulled along one axis fixes the other one too

- **Where:** `priv/static/assets/phoenix_kit.js`, `PkResizable._onMove`.
- In a landscape window a corner grip dragged only sideways also writes the height the box had,
  in pixels. The viewer's `90vh` then no longer follows a window that grows; a double click on a
  grip lets go of it. Hung from the top (portrait) an axis counts only once the pointer has
  travelled along it. The same rule would fit landscape corners, but nobody has asked for it and
  a corner is understood to hold both sides.

## Checked, fine

- **The size never leaves its bounds.** `bounded/2` clamps to the box's minimum and to the window
  less the margin before a write and on every window resize. A stored value that is not a finite
  positive number reads as nothing kept.
- **Two orientations, two sizes.** The storage key gets `:portrait` when the box hangs from its
  top, and a turn mid-drag drops the drag without writing.
- **A patch cannot take the size away.** The viewer's box ignores `style` and `data-pk-resized`
  in patches (`JS.ignore_attributes`); `<.resizable_modal>` puts them back in `updated()`.
- **The picture is fitted again after a resize**, and only a picture that was at its opening
  view. A board has no `[data-viewer-pane]` and is left where the person put it.
- **The stand-in opens at the kept size**, applied after it is shown, so the portrait margin
  resolves.
- **Nothing inline.** The grips are plain elements; no `<style>`, `<script>` or handler attribute
  was added.
