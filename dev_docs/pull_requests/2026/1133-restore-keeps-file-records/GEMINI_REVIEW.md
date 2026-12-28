# PR #1133: Fix a re-upload deleting a file's records when storage cannot take the bytes

- **Author:** timujinne
- **Reviewed at:** `5ae9aa1ed` (merged at `fee182db4`), 2026-12-28
- **Reviewer:** Gemini
- **Verdict:** Strong, load-bearing fix for real data loss on re-uploads and concurrent first uploads. Found and fixed two remaining race/orphan bugs, one non-atomic two-query location drop, two minor unnecessary-work paths, and two nitpicks; documented one `min_copies_on_write >= 2` concurrent-writer boundary left as is.

## Findings

### BUG - MEDIUM: TOCTOU gap between `still_wanted/3` and `ensure_original_instance/4` in `recreate_file_instances/5` (fixed)

`recreate_file_instances/5` called `still_wanted(file, key, :row_missing)` (which acquired `FOR SHARE` on `phoenix_kit_files`, checked that the row existed with no original instance, and immediately committed and released the lock) and then called `ensure_original_instance/4` outside that lock.

If a concurrent `delete_file_completely/2` or a failing first upload's `drop_unfinished_upload/1` (`FOR UPDATE`) acquired the lock in that gap:

1. `drop_unfinished_upload` saw no original row and deleted the file even though the second upload had already written the bytes and passed `still_wanted`; `ensure_original_instance` then failed with a foreign-key changeset error so both uploads failed.
2. Because `recreate_file_instances` only cleaned up storage on `still_wanted` failure and not on `ensure_original_instance` failure, the bytes just written by `store_original_again/4` were left orphaned in storage with no DB row.
3. `ensure_original_instance` inserted without `mode: :savepoint`, so a unique-index conflict inside an outer transaction would abort that transaction instead of falling through to the re-read.

**Fix:** Merged the `FOR SHARE` check and the original `FileInstance` insert (using `mode: :savepoint`) into a single transaction (`record_restored_original/4`), cleaning up `key` via `delete_stored_objects([key], ignore_uploads_of: [file.uuid])` whenever the file was deleted or edited (`:deleted` / `:edited`). Locking `phoenix_kit_files` `FOR SHARE` before inserting a child row (which takes `FOR KEY SHARE`) is compatible across concurrent restores and strictly ordered with `FOR UPDATE` in `drop_unfinished_upload/2`, `delete_file_completely/2`, and `ApplyImageEditJob.publish/3`.

### BUG - MEDIUM: `drop_unfinished_upload/1` treated an edited original as `:taken`, leaking pre-edit bytes and overwriting placement (fixed)

1. `drop_unfinished_upload/1` checked only that an `"original"` `FileInstance` existed without verifying `file_name == key`. If another upload finished the file and an image edit swapped the original to a new key while the first upload's write was still in flight, `record_first_original/5` hit the unique constraint, `drop_unfinished_upload` returned `:taken`, `Locations.record_all/2` became a no-op, and the first upload returned `{:ok, file}` while leaving the pre-edit bytes orphaned at the old served key (the same leak PR #1133 closed for `restore_missing_file/6`).
2. `store_first_original/5` called `record_placement/2` before `record_first_original/5` verified the file still existed and was unedited — needlessly touching/enqueuing reconciliation on a deleted file, overwriting an edited file's placement, or downgrading a complete winner's `placed_revision` when the first upload was incomplete.

**Fix:** Passed `key` into `drop_unfinished_upload/2` to distinguish `%FileInstance{file_name: ^key}` (`:taken`) from another original key (`:edited`). On `:edited`, `edited_during_upload/2` cleans up `key` via `delete_stored_objects([key], ignore_uploads_of: [file.uuid])` and returns an error. Moved `record_placement/2` into `record_first_original/5` (and on `:taken` only when `complete?` is true, after `Locations.record_all/2`).

