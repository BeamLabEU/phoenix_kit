# PR #1094 — Fix files dropped on an upload manager's drop zone never uploading

**Author:** mdon · **State:** merged at `74b54f76f` · **Reviewed:** 2026-12-22 by Mistral Vibe
(at HEAD)

**Verdict:** clean, verified against the vendored LiveView 1.2.18 source rather than only
the review docs. No new findings.

## What was verified

- The manager's scope-level bubble listener (`_onDrop`) runs **before** LiveView's window
  drop handler, and `stopImmediatePropagation()` prevents double-tracking; the dispatched
  `emptyDrop()` clears LiveView's drag depth and highlight *before* its files check
  (order confirmed in the LiveView source).
- LiveView's own handler really does `document.getElementById(dropTargetId)`, so the
  manager's `data-phx-upload-ref` lookup genuinely fixes inputs whose id ≠ ref; a drop on
  a disabled input is refused by both sides consistently.
- The admin-bundle copy is byte-identical to the standalone file except the documented
  registration tail (replicated `upload_manager_bundle.test.cjs`'s `strictEqual` —
  passes), and `destroyed()` removes every listener with its original capture flag.
- Earlier findings' fixes are present: UploadResume ref-scoping (`_ownRef`,
  `data-upload-ref` in `browser.html.heex`), PkUploadEdit's empty-drop dispatch
  (`phoenix_kit.js`), zone highlight classes.

## Recorded nitpicks (still present, left as the earlier review recorded)

- The plain-`Event` fallback vs `FolderDropUpload`'s unguarded `e.dataTransfer.files`;
  re-verified that no core zone sits inside a `FolderDropUpload` element, so the
  left-as-is assessment holds.
- The extra `phx-change` round trip.
