# PR #1134: Fix a bucket that cannot answer being read as a lost file

- **Author:** timujinne
- **Reviewed at:** `95babfcb2`, 2026-12-28, merged with current `main` (`e9e916e7a`) and #1137
- **Verdict:** good to merge with the fixes below. No runtime bug found.

## What was checked

- **Unknown never becomes "gone".** Verify, repair, the restore's forgetting of location rows and the backfill all go
  through three answers; only `:absent` lets anything be written over, given up or forgotten.
- **Deleting the last file of a local bucket** is not mistaken for an unmounted disk: `Local.delete_file/2` leaves the
  key's directories behind, so the root is not empty.
- **Remaking a size while another bucket is silent** writes to a fresh key, so nothing unread is replaced.
- **`Locations.used?/1`** has an index on `bucket_uuid`.
- **Restores at the same moment.** `forget/2` decides from a check made before the delete, where `keep_only/2` was one
  statement. A row another restore adds in between can be dropped, but the file is marked for the reconciler, which
  records the copy again. Measured below: no difference from `main`.

## Findings

### IMPROVEMENT - HIGH: dialyzer failed (fixed)

The author's dialyzer run had not finished. It ended with errors, which would have stopped `mix precommit` and the
release gate:

- `File.stat(path, [:raw])` is outside that function's contract (it takes a keyword list). It works today by accident.
  Now `:file.read_file_info(path, [:raw, time: :universal])`, which documents the option.
- `Local.status/2`'s spec named an unknown type, `Bucket.t()`.
- `provider == S3` in `Manager.answer/3` was always true: every provider except the local one is S3. The clause now
  names S3, and a new kind of provider has to say how it answers.

### NITPICK: `file_repair_test.exs` was not formatted (fixed)

### Known costs, accepted

The PR states them and they are right to accept: S3 keys that may not list the bucket show "Could not check" for a
lost file, and a missing local disk gets one retry job per deleted object.

## Contention

Four uploads of the same bytes at once, separate connections, a local S3 stub, 40 rounds per case.

- One copy per file: no file, row, location or object lost in the upload and restore cases, refused writes included.
- Two copies required, 40% of writes refused: this branch and `main` run side by side, twice each. Both show the same
  rare leftovers already recorded in the review of #1133 (a location naming a bucket without the
  object: 3 to 11 a run on this branch, 6 on both `main` runs; too few runs to tell the two apart).

## Tests

- Full suite with #1137, eight parts on own databases: 20,258 tests and 104 doctests, 1 failure
  (`Live.Users.MediaTest`, "orphan filter true appends ?orphaned=1", a patch not received in time). It did not fail in
  three more runs of the file and touches nothing in this PR.
- After the dialyzer fixes: all storage, media page and mention tests pass. Compile with warnings as errors, format,
  credo, dialyzer, the gettext check and 1,716 JS tests pass.
- Not done: a real S3 service, a real unmounted disk, a look in a browser.
