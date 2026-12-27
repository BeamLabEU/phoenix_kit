# PR #1123: general review fixes (part of the split of #1118)

- Author: mdon
- Reviewed: 2026-12-27, merged onto `main` at `0f96bc44d` in a scratch worktree
- Head: `7f4f3f811`

Verdict: sound. One defect found and fixed.

## Findings of the #1118 review that belong here

- **M6** (editing an admin note sent a notice that could not be switched off): fixed. `user.note_updated` is in `types.ex`, in `icon_and_text` and in `@account_actions`, and is translated.
- **L6** (a failing site bucket blocked the purge of a library on the user's own bucket): fixed with `owned_only: true`. The site bucket's copy still gets its retry, which needs none of the removed rows.
- **L11** (first language configuration written without the lock): fixed with `Settings.modify_json_setting_with_module/4`; two first writes racing on a missing row are retried once.

## BUG - MEDIUM

### A finished retry blocked a new one for the same object (FIXED)

`lib/modules/storage/workers/retry_object_delete_job.ex` declared `unique: [period: 600, keys: ...]` with Oban's default states, which include `completed`. When a file was deleted, its retry finished, and the same bytes were uploaded and deleted again within ten minutes with the bucket failing again, the new retry was dropped as a duplicate. The page still said that the copy would be removed, and the copy stayed for good.

Only a retry that is still to run (`available`, `scheduled`, `retryable`) now stands in for a new one. Test: `retry_object_delete_test.exs`, "a finished retry does not stand in for a new one of the same object" (fails without the fix).

## Not changed

- NITPICK: saving an admin note without changing its text still logs `user.note_updated` and notifies the person.
- Known and named in the PR: purging a library on the user's own bucket confirms only the file's own objects before its row goes, so the hidden backup of an edited image can be left behind when its deletion fails. This was so before the PR.

## Checked and found sound

- Last-Owner guard: taken before the per-user locks in the status change and the deletion, the same order as role removal, so no lock cycle.
- `update_settings/2` as one transaction: the error shapes match `update_settings_batch/2`; a submitted "false" now keeps an OAuth provider off.
- A deleted integration's history entry holds no value (`secret_row?/1`).
- The orphan query covers every setting that holds a file uuid.
- `PhoenixKitComments.precheck_create/5` has existed since comments 0.2.5, so the note composer needs no newer release.
- The two "/apiary" tests that failed on `main` pass.

## Checks

The tests the PR adds or changes: 421 tests, 0 failures (tests tagged `:requires_createrole` are excluded here). Compile with warnings as errors, format, credo and dialyzer pass. The full suite runs once, on all the split PRs together.
