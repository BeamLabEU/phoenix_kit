# PR #1097 — Resumable uploads: do not call entry.onCancel on LiveView 1.1.x (#1096)

**Author:** timujinne · **State:** open, merged locally as `f8cfaa418` (PR head `e7ea7a8d4`, three commits) · **Reviewed:** 2026-12-09 onto `main` (`d26992c6b`)

**Verdict:** the fix is right and needed. On LiveView 1.1.x every resumable upload hung at 0%.
One part of the claim does not hold: on 1.1 a live **navigation** never marks the entry
cancelled, so the job kept sending the rest of the file for a page that was gone. A paused job
in that case also never let go. Fixed on top, with tests. One narrow race in the finish path is
fixed too.

**Run on the merged tree with the follow-up:** `node --test test/js/*.test.cjs`: 1429 pass, 0 fail.
`mix precommit` passes.

## What was checked and holds

- **The cause.** `UploadEntry#onCancel` exists only from LiveView 1.2.10 on. I checked the
  cached 1.1.31 and 1.2.9 tarballs: neither has it. `mix.exs` still accepts `~> 1.1.34`.
  `ChunkJob.run` called `onCancel` first, and the throw inside the `async` function left the
  job silent. The line has been there since the resumable uploader landed (`d032ca45a`), so
  resumable uploads have never worked on 1.1.
- **The guard.** On 1.2.10+ the entry has `onCancel`. Then `cancelledByLiveView/0` returns
  false and is never consulted, so 1.2 behaves exactly as before. The PR's "isCancelled is not
  asked" test pins this.
- **`isCancelled()` on 1.1.** 1.1's `UploadEntry` has it. `cancel()` sets `_isCancelled` from
  `onElUpdated`, which runs when the server drops the ref (`cancel_upload`). The check at the
  top of the loop, the silenced `report()` and the paused watcher cover that path.
- **The watcher.** It starts only when the job pauses, and only on 1.1. It stops itself when
  the waiters empty (resume) or the job stops. A quick pause, resume and pause again reuses the
  running timer (the `watching` flag), so there is never more than one timer.

## Findings

### BUG - MEDIUM — On LiveView 1.1 a navigation does not cancel the job (fixed)

The PR says a cancel from LiveView ("reload, navigation, `cancel_upload`") stops the job on
1.1 as well. For navigation that is not true. In 1.2.10+, `View#destroy` runs
`this.activeUploaders.forEach((uploader) => uploader.cancel())`. That line arrived in 1.2.10,
together with `onCancel`. The 1.2.9 and 1.1.31 `view` sources have no such line, and 1.1's
`destroy()` leaves its entries alone. So after a live navigation away from the media browser
on 1.1:

- `isCancelled()` stays false. The job sends **every remaining chunk** to
  `/api/resumable-uploads/:id` for a page that no longer exists, and nobody consumes the file
  until the sweep removes it. Its `entry.progress` calls go to a detached input and are dropped.
- A **paused** job never lets go. The watcher checks once a second for as long as the tab
  stays open, and the job stays in `jobs`.

(A full reload is not an issue: the JS context dies with the page.)

**Fix:** on 1.1, `cancelledByLiveView/0` also returns true when `entry.view.destroyed` is
true. 1.1's `View` sets that flag in `destroy()`, and an `UploadEntry` keeps the view it was
created for. That reproduces what 1.2.10 does on destroy. I did not use
`entry.fileEl.isConnected` for this: an input that is unmounted while its view lives on does
not cancel the upload on 1.2 either, so treating it as a cancel would make 1.1 stricter than
1.2.

**Tests:** "a navigation (the view destroyed) stops the job but leaves the partial file" and
"a paused job lets go when its view is destroyed". Both fail on the PR's code: the first sends
the whole file, the second hangs until the test timeout.

### BUG - MEDIUM (narrow) — `progress(100)` after a 1.1 cancel (fixed)

`if (finished && !this.stopped)` reports 100 and only then stops. On 1.2 a cancel goes through
`onCancel`, which sets `stopped`. On 1.1 nothing sets it between the cancel check at the top of
the loop and this line. The one `await` in between is `sync()`, the `GET` sent on a start or a
resume. So a resume of a file the server already holds whole, cancelled while that `GET` is out,
told LiveView "100" for an entry it had cancelled. On 1.1, `progress(100)` pushes even after
`cancel()`, because only `_lastProgressSent` gates the push.

**Fix:** the finish line also checks `!this.cancelledByLiveView()`. **Test:** "a file the
server already holds whole is not reported done after a cancel". It fails on the PR's code.
The fake server gained `holdGet`, the `GET` counterpart of `hold`.

### NITPICK — A chunk already sent finishes after a 1.1 cancel (left as is)

On 1.2, `stop()` aborts the request that is out. On 1.1 the cancel is seen only at the next
check, so that chunk (2 MB by default) still arrives. The PR says so, and the server keeps the
partial file for a resume anyway, so the bytes are not wasted. Aborting it would take a timer
running during every send. That is not worth it for a version range the package can drop later.

### NITPICK — The requirement itself

The issue's option 2 (drop `~> 1.1.34`, require `>= 1.2.14`) is still open. With this PR, 1.1
works, but it is a second code path that only these fake-entry tests exercise. If 1.1 support
is not wanted for long, narrowing the requirement in a later minor release would let this
branch go. That is the maintainers' call, so nothing is changed here.

## Files

- `priv/static/assets/phoenix_kit_upload_manager.js`: `cancelledByLiveView/0` (the view
  check) and the finish line.
- `priv/static/assets/phoenix_kit_admin.js`: the copy between the markers, refreshed.
  `upload_manager_bundle.test.cjs` passes.
- `test/js/upload_manager_resumable.test.cjs`: three tests and `holdGet`.
