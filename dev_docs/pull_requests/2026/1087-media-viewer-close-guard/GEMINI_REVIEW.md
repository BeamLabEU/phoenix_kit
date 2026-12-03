# PR #1087 — Add the close guard to the media viewers: leaving with unsaved text asks first

**Author:** timujinne · **Branch:** `feat/media-viewer-close-guard` *(stacked on #1085)* · **Reviewed:** 2026-12-03 at `50bb3d1a6` (delta over #1085 `b46267d90`)

**Verdict:** Thorough design and extensive JS/Elixir test suite; merged cleanly after #1085 and followed up with fixes for 2 high bugs, 5 medium bugs, and 3 medium improvements (including stacked-dialog regressions, `PkDialog` dirty-state bleed, and a `MutationObserver` leak).

## Checked, fine

- **Dirty semantics:** Clean separation between composers (`phx-change` forms, dirty while non-blank or holding staged uploads/GIPHY/recording), details/edit forms (dirty while differing from default), and Leaf editors (ignores mere focus/caret moves on posted comments, catches real edits/toolbar writes).
- **Exit coverage:** Escape, backdrop click, close button, prev/next arrows/tabs, swipe, gallery strip, Edit image, Storage link, and sidebar/details folds all route through the guard.
- **Per-file save scoping:** `phx:pk:dialog-saved` clears only the submitted form named by id and drops when the user types again after submit.

## Findings

### 1. BUG - HIGH — `MediaViewerDialog.updated()` called `showModal()` without checking `:modal` on every prev/next step
- **Where:** `priv/static/assets/phoenix_kit_admin.js` (`MediaViewerDialog.updated`, `destroyed`) interacting with `data-viewer-file={@current_uuid}` in `media_viewer.html.heex`
- **Problem:** Adding dynamic `data-viewer-file` on `<dialog>` causes morphdom to touch `<dialog>` and strip `open` on every step. Calling `showModal()` when `:modal` is already true throws `InvalidStateError` (aborting `updated()` before `guard.sync` runs!) or re-raises the lightbox above `<.close_ask>`.
- **Fix applied:** Ran `guard.sync(this.el)` first and mirrored `PkDialog._sync()`/`destroyed()` by checking `matches(":modal")` and restoring `open` before calling `showModal()`/`close()`. Added JS test.

### 2. BUG - HIGH — `MediaViewerDialog._onEscape` used `dialogAbove()` instead of `keyElsewhere()`, breaking Escape from `<body>` over an earlier `<dialog>`
- **Where:** `priv/static/assets/phoenix_kit_admin.js` (`MediaViewerDialog._onEscape`)
- **Problem:** When the lightbox was stacked above an earlier `<dialog>` and focus moved to `<body>`, `dialogAbove()` returned `true` for the lower dialog and bailed out without `e.preventDefault()`, leaking Escape to `cancel` and eventually losing unsaved text.
- **Fix applied:** Replaced `guard.dialogAbove(self.el)` with `guard.keyElsewhere(self.el, t)` and added a JS test for a stacked lightbox receiving Escape from `<body>`.

### 3. BUG - MEDIUM — Non-picker `ViewerKeydown` gated `keyElsewhere` on `guard.unsaved()`
- **Where:** `priv/static/assets/phoenix_kit_admin.js` (`ViewerKeydown._handler`)
- **Problem:** With nothing typed in a non-picker viewer, pressing Escape to dismiss an upper `<dialog>` (e.g. confirm modal or person card) also closed the viewer underneath.
- **Fix applied:** Checked `guard.keyElsewhere(self.el, e.target)` unconditionally on Escape, with a JS test.

### 4. BUG - MEDIUM — Non-picker `MediaBrowser` inside a host `<dialog>` leaked Escape to the host dialog
- **Where:** `priv/static/assets/phoenix_kit_admin.js` (`ViewerKeydown._handler`)
- **Problem:** Only `popover` (picker) viewers called `e.preventDefault()` on Escape, so a non-picker browser inside a host `<dialog>` leaked Escape to close the host dialog too.
- **Fix applied:** Applied the same `e.preventDefault()` guard when `self.el.closest("dialog")` is truthy (while still yielding to upper dialogs via `keyElsewhere`), with JS tests for both untouched and focused-field cases.

### 5. BUG - MEDIUM — Typing inside a `MediaBrowser` viewer nested in a host `PkDialog` poisoned `host._pkTouched`
- **Where:** `priv/static/assets/phoenix_kit.js` (`guardedInput`, `askInput`)
- **Problem:** `PkDialog` ignored nested `<dialog>` elements (`target.closest("dialog") !== dialog`) but did not treat a nested `<div data-close-guard="ask">` viewer as its own guard boundary, so typing inside the viewer dirtied the host `<.modal>`.
- **Fix applied:** Ignored inputs whose nearest `[data-close-guard]` is a descendant other than `dialog`, with unit test coverage in `close_ask.test.cjs`.

### 6. BUG - MEDIUM — `MediaViewerDialog` nested inside a `PkDialog` host lacked `_pkRefuseUnsaved`
- **Where:** `priv/static/assets/phoenix_kit_admin.js` (`MediaViewerDialog.mounted`, `destroyed`)
- **Problem:** Chromium's grouped `cancel` on Escape-to-Stay could fall through to a host `PkDialog`, which checks `_pkRefuseUnsaved` on the deepest open modal child before closing it directly.
- **Fix applied:** Exposed `this.el._pkRefuseUnsaved` on mount and deleted it on destroy, with a JS test.

### 7. BUG - MEDIUM — `watchEditor` attached a `MutationObserver` that was never disconnected
- **Where:** `priv/static/assets/phoenix_kit_admin.js` (`watchEditor`, `fieldsOf`, `sync`, `teardown`)
- **Fix applied:** Self-disconnected when `!editor.isConnected`, added `unwatch(f)` on prune/`sync`/`teardown`, and exported `guard.teardown(el)` called from both `ViewerKeydown.destroyed()` and `MediaViewerDialog.destroyed()`. Added JS test.

### 8. IMPROVEMENT - MEDIUM — `saved(form)` re-baselining, `onTop` hit-testing, and minor guard polish
- Extended `saved(form)` to re-baseline `checkbox`/`radio` (`defaultChecked`), `<select>` (`defaultSelected`), all non-hidden/button/file inputs (`defaultValue`), and Leaf `data-initial-markdown`.
- Updated `onTop(viewer)` to prefer `viewer.getBoundingClientRect()` center (clamped to viewport) with viewport-center fallback, and added JS tests for `null`, non-dialog, and missing `elementFromPoint` cases (author follow-up).
- Added the `250ms` same-attempt floor (`VIEWER_ASK_ECHO_MS`) to the no-question fallback, included `e.altKey` on `<a data-pk-leaves>`, and avoided unescaped attribute-value interpolation in `querySelector`.
- **Not changed (known upstream limitation):** Clicking below the last block in Leaf on non-normalized stored markdown mutates Leaf's internal sync field without exposing a dirty flag; properly addressed in Leaf.