### IMPROVEMENT - MEDIUM: `Locations.keep_only/2` ran two separate queries (`SELECT` then `DELETE`) (fixed)

`Locations.keep_only/2` first ran `SELECT DISTINCT i.file_uuid` and then ran a separate `delete_all/1`. A location row inserted between the two statements would be deleted without its `file_uuid` being returned for `mark_placement_stale/1`.

**Fix:** Replaced the two queries with a single atomic `DELETE ... RETURNING` (`from(..., select: i.file_uuid) |> repo().delete_all()`) followed by `Enum.uniq/1`.

### IMPROVEMENT - LOW: Unnecessary pre-write `HEAD` probes and empty `undo_store/3` transactions in `Manager` (fixed)

1. `Manager.buckets_without/2` sent sequential `file_exists?/2` (`HEAD`) requests to every candidate bucket whenever `keep_existing: true`, even when `min_copies <= 1` and there are no backup buckets — where `servable < min_copies` cannot occur after `store_groups/3` succeeds and `new_only` is never used.
2. When `servable < min_copies` and `undone == []` (every written bucket already held the object or refused `HEAD`), `require_copies/5` still called `Storage.undo_store/3`, taking a DB transaction and directory advisory lock to loop over an empty list.

**Fix:** Gate `buckets_without/4` on `min_copies > 1 or MapSet.size(backups) > 0`, and skip `Storage.undo_store/3` when `undone == []`.

### NITPICK: Duplicate `lock_file_row/2` helper and stale test comment (fixed)

- Removed `lock_file_row/2` in `lib/modules/storage/storage.ex` and reused the existing `lock_row/2` (`:share` / `:update`).
- Updated the stale comment above `"on one bucket of two is served from that one"` in `test/integration/storage/restore_missing_file_test.exs`.

### KNOWN BOUNDARY (left as is): Concurrent `min_copies_on_write >= 2` `undo_store/3` race on the same `file.uuid`

When `min_copies_on_write >= 2` and two concurrent uploads write to the same `file.uuid` before it has an `"original"` row (a first upload racing a duplicate upload in `recreate_file_instances`, or two concurrent `recreate_file_instances`), if one writer stores on bucket B1 and fails on B2 (`servable = 1 < 2`) while the other succeeds on both B1 and B2, the failing writer's `Storage.undo_store(key, [B1], file.uuid)` ignores `file.uuid` in `upload_in_flight?/2` and can delete `key` from B1 if it runs strictly between the winning writer's PUT to B1 and its `FileInstance` insert. The winning writer then records `[B1, B2]` as active locations even though B1's object was removed.

Left as is: preventing this cleanly would require either re-probing every written bucket under the directory lock (adding network I/O under a DB lock on every upload) or cross-node in-flight writer leases. The trigger window is narrow (same new/rowless file, `min_copies_on_write >= 2`, simultaneous partial failure and full success, and undo landing between PUT and DB insert).

## Verification

- Added 5 integration tests in `test/integration/storage/restore_missing_file_test.exs` covering:
  - file edited during its first upload (both accepted and refused write),
  - file deleted or edited during `recreate_file_instances/5`,
  - skipping pre-write `HEAD` probes in `recreate_file_instances/5` when `min_copies_on_write == 1` with no backups.
- Ran `test/integration/storage/restore_missing_file_test.exs`, `test/integration/storage/image_editing_test.exs`, and `test/integration/storage/storage_v205_review_test.exs`: 109 tests, 0 failures.
- Ran `test/modules/storage`: 2 doctests, 545 tests, 0 failures, 17 skipped.
- Ran a multi-connection (non-sandbox) contention check against a local S3 stub (30 rounds each of 4 concurrent first uploads with 40% write failures, 3 concurrent missing-original restores racing a delete, and 3 concurrent lost-object restores racing an edit key swap): 0 crashes, 0 orphans, 0 missing originals, 0 answered-gone files.
- Ran `mix precommit`.
