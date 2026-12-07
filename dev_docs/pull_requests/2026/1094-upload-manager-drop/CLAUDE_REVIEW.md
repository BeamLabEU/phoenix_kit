# PR #1094 — Fix files dropped on an upload manager's drop zone never uploading

**Author:** timujinne · **State:** open, merged locally as `b32a8bcb6` (PR head `9a6ba15ec`, four commits) · **Reviewed:** 2026-12-07 onto `main` at `856ea2e61`

**Verdict:** sound. No bug found, nothing changed. The diagnosis was checked against the
LiveView in `deps` (1.2.15) and holds. Each new guard was removed in turn, and a behavioural
test failed every time. The bundle-sync test was left out of that check, because it fails on
any edit made to only one copy. Three small points are left on record.

**Run on the merged tree:** `node --test test/js/*.test.cjs`: 1417 pass (with `deps/phoenix`
present, `transport_cache` passes too). `mix precommit` passes.

## What was checked and holds

- **The bug.** LiveView's window `drop` handler (`phoenix_live_view.js`, the `this.on("drop")`
  block) calls `LiveUploader.trackFiles`. For a `multiple` input, that puts the files in the
  input's private state and sets `value = ""`; the handler then dispatches `input`. The old
  `_onPick` read `input.files` and found nothing. It had already called
  `stopImmediatePropagation()` before returning, so LiveView's own `change`/`input` handler
  never ran. The drop was lost, as described.
- **The new drop path runs before LiveView.** `_onDrop` is a bubbling listener on the scope;
  LiveView's is on `window`, so the scope sees the drop first and `stopImmediatePropagation()`
  keeps LiveView from tracking the files. `PkUploadEdit` takes a drop on the way *down*
  (capture, `stopPropagation`), so an editor zone never reaches the manager: no double take.
- **The empty drop.** LiveView's drop handler deletes the zone's drag depth and removes
  `phx-drop-target-active` before it looks at `dataTransfer`. With an empty `DataTransfer`
  (`files.length === 0`), or with none at all, it returns at that point. The manager's own
  listener sees the same empty drop and returns because it holds no files. So LiveView's JS
  commands clear the highlight (a change that survives patches), and no files are tracked.
- **Zone matching.** The zone's `phx-drop-target` is compared with the manager's upload ref, and
  the input is found by `data-phx-upload-ref`, not by id. This also fixes drops on the media
  selector page, whose input has `id="file-upload-input"`. LiveView's own handler looks up the
  zone's value with `getElementById(ref)`, which finds nothing on that page, so drops there
  never worked, even without the manager. When zones are nested, `closest` picks the nearest
  zone, as in LiveView, so a drop on another upload's zone goes to that upload.
- **Letting empty `input`/`change` events through.** The chooser's trailing `change` now
  reaches LiveView. Its form handler skips a `change` that directly follows an `input` on the
  same input (`prev-iteration`), and the server dedups entries by ref (`put_entries`,
  `get_entry_by_ref`), so a resend of an active entry changes nothing.
- **The callers.** Media selector modal and page: the zone and the input both sit in the
  `<form>` that is the manager's `scope="parent"`. Media browser: the "Upload Media" card's
  `<.file_upload>` sits in the browser root (`scope="parent"`); the listing's
  `FolderDropUpload` area has no `phx-drop-target`, so the manager never touches it.
- **Both bundles.** `phoenix_kit_admin.js` carries the same code between its markers;
  `upload_manager_bundle.test.cjs` enforces it and now also checks that unmount removes every
  listener with the flag it was added with.

## Follow-up commits (pushed after the first review, merged 2026-12-07)

Three commits landed on the branch after the review above (head `46fc1735d`); #1095 was
rebased onto them, its own three commits unchanged (`git range-diff`). Reviewed, sound:

- **`838a4ab4a`: the zones light up during a drag.** `file_upload`, the manager's own zone and both
  media selector zones get `[&.phx-drop-target-active]:border-primary` and `:bg-primary/10`. That
  is the class LiveView adds and removes through its JS commands, so the highlight survives
  patches, and the empty drop above takes it off. The host's Tailwind scans core's templates, so
  the arbitrary variant is generated like any other class.
- **`49225bd10` / `46fc1735d`: the photo editor ends the drag the same way.** `PkUploadEdit`
  stops the real drop on the way down (capture, `stopPropagation`), so LiveView never saw it, and
  the hand-made `classList.remove` would come back on the next patch. It now dispatches an empty
  drop on the zone instead, as the manager does. That empty drop passes the editor's own capture
  listener ("no files"), passes a manager above it, and reaches LiveView's window handler, which
  clears the drag depth and the class. The fallback is guarded (`e.dataTransfer && ...`), and
  the test pins both the `DragEvent` branch and the re-entry through the hook's own listener.

**Run on the merged tree:** `mix precommit` passes; JS 1418 pass.

## Findings

### 1. NITPICK — the plain-`Event` fallback has no `dataTransfer` (left)

Where `new DataTransfer()` throws (Safari before 14.1), `emptyDrop()` sends a plain `Event`.
A drop listener above the zone that reads `e.dataTransfer.files` without a guard then throws,
and `FolderDropUpload` is such a listener. No core upload zone sits inside a `FolderDropUpload`
element, and the browsers concerned are years old, so nothing breaks today. Left as is. A host
that nests a zone inside its own unguarded drop listener would see the error in those browsers.

### 2. NITPICK — one extra `phx-change` round trip on some picks (left)

Sometimes the queue takes a pick but cannot feed it at once, because it is at its concurrency
cap. The chooser's trailing `change` then reaches LiveView instead of being swallowed, and
LiveView does not skip it as a twin, because no `input` came just before it. LiveView sends one
more `validate` with the entries it already has, and the server ignores them by ref. A page
without the manager sends this event too. It is harmless; it is noted here so nobody mistakes
the extra event for a regression.

### 3. NITPICK — the known limits live only in the PR body (left)

The PR body names two limits. Files that LiveView receives past the queue get no resume stash.
A chooser pick under both the editor and the manager could end "Not accepted". No core page
combines the two, so they are left as is and recorded here.

### 4. BUG - MEDIUM — the cover picker's picks went into the media browser's resume stash (pre-existing; fixed)

The author's own review on this PR noted it, outside the PR's scope. The browser's
`UploadResume` hook listens on the browser root and stashed files picked into *any* LiveView
upload input there. The cover-image picker is a `MediaSelectorModal` rendered inside that
root, with an upload of its own, so a cover pick was stashed as the browser's file. After a
cut transfer, the browser could offer to resume it into the open folder. The manager's
`pk-upload:batch-complete` / `pk-upload:cancelled` events from the modal also reached the
stash. The resume feed fell back to the first upload input in the root, and that could be
the modal's.

Fixed in the follow-up commit. The hook carries its upload's ref (`data-upload-ref`, from
`Helpers.browser_upload_ref/1`) and acts only on that upload: picks (by the input's
`data-phx-upload-ref`), manager events (by the manager element's `data-upload-ref`), and the
input a resume feeds. The ref is read at event time, because it changes after a reconnect. A
hook rendered without a ref keeps the old behaviour. Tests: three in
`upload_resume.test.cjs` (each fails with its guard removed) and three in
`media_browser_upload_resume_test.exs`.
