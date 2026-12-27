# Release review for 3.14.0 (Vibe review)

**Range:** `v3.13.0..954360fbd` (3.13.0 was published 2026-12-20; 123 commits, 554 files) · **Reviewed:** 2026-12-27
**Prior review:** `GEMINI_REVIEW.md` (this folder); its findings were fixed in `954360fbd`. This review re-verified those fixes and hunted for new problems: three read-only sub-reviewers on the fix commit (auth/session, storage, tooling/notifications), plus direct checks of the migrations, the sitemap freeze, the console handover and the release state.

## Release state

- `mix.exs` `@version` is still `"3.13.0"` and the CHANGELOG heading is still `## Unreleased` (its lines 1–198 are the 3.14.0 content, and they match the range). The version bump, heading rename and publish are the remaining release steps — not done here; publishing needs an explicit request.
- Migrations V242/V243 read line by line: prefix-validated, `uuid_generate_v7` through `Helpers`, bare index names on CREATE, schema-qualified FK references, re-runnable. The ExpectedSchema overlays are generated; `phoenix_kit_activity_recipients` is in `ModuleOwnedTables` `@core_tables`; the Recipient schema uses `PhoenixKit.SchemaPrefix`. Chain-hash freshness is covered by `phoenix_kit_release_check_test.exs` (green in the suite).
- The current-quarter CHANGELOG rule holds (oldest entry 3.8.0, 2026-11-24 — same quarter); no archive move is due with this release.

## Findings

### BUG - MEDIUM — Own-bucket purge still orphans deep-zoom tile objects; the Gemini HIGH is half-fixed — **fixed in `639c0929c`**

- **Files:** `lib/modules/storage/storage.ex` (`owned_buckets_for_dir/1`, `delete_stored_object/2`, `delete_unreferenced/4`), `lib/modules/storage/tessera_adapter.ex` (`@prefix "_tiles/"`), `lib/modules/storage/services/manager.ex` (`placement_plan/2`)
- The fix commit confirms deletion of system-managed children on a user's own bucket before the bucket row is dropped — but only for keys whose directory's first segment matches a user library's `key_prefix` (`"lib-" <> 12 hex`). Tile and manifest keys live under `_tiles/<file_uuid>/…`; `owned_buckets_for_dir/1` matches the first segment exactly, so it always answers `[]` for them (verified by reading the full path). `delete_stored_object/2` then only tries the site pool, whose answer for a key it does not hold counts as gone; the purge proceeds and `finish_purge` drops the bucket row — leaving every `_tiles/…` object on the user's own bucket with no row, no location and no retry that names that bucket.
- Tiles do reach the user's own bucket: `placement_plan/2` does not filter `owner_uuid`, and `TesseraAdapter` persists under `_tiles/` in every configured bucket.
- Pre-existing gap, but the commit and the CHANGELOG claim both children kinds are confirmed: edit backups (`unedited_*`, whose keys do start with the library prefix) are covered, tiles are not. No test purges a library with tile children on an own bucket.
- Direction: resolve owned buckets through the family rows' `library_uuid`, or special-case the `_tiles/` prefix in `owned_buckets_for_dir/1`.

### BUG - LOW — Doctor's `has_cron_plugin?/1` misses bare-atom plugin entries → false "cron disabled" pass — **fixed in `639c0929c`**

- **File:** `lib/mix/tasks/phoenix_kit.doctor.ex` (`has_cron_plugin?/1`, used by `check_missing_cron/3`)
- `normalize_oban_list/1` is the identity on lists and the matcher only accepts `{plugin, opts}` tuples. A hand-written `plugins: [Oban.Plugins.Cron]` (bare atom, which Oban accepts and runs) together with `cron: false` makes the doctor answer "Oban cron is disabled" and skip the missing-worker comparison entirely — while Oban still runs the explicitly listed plugin (`cron: false` only removes the top-level `:cron` shorthand). A host missing its digest/prune entries then gets a false pass; per AGENTS.md a missing digest entry drops notifications silently.
- Kit-generated configs use the tuple form, so only hand-written configs are exposed. Fix: add a bare-atom clause (`plugin when plugin in [Oban.Plugins.Cron, Oban.Cron] -> true`).

