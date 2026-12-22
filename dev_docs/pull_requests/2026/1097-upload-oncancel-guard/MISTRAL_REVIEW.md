# PR #1097 — Resumable uploads: do not call entry.onCancel on LiveView 1.1.x

**Author:** mdon · **State:** merged at `f8cfaa418` · **Reviewed:** 2026-12-22 by Mistral Vibe
(at HEAD)

**Verdict:** clean, verified against the vendored LiveView 1.2.18. No new findings.

## What was verified

- `UploadEntry.onCancel` exists and **calls back immediately if the entry was already
  cancelled** (`upload_entry.js`), so `ChunkJob.run`'s registration has no
  late-registration race; `cancel()` always invokes `_onCancel`, so on 1.2
  `cancelledByLiveView()` returning early-false is safe because `stopped` is already set.
- The finish line carries the review's `!this.stopped && !this.cancelledByLiveView()`
  fix; `watchCancel` arms only when `onCancel` is absent and self-terminates on empty
  waiters/stop.
- `fail()` not calling `_onCancel` is not a gap — no external path calls `entry.error` on
  a running external-uploader job.
- The admin-bundle copy carries the identical code (byte-exact, verified).
- The 1.1-only path (`isCancelled()` + `entry.view.destroyed`) matches what the earlier
  review verified against the 1.1.31 tarball; only 1.2.18 is vendored here, so that half
  rests on the tarball check plus the three pinned tests in
  `upload_manager_resumable.test.cjs`.
