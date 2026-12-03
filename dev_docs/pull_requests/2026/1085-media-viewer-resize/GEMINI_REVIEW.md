# PR #1085 — Add resizing to the media viewer window by its edges and corners

**Author:** timujinne · **Branch:** `feat/media-viewer-resize` · **Reviewed:** 2026-12-03 at `b46267d90` (base `f183bba9a`)

**Verdict:** Clean opt-in architecture preserving `<.resizable_modal>` backwards compatibility; merged (resolving the `admin_split.test.cjs` size-budget conflict with #1084) and followed up with fixes for 7 medium bugs, 4 medium improvements, and polish items.

## Checked, fine

- **Backwards compatibility:** Existing `<.resizable_modal>` callers without the new opt-ins (`data-min-viewport`, `data-important`, `data-portrait`, `data-swallow-drag-click`) keep their exact previous behavior.
- **Portrait column layout:** Making `#mb-viewer-box` and the instant stand-in `lg:portrait:flex lg:portrait:flex-col` fixes details clipping inside `90vh` cleanly.
- **Grip stacking & breakpoints:** Viewer grips stay below chevrons (`z-10`) and top controls (`z-30`) at `z-[5]`, hidden below `lg`, with the `n` grip hidden in portrait and `ne`/`nw` showing `portrait:cursor-ew-resize`.

## Findings

### 1. BUG - MEDIUM — Same-orientation browser window resize cut off fitted images and broke subsequent refits
- **Where:** `priv/static/assets/phoenix_kit_admin.js` (`ViewerPaneFit._keepHome`)
- **Problem:** `onResize` bailed whenever `portrait() === wasPortrait`, so shrinking a window in the same orientation left a fitted Fresco image clipped and stuck at `isAtHome() === false`.
- **Fix applied:** Tracked `this._lastSize` (synced on `updated()` and `pk:resizable-change`) and refit on `window` `resize` whenever `[data-viewer-pane]` exists and either orientation flipped or `size !== this._lastSize`. Updated `viewer_pane_fit.test.cjs`.

### 2. BUG - MEDIUM — A board (`@board`) inside a `<.resizable_modal>` snapped back on modal resize
- **Where:** `priv/static/assets/phoenix_kit_admin.js` (`ViewerPaneFit._atHome`, `_keepHome`)
- **Problem:** `pk:resizable-start`/`change` had no `[data-viewer-pane]` check, so resizing a modal containing a board snapped a panned/zoomed-out board back.
- **Fix applied:** Guarded `_atHome()` directly on `this.el.querySelector("[data-viewer-pane]")` and looked up `closest('[phx-hook="PkResizable"]') || closest("[data-size-key]")`. Added JS test in `viewer_pane_fit.test.cjs`.

### 3. BUG - MEDIUM — No-op upward drag in portrait clobbered stored height
- **Where:** `priv/static/assets/phoenix_kit.js` (`PkResizable._onDown`, `_end`)
- **Problem:** Dragging the bottom edge up when `min-h-min` already held the box at its content minimum overwrote a smaller stored portrait height (or wrote `tall` when nothing moved on screen).
- **Fix applied:** Snapshotted `prevSize` on `pointerdown`; when `renderedH === Math.round(d.h)` restored `prevSize.h` and skipped `_write()` when the final bounded size was unchanged. Added JS tests in `pk_resizable.test.cjs`.

### 4. BUG - MEDIUM — `data-size-key="media-viewer"` collided with `<.resizable_modal id="media-viewer">`
- **Where:** `lib/phoenix_kit_web/components/media_browser/helpers.ex` (`viewer_box_sizing/0`)
- **Fix applied:** Namespaced the built-in viewer key to `"pk:media-viewer"` (`pk:resizable:pk:media-viewer`), updating `media_browser_viewer_resize_test.exs` and `resizable_size.test.cjs`.

### 5. BUG - MEDIUM — 6px east grip overlapped details sidebar and portrait PDF scrollbars
- **Where:** `lib/phoenix_kit_web/components/media_canvas_viewer.html.heex`, `lib/phoenix_kit_web/components/media_browser/browser.html.heex`
- **Fix applied:** Added `lg:[[data-size-key]_&]:mr-1.5` on `[data-viewer-sidebar]` and the stand-in `[data-pane="sidebar"]`, and `lg:portrait:[[data-size-key]_&]:pr-1.5` on the PDF `<iframe>`.

### 6. BUG - MEDIUM — Corrupt/empty stored JSON stamped `data-pk-resized="true"`
- **Where:** `priv/static/assets/phoenix_kit.js` (`PK_RESIZABLE.read`, `apply`)
- **Fix applied:** Made `read()` require finite positive numbers and return `null` when neither axis is valid, and guarded `apply()` on `size.w === undefined && size.h === undefined`. Extended `pk_resizable.test.cjs`.

### 7. BUG - MEDIUM — `InstantViewer._show()` applied kept size while stand-in was `display: none`
- **Where:** `priv/static/assets/phoenix_kit_admin.js` (`InstantViewer._show`)
- **Problem:** `PK_RESIZABLE.bounded()` reads `getComputedStyle(box).marginTop` in portrait (`4vh`), which may not resolve to pixels while hidden.
- **Fix applied:** Moved `resizable.apply(box, resizable.read(box))` right after `el.style.display = ""` and before `frame.getBoundingClientRect()`. Updated `instant_viewer.test.cjs`.

### 8. BUG - MEDIUM (Upstream / Fresco — documented, not changed here) — `isAtHome()` with out-of-bounds Etcher ink
- **Where:** `deps/fresco/priv/static/fresco.js` (`isAtHome`)
- **Limitation:** Fresco's `isAtHome()` checks `s <= sHome * 1.02` without checking pan or `s < sHome`, so when Etcher lowers `zoomFloor` for ink outside the image, a zoomed-out/panned view can snap back on refit. Properly fixed upstream in Fresco (e.g. a `userMoved` flag) rather than breaking Etcher's `customHome` from `ViewerPaneFit`.

### 9. IMPROVEMENT - MEDIUM — Test hardening & hook cleanup
- Added `assert map_size(classes) == 8` to `resizable_modal_test.exs` (closing the vacuous-loop gap).
- Hardened `media_browser_viewer_resize_test.exs`: single `LazyHTML` parse, `refute "lg:block"` on `n`, `portrait:cursor-ew-resize` assertions, scrollbar clearance assertions, and a DOM `:only-child` test toggling `toggle_viewer_sidebar`.
- `PkResizable._swallowClick()` now drops itself immediately after swallowing one click and cleans up in `destroyed()`; `_onDblClick` is a no-op when already unresized; `_onWindowResize` cancels an active drag when narrowing below `data-min-viewport`; `PK_RESIZABLE.wide()` falls back when `window.matchMedia` is absent. All covered in `pk_resizable.test.cjs`.
- **Not changed (intentional trade-off):** Layout split stays driven by viewport orientation rather than box aspect ratio because `container-type: size` breaks intrinsic portrait auto-height sizing.
