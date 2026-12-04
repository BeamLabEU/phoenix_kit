# PR #1087 — Add the close guard to the media viewers

**Author:** timujinne · **State:** merged at `f683a49df`, review fixes at `de974cc75` · **Re-reviewed:** 2026-12-03 at `de974cc75` by Mistral Vibe (second pass)

**Verdict:** all eight fixes of the first pass (`GEMINI_REVIEW.md`) are present at HEAD
(`keyElsewhere`/`dialogAbove` split, unconditional `keyElsewhere` on Escape, the
`closest("dialog")` preventDefault, the `ownGuard` input split, `_pkRefuseUnsaved` on the
lightbox, the self-disconnecting `watchEditor` + `teardown`, the `saved()`/`onTop` polish).
This pass found and fixed one real medium bug (a host dialog's backdrop could destroy a
picker viewer's draft without asking) plus three small guard-hygiene items.

## Findings

### 1. BUG - MEDIUM — a host `<dialog>`'s backdrop click bypassed the guard for the popover (picker) viewer
- **Where:** `priv/static/assets/phoenix_kit.js` (`PkDialog` `_onCancel` stacked scan and
  `_onClick` backdrop path), `priv/static/assets/phoenix_kit_admin.js` (`ViewerKeydown`)
- **Problem:** the stacked scan only looked at `<dialog>` descendants and the backdrop path
  consulted no child at all, and `ViewerKeydown` (the div/popover viewer) never defined
  `_pkRefuseUnsaved` — only `MediaViewerDialog` did. A `manual` popover does not make the
  host inert, so a backdrop click on a host `<.modal>` closed it (and with it the picker
  viewer's popover) with a typed comment draft never asked about. Escape was already safe
  (ViewerKeydown preventDefaults it while the popover is open).
- **Fix applied:** `ViewerKeydown.mounted()` now leaves `el._pkRefuseUnsaved` (the same
  `asking || stopEscape(→ viewer_keydown Escape)` answer the lightbox gives) and
  `destroyed()` deletes it. In `phoenix_kit.js`, a new `stackedTopLayer/1` helper collects
  open top-layer descendants (`dialog, [popover]`, `:modal` / `:popover-open`); the
  `_onCancel` relay consults the top child's `_pkRefuseUnsaved` and drives `close()` only
  for dialogs, `hidePopover()` for popovers; the `_onClick` backdrop path consults the same
  top child before the host's own `_refuseUnsaved()`. Tests: two in `close_ask.test.cjs`
  (backdrop refusal + cancel relay to a popover), one in `viewer_close_guard.test.cjs`
  (exposure/removal of `_pkRefuseUnsaved`).

### 2. NITPICK — `unsaved()` treated any shown gallery strip as "the leave is under way"
- **Where:** `phoenix_kit_admin.js` (`unsaved`, `ViewerGallery` `onChange`)
- **Problem:** text typed while the strip was on screen but the slide not yet sent was
  discarded unasked on close.
- **Fix applied:** the early return now also requires `viewer._pkSlidePending`, which
  `ViewerGallery`'s `go` sets when it actually pushes `gallery_go`; the guard's `sync()`
  (file change) and `teardown()` clear it. Tests updated/added in
  `viewer_close_guard.test.cjs` (sent → no ask; shown-but-not-sent → asks).

### 3. NITPICK — a "stay" on one file swallowed the first Escape on the next
- **Where:** `phoenix_kit_admin.js` (`sync`, `answeredJustNow`)
- **Problem:** the file-change branch of `sync()` cleared `_pkPending`/`_pkRefused` but not
  `_pkStayedAt`, so stepping within `VIEWER_ASK_ECHO_MS` of a "stay" made `stopEscape`
  return true silently — one Escape eaten without a question on a dirty viewer.
- **Fix applied:** `sync()` (and `teardown()`) now reset `_pkStayedAt = 0` on a file change.
  Test added (stay → step → type → Escape asks).

### 4. NITPICK — `onTyped` was blind to `<.date_input>`'s synthetic value event
- **Where:** `phoenix_kit_admin.js` (`onTyped`)
- **Problem:** `phoenix_kit.js`'s `askInput` honors the `data-date-value` synthetic report;
  the guard's `onTyped` did not, so a future date field in a viewer form would change without
  ever being tracked.
- **Fix applied:** the same `"dateValue" in target.dataset` exception is now mirrored in
  `onTyped`. Test added.

## Checked, fine

- Server-side boundary intact: the guard is client-side UX only — `save_media_details` still
  goes through `file_writable?`/`annotation_row_writable?`/`within_scope?`, the browser's
  first-clause `viewer_refused?` boundary rejects events naming another viewer's file, and
  `gallery_go` only steps within `viewer_siblings`.
- CSP/declarative rules: only `data-pk-*` attributes handled by the delegated listener; no
  inline handlers or unnonced tags (`csp_inline_tags_test`, `declared_handlers.test.cjs`
  pass); admin bundle double-load guarded.
- Tests at HEAD: `viewer_close_guard` 158/158, `close_ask` 35/35, `dialog_open_attr` 11/11
  (stub made faithful: children now carry `tagName: "DIALOG"` and the query matches the
  real selector), full `test/js` 1363/1363; the three Elixir guard test files pass;
  `test/phoenix_kit_web/components/` 1938 green.
