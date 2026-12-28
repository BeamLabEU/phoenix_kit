# PR #1133: Fix a re-upload deleting a file's records when storage cannot take the bytes

- **Author:** timujinne
- **Reviewed at:** `43769e367`, 2026-12-28, based on current `main` (`ff3be9c1b`)
- **Verdict:** good to merge, no blocking finding, no code change made in review.

## What was checked

- **A bucket that cannot answer is not read as empty in the new undo rule.** `S3.file_exists?/2` answers `false` only
  on a 404 and raises on anything else, and `Manager.without?/2` turns a raise into "did not say", so such a bucket is
  left out of the undo. A local folder that is not there does answer "no".
- **The row lock and a concurrent insert.** `drop_unfinished_upload/1` takes `FOR UPDATE` on the file row; an original
  row inserted meanwhile waits on it through its foreign key and then fails as a changeset error
  (`foreign_key_constraint` is declared), not a raise.
- **Re-uploading after an image edit.** The edit moves `user_file_checksum` with the bytes, so the pre-edit bytes do
  not find the edited file and are not refused by the new "other bytes" rule.

## Real contention

The PR says this was not exercised. It was here: separate database connections (no sandbox), a local S3 stub, four
uploads of the same bytes at once, 40 rounds per case. Each "ok" answer was then checked for its file, original row,
object and location. The same script ran on `main`'s storage code as a control. Numbers are problems found:

| Case | `main` | this PR |
|---|---|---|
| First upload | 15 files gone, 20 without a location, 1 object without a row | 0 |
| First upload, 40% of writes refused | 11 gone, 14 without a location, 7 objects without a row | 0 |
| Restore of a lost object | 36 without a location | 0 |
| Restore, 40% of writes refused | 26 without a location | 0 |
| First upload, file deleted meanwhile | 16 objects without a row, 1 without a location, 11 `StaleEntryError` | 0 |
| Restore, file deleted meanwhile | 11 objects without a row, 1 without a location | 0 |

So the loss needs no storage failure on `main`: simultaneous uploads of one new file are enough. In the two deletion
cases some answered files are gone afterwards on both sides, which is the deletion itself.

An `Ecto.ConstraintError` still reaches the caller now and then when the upload that won the race is removed before the
other has seen it finish (5 of 160 answers with deletions). It is the same on `main`, and is documented there.

## Findings

### NITPICK: `lock_file_row/2` duplicates `lock_row/2` (left)

### NITPICK: a 32-character checksum is taken for an MD5 (left)

A caller that passes its own 32-character sum of another kind cannot restore that file. No caller in core does.

## Gate

Storage, upload and controller tests: 2023 and 2 doctests, 0 failures, 19 skipped. Compile with warnings as errors,
format, Credo and Dialyzer pass. No JavaScript changed. The full `mix test` was not run.

## Not checked

A live cloud storage, a real image edit during a write, a browser.