### IMPROVEMENT - MEDIUM — The `confirm_action` guard is bypassable through the legacy event names

- **File:** `lib/phoenix_kit_web/live/users/users.ex` (the `"toggle_user_status"` / `"toggle_user_confirmation"` `handle_event` clauses)
- The fix gates `confirm_action` on `is_boolean(expected)`, but the two backward-compat handlers delegate to the private toggles with `expected = nil`, which falls through the `cond` to an unconditional toggle — no open dialog, no already-changed protection, and a double send toggles back and forth. No template sends these events and `Auth.update_user_status/3` still enforces the rank rule, so this is not an authorization bypass; it is the same hole class as the HIGH finding the commit closed, reachable only by a forged event on an admin's page. Recommend deleting the legacy handlers or routing them through the same `expected_state` gate.

### IMPROVEMENT - MEDIUM — `purge_file` deletes family objects before the row delete that can still refuse

- **Files:** `lib/modules/storage/libraries.ex` (`purge_file/2`), `lib/modules/storage/storage.ex` (`delete_file_data/2`)
- Step 1 deletes the family's objects; step 2 (`purge_row` → `delete_file_completely`) can still refuse with `{:error, :in_use}` when a module table holds an FK RESTRICT to the file. The rows then remain pointing at objects step 1 already deleted — for children this now includes the `unedited_*` backup, the only copy of the unedited original — and every retry repeats the refusal. Pre-existing shape for the parent's own objects; the commit widens the blast radius to all children. `delete_file_completely`'s own transaction does it the safe way (rows first, objects after); `purge_file` could too.

### IMPROVEMENT - LOW / NITPICK

