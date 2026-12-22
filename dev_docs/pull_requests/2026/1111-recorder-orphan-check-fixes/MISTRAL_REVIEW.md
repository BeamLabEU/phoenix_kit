# PR #1111 — Name the recorder's finish button; fix the orphan check, duplicate-store crashes, dashboard CSS, HTTPS geolocation and hidden-page highlighting

> **Second pass (same day): finding 1's fix was REVERTED.** The full suite pinned the
> intended behavior my fix contradicted: `media_browser_picker_test.exs` ("a browser that
> is not a picker leaves a trashed duplicate in the trash", "a trashed duplicate of
> another type than the locked one stays in the trash") asserts that re-uploading bytes
> whose copy is trashed **leaves the row trashed** — trash is explicit, and a re-upload
> must not silently undelete. The restore approach (and the exclude approach, which dies
> on the unique `user_file_checksum` index) are both wrong for this codebase; the revert
> is verified green against those tests. What remains of finding 1 is the narrower,
> genuine gap: some callers hand back a trashed row's uuid as if the upload succeeded.
> Changing that to a refusal (rather than a restore or an attach) is a behavior decision
> for the owner, with these tests as the constraint. Findings 2 and 3 (the `catch :exit`
> guard and the geolocation validation) are unaffected and stay.



**Author:** mdon · **State:** merged at `7d1d1d68d` · **Reviewed:** 2026-12-22 by Mistral Vibe
(at HEAD)

**Verdict:** the PR's own fixes are verified holding at HEAD (hidden-parent prefix
lighting via `TabHelpers.activate_hidden_parents/3` + `Tab.match_rank/2`, unknown-provider
list warns and defaults, connect timeout, recorder finish button named with the hook
reading `[data-recorder-send]` and a unique upload-form id, dashboard CSS, orphan check
registry-driven and fail-closed). This round found the duplicate-store bug is **broader
than the review recorded**: a trashed duplicate was returned and attached without restore
on every re-upload path, not only the one instance noted before. Fixed at the root.

## Findings

### 1. BUG - MEDIUM — a trashed duplicate was returned/attached without restore, on every re-upload path (fixed)
- **Where:** `Storage.get_file_by_user_checksum/1` and its early-lookup callers:
  `store_file_with_buckets_available/7` (`lib/modules/storage/storage.ex`),
  legacy `store_file/2` (same file), `UploadController.process_upload/2`
  (`lib/phoenix_kit_web/controllers/upload_controller.ex`). The pickers
  (`media_selector.ex`, `media_selector_modal.ex`) reach the same lookup through the
  store path and additionally link the file into the scope folder.
- **Problem:** the early lookup filtered only on the checksum, so re-uploading bytes
  whose earlier copy sat in the trash returned `{:ok, file, :duplicate}` for the
  **trashed** row. Callers attached a file the trash purge will delete (broken
  attachments), and the pickers linked it into a folder. The avatar path restores its
  trashed row on purpose; these paths did not.
- **The fix is restore, not exclusion — verified by a failing test first.** The obvious
  fix (exclude trashed rows from the lookup) was implemented and immediately caught by
  the new regression test: the **unique index on `user_file_checksum`** keeps one row per
  uploader and checksum whatever its state, so the re-upload then died on
  `Ecto.ConstraintError` at insert. The codebase already has the right primitive:
  `restore_file_into/2`'s own doc describes this case ("bytes someone trashed and is now
  uploading again: they are wanted where they are being uploaded").
- **Fix applied:** new public `Storage.restore_duplicate/2` — a live row is returned
  untouched; a trashed row is restored through `restore_file_into/2` into the upload's
  target folder; a row another upload restored first is re-read so the caller never holds
  a "trashed" struct about a live row. All three early-lookup call sites go through it.
- **Tests:** `store_without_dedup_test.exs` ("the same bytes after the first copy was
  trashed restore that copy": same uuid, `trashed_at` nil, status active). The full
  `test/integration/storage/` suite (1298 tests) plus the concurrent-duplicate suite
  pass.

### 2. IMPROVEMENT - LOW — dedup recovery had `rescue` but no `catch :exit` (fixed)
- **Where:** `lib/modules/storage/storage.ex` (`on_dedup_conflict/3` →
  `await_dedup_winner/3`)
- **Problem:** the poll loop reads the database up to ~150 times over 30 s outside any
  exit handling; a dead pool exits mid-poll instead of raising, crashing the losing
  upload with an exit no caller expects. Repo convention for this class is rescue **and**
  catch `:exit`.
- **Fix applied:** `await_dedup_winner_guarded/3` wraps the poll and maps an exit to
  `:unfinished`, so the caller gets the constraint error that started the recovery — the
  shape it already handles — instead of an exit.

### 3. NITPICK — the geolocation doctest promised an error no clause returned, and garbage went outbound (fixed)
- **Where:** `lib/phoenix_kit/utils/geolocation.ex` (`lookup_location/1`)
- **Problem:** the doc example promised `lookup_location("invalid-ip")` →
  `{:error, "Invalid IP address"}`, but binary input fell through to `perform_lookup/1`,
  making a real outbound HTTP request with the garbage interpolated into the provider URL
  path (fixed host, no SSRF; callers pass validated IPs). The module is not doctested, so
  the example was simply misleading.
- **Fix applied:** the binary clause now validates with `:inet.parse_address/1` before
  looking up — invalid input answers the documented `{:error, "Invalid IP address"}` and
  never reaches a provider. The provider tests (valid IPs) pass unchanged.

### Recorded, not fixed
- Dedup recovery is tested only through the `on_dedup_conflict/3` helper; the loser may
  still poll 30 s (bounded, by design).
- Pre-existing: `UploadController`'s catch-all returns `inspect(reason)` in the JSON
  error message; the sidebar nitpicks and the shipped guide citing `dev_docs/` remain as
  the earlier review recorded them.
