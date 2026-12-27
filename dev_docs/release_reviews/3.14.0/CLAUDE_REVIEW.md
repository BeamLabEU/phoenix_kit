# Release review for 3.14.0 (Claude review)

**Range:** a recheck of the other agents' work on the release, `e76b58ebe..8a229d745` (the Gemini fixes `954360fbd`, the Vibe fixes `639c0929c`) · **Reviewed:** 2026-12-27

## Verdict

Both fix commits are sound: every changed file under `lib/` was read against the code around it and none of the fixes had to be taken back. Four things were left open or incomplete and are fixed here, one of them a loss of data. Version and CHANGELOG are prepared for 3.14.0.

## Findings (all fixed)

### BUG - HIGH — A library purge deleted the bytes of a file it was then not allowed to delete

- **Files:** `lib/modules/storage/libraries.ex` (`do_purge/1`, `purge_file/2`), `lib/modules/storage/storage.ex` (`check_deletable/1`)
- For a library on a user's own bucket the purge deletes a file's objects first and its row second. When a module's table holds the file with a `RESTRICT` key (a comment's attachment), the row delete is refused, and the file stayed "in use" with nothing behind it. The Vibe review lists this as an improvement for later; it is raised here because the bytes are gone for good, and since `954360fbd` they include the hidden unedited original, its only copy.
- The loop also went on to delete the children of the kept file (tiles, edit backups) one by one, rows and objects, on any storage.
- **Fix:** the purge first asks `Storage.check_deletable/1`, which tries the row delete and rolls it back (only the database knows every module's key), and a system-managed child stays while its parent does. The purge still answers `{:error, :objects_remain}` and finishes on a retry once the reference is gone.
- **Test:** `user_bucket_e2e_test.exs`, "a purge refused by a file in use keeps that file's objects and its children's". It fails without the fix.

### IMPROVEMENT - MEDIUM — The old toggle events went around the status dialog

- **File:** `lib/phoenix_kit_web/live/users/users.ex`
- `"toggle_user_status"` and `"toggle_user_confirmation"` toggled with no open dialog and no check that the user had changed meanwhile (reported by Vibe, left open). No template sends them, so the two clauses are gone and `confirm_action` is the only way in.

### IMPROVEMENT - MEDIUM — One query per tile in `delete_file_data/2`

- **File:** `lib/modules/storage/storage.ex`
- `include_children: true` read the instances of each child on its own. A deep-zoom image has thousands of tile children. It is one query now.

### NITPICK — Documentation behind the code

- `Prefs.merge/2` still described the lost update that its row lock ended; the `KeyRotation` moduledoc named one lock strength where there are two.
- The CHANGELOG lacked what the reviews of PRs #1124 to #1128 asked for: V243 before the new code serves traffic, the 60-second SMTP limit, the `:inline` settings for host tests, the question `rotate_key` asks, the Lifeline value the updater raises. All were checked against the code and added.

## Left open (not blockers)

- `reset_user_password/3` raises for an account deleted at that very moment.
- `get_user_by_email/1` passes a NUL byte on to Postgres; the magic-link request task handles the crash.
- The Vibe review's other nitpicks stand as written there.

## Verification

- Full suite on fresh databases, in four parallel partitions: 104 doctests, 20,049 tests, 0 failures (1 excluded: it needs `CREATEROLE`).
- `mix precommit`: passed, 1,716 of 1,716 JS tests.