- `reset_user_password/3` still raises `Ecto.NoResultsError` on a concurrently deleted account (`password_update_multi`'s `repo.one!` with `FOR NO KEY UPDATE`, `lib/phoenix_kit/users/auth.ex`) — pre-existing, inconsistent with the `{:error, :no_account}` pattern the same commit applied in `rotate_credentials`/`lock_user`.
- The prefix-safety rewrite of `orphaned_files_query/1` covers the four core checks only; the module/host reference checks in `builtin_file_references/0` and `apply_module_references/3` still use bare-table fragments. A documented open item for feature modules (prefix guide: "Feature modules' own schemas do NOT get the prefix from core"), so not a regression — but a module that does prefix its tables breaks the orphan query on named-schema installs.
- `Prefs.merge/2`'s @doc still describes the pre-fix lost-update race the rewrite fixed (`lib/phoenix_kit/notifications/prefs.ex`).
- Digest soft-disable inherits `telegram.ex`'s permanent catch-all (any unrecognized error for a user-owned bot classifies as permanent) — pre-existing root cause, shared with `DeliveryWorker`; core channels never return `permanent`.
- A magic-link token is burned (the delete autocommits) before `confirm_user_if_needed/1` runs; the new `{:error, :email_changed}` / `:no_account` paths return `:invalid_token` with the valid link already gone. Fail-closed and recoverable.
- The NUL-byte guard exists only on `get_user_by_email_or_username_and_password/3`; `get_user_by_email/1` still passes raw input to Postgres (reached by the magic-link request flows; crashes the handled `start_async` task, not the request).
- `key_rotation.ex`'s moduledoc still says every row is fetched `FOR UPDATE` (module columns and buckets now use `FOR NO KEY UPDATE`); `declared_columns/0` dedup keeps the first declarer's pk; `update.ex`'s `sitemap_enabled_in_db?/1` interpolates the prefix unvalidated (all current paths validate through `PrefixConfig.resolve_prefix`); the Sitemap "Regenerate All" disabled state is UI-only (pre-existing; the event handler is unchanged).

## Verified correct (no findings)

- **Gemini's fixes re-verified:** the `orphaned_files_query/1` subquery rewrite generates SQL character-equivalent to the old fragments (nil handling identical, prefix qualification improved); the exclusive-mark withdrawal runs inside the reset Multi; `confirm_user_from_external_proof/2` returns `{:error, :no_account}` and all callers absorb the new tuples; OAuth/magic-link rotation errors propagate with correct rollback semantics; the cron-entry removal regex handles every updater-written shape (18 tested empirically); `Languages.set_configured_primary/2` opens no nested locks; the request-log repeated-slash patterns redact every token path without over-matching literal steps; key rotation's `FOR NO KEY UPDATE` + prefix validation are sound; the digest worker's unique/period/active-filter changes are correct; `RetryObjectDeleteJob`'s sort+dedup fixes a real dedup defeat (Oban hashes the args list, and the failed-bucket list had no order).
- **Sitemap freeze (PR #1128):** compile-time dispatch through `Sitemap.seo_module/0`, the router recompile hash, and the upgrade-ordering constraint are documented in `dev_docs/plans/2026-12-27-sitemap-freeze.md` and consistent in code.
- **Console handover (PR #1127):** the router is clean of console references; the no-op `WatchdogWorker` until 4.0 and the handover plumbing in key rotation/doctor/update are deliberate and documented.
- **V243 write path:** `record_digest_recipient/2` fails open, logs only the exception module, inserts with `on_conflict: :nothing`; the entry's stored target correctly gets no recipient row.

## Verification

- **Full suite on a fresh database** (`phoenix_kit_test_vibe`, created for this review, dropped after): 104 doctests, 20,044 tests. First run 5 failures, second run (stdin from `/dev/null`) 2 failures — all triaged as environment artifacts, none a release regression:
  - The 3 terminal-detection failures (`PostInstallTest`, `UpdateNoTerminalTest`) came from the background runner's pty on stdin; all pass in a foreground run, and their code paths are untouched by this range.
  - The `ObanCronInsertionTest` failures (2 per run, different tests each run) are async `:stderr` capture cross-talk under full-suite load — captured output visibly mixes several tests' scenarios. The file passes 205/205 in isolation, three times repeated; its only change in this range removes the WatchdogWorker lines. Likely pre-existing flakiness; worth making the file `async: false` or capturing per test. (A storage sub-reviewer also saw one unattributed flake in 1 of 7 runs, not reproduced since.)
- `mix format --check-formatted`: clean.
- Three read-only sub-reviewers ran their areas' targeted suites green (auth/users ~1,700 tests; storage orphan/purge/e2e ~350 tests; tooling/notification suites).
- Not re-run here: dialyzer, credo, JS tests, `test.browser` (Chromium), `deps.audit`/`hex.audit`/`docs`/`hex.build` — the Gemini review ran them green on this same HEAD, and the publish gate (`mix prerelease`) re-runs them.

## Follow-up fixes (commit `639c0929c`)

Both BUGs were fixed after this review, each with a regression test proven to fail without the fix:

- **Tile chunks on a user's own bucket** — `delete_stored_objects_reporting/2` takes an `:owned_library_uuid` opt, unioned with the directory-based resolution in `delete_unreferenced/5` (a strict superset, so a cross-library shared key keeps its directory answer); `delete_file_data/2` and `delete_file_and_objects/1` pass the family's library, so `_tiles/` keys reach the user's own buckets on the purge and the permanent-delete path alike. New `Storage.owned_buckets_for_library/1`. Two e2e cases in `test/integration/storage/user_bucket_e2e_test.exs` (purge and `delete_file_completely` with a tile child).
- **Doctor bare-atom Cron plugin** — `has_cron_plugin?/1` accepts a bare-atom `Oban.Plugins.Cron`/`Oban.Cron` entry. Case in `test/mix/tasks/phoenix_kit_doctor_test.exs` ("cron: false with a bare-atom Cron plugin still compares the crontab"), plus a control case (no Cron plugin at all still passes).

Post-fix gate: full suite on a fresh database — 104 doctests, 20,048 tests, **0 failures**; `mix format` and `mix credo --strict` clean on the changed files; compile with `--warnings-as-errors` clean.

## Verdict

Content-complete and substantially hardened; no HIGH findings and no deterministic test failure. Both BUGs are fixed in `639c0929c` (see above). The remaining IMPROVEMENT - MEDIUM items (the legacy-event bypass of the `confirm_action` guard, `purge_file`'s objects-before-rows ordering) are pre-existing shapes worth scheduling, not release blockers. Ready for the version bump and the publish gate — the bump, the CHANGELOG heading rename and the publish itself were not done here and need an explicit request.
