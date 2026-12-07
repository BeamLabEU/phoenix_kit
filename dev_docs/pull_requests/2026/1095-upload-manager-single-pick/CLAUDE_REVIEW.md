# PR #1095 — Queue a file picked into a single-file upload once, not twice

**Author:** timujinne · **State:** open, merged locally as `99af0d643` (PR head `261083f6f`; builds on #1094, three commits of its own) · **Reviewed:** 2026-12-07 onto `main` after the #1094 merge

**Verdict:** sound. No bug found, nothing changed. The skip rule was checked against
LiveView 1.2.15 and holds. Removing the skip, or recording an empty feed, fails a behavioural
test. Two small points are left on record.

**Rebased later** onto #1094's follow-up commits (head `45d294cce`). `git range-diff` shows its
three commits unchanged, and the rebased head was merged so GitHub can close the PR.

**Run on the merged tree:** `node --test test/js/*.test.cjs`: 1417 pass. `mix precommit` passes.

## What was checked and holds

- **The cause.** `LiveUploader.trackFiles` empties a `multiple` input (`value = ""`) but leaves a
  single input holding what it was fed (`putPrivate` only). After the manager's feed, the
  chooser's trailing `change` therefore found the fed file in a single input and queued it
  again: two rows, one stuck at 0%.
- **The fix.** `_feed` records the File objects that the input holds after the assignment
  (`input.files`, not the `DataTransfer`). The comparison therefore works whether or not a
  browser copies the list on assignment. `_onPick` hands an event whose files were all fed to
  LiveView without stopping it. LiveView's form handler skips that `change` as the twin of the
  fed `input` (`prev-iteration`: a `change` at the iteration right after an `input`).
- **What still counts as a new pick.** A chooser pick, a resume feed and a paste all bring new
  `File` objects (`UploadResume` builds new ones), and `fileToFeed` makes a fresh object for a
  re-send, so none of them match `fed`. An event that holds a fed file *and* a new one is taken,
  because the check uses `every`, not `some`. If a browser ever returned new wrappers from
  `input.files`, the check would never match. The old behaviour (a second row) would come back,
  nothing worse.
- **Tests.** `upload_manager_single_pick.test.cjs` models both input kinds faithfully: the fake
  input empties on `value = ""`, and only a `multiple` one is emptied after a feed.

## Findings

### 1. NITPICK — `fed` is never cleared (left)

`this.fed` keeps the last batch's File objects until the next feed. In the case this field is
for (a single upload), the input holds the same objects anyway, so no extra memory is kept. A
later event that carries exactly those objects is LiveView's to handle; taking it again was the
bug. Left as is.

### 2. NITPICK — a hook's `this.upload()` into a busy single managed input (left)

As the PR says, this case loses the hook's file: a hook calls `this.upload()`/`uploadTo()` into
a single-file managed input while a fed entry is still active. LiveView's form handler re-reads
the input (`trackFiles(inputEl, inputEl.files)` when the input is not empty), and the input
still holds the fed file. LiveView behaves the same on a single input without the manager. No
core caller combines the two: `AudioRecorder` with `upload=` targets its own upload. Recorded
here.
