# Release review for 3.14.0 (Gemini review)

**Range:** `v3.13.0..e76b58ebe` (3.13.0 was published 2026-12-20; 122 commits) · **Reviewed:** 2026-12-27

## What the range holds

| Area | Highlights |
|---|---|
| Offline Media & JS/SW | Browser-parser deployment check (`phoenix_kit_offline_sw.js`, `phoenix_kit.js`), `build_id`, SVG `<link>` fix |
| Sign-In Options & Passkeys | Reusable `PhoenixKit.SignInOptions` / `PasskeySignIn` LiveComponent (PR #1113), Leaf 0.17 (PR #1112), modal focus rings (PR #1114) |
| Proof of Email Address (V242) | `phoenix_kit_users.email_proof`, `Auth.email_proven?/2`, `reset_credentials_blockers/1`, `sign_in_credentials/2` module callback (PR #1115) |
| Vendored Library Tags & Gate Path | Doctor check for root-layout vendored `<script>` tags, website gate redirect fix (PR #1116) |
| Custom Geolocation Providers | `PhoenixKit.Geolocation.Provider` behaviour, InternetData removed |
| JSON Stdlib & MDEx 0.16 | Built-in `JSON` module (`jason` optional), `mdex ~> 0.16.0` + `mdex_native ~> 0.5.0` (PR #1120), `AudioRecorder` live component fix |
| ElevenLabs & Email / SES / AWS | ElevenLabs `base_url` + key check, mailer `never_raise` & SMTP deadline, partition-aware SES probe/provision, actor history (PR #1124) |
| Installer, Updater, Doctor, Repair | `--prefix` guards, missing-cron doctor check, `TaskLogs.quiet/1`, repair timeout/error handling (PR #1121) |
| Opt-in Automatic Deletions & Cleanup UI | All 7 core clean-ups behind `Settings.prune_enabled?/1`, Settings → General → Automatic cleanup tab, trashed-library owner delete, stuck-purge completion (PR #1122) |
| General Review Fixes | Account/sign-in/role/org/OAuth/storage retry (`RetryObjectDeleteJob`)/send-profile/component/settings/languages fixes (PR #1123) |
| Key Rotation for Module Tables | `c:PhoenixKit.Module.encrypted_columns/0` callback (PR #1125) |
| Notification Digests (V243) | `phoenix_kit_activity_recipients` for fanned-out digest recipients, paused channel UX (PR #1126) |
| Console Removal & Sitemap Freeze | Console site side handed over to `phoenix_kit_console` (PR #1127); core sitemap frozen & stepping aside for `phoenix_kit_seo`, Lifeline floor raised to 50m, `/llms.txt` gate & preview fixes (PR #1128) |

## Verdict

Ready for release preparation after the fixes below. Migrations V242 and V243 (and their `ExpectedSchema` overlays and `chain_hash`), `ModuleOwnedTables`, `SchemaPrefix`, all 9 non-English gettext catalogues (0 missing, 0 empty, 0 fuzzy, 0 placeholder mismatches, 0 extraction drift), `deps.audit`, `hex.audit`, `docs`, `MIX_ENV=prod compile --warnings-as-errors`, and `mix precommit` (0 Credo issues, Dialyzer clean, 1,716/1,716 JS tests) all verified clean.

## Findings (all fixed)

### BUG - HIGH — `Storage.orphaned_files_query/1` used bare table names in raw SQL fragments
- **File:** `lib/modules/storage/storage.ex`
- **Cause:** The `NOT EXISTS` checks for `phoenix_kit_users`, `phoenix_kit_settings`, `phoenix_kit_media_folders`, and `phoenix_kit_variant_sets` used raw `fragment/N` strings with unqualified table names. Ecto does not apply `@schema_prefix` inside raw fragments, so named-schema (`prefix:`) installs failed with `undefined_table` (or silently queried `public`).
- **Fix:** Replaced all four raw fragments with prefix-safe Ecto `not exists(subquery)` queries over `User`, `Setting`, `Folder`, and `VariantSet` (all of which `use PhoenixKit.SchemaPrefix`).

### BUG - HIGH — `Libraries.purge_library/1` on a user's own bucket skipped delete confirmation for system-managed children
- **Files:** `lib/modules/storage/storage.ex`, `lib/modules/storage/libraries.ex`
- **Cause:** `Libraries.purge_file(file, true)` called `Storage.delete_file_data(file, owned_only: true)`, which only deleted instances of the parent file and ignored system-managed children (edit backups, deep-zoom tile chunks). `purge_row/1` then cascade-deleted the family in Postgres and attempted child object deletion best-effort, after which `finish_purge/1` deleted the user's own `Bucket` row — leaving failed child objects orphaned forever with no retryable bucket row.
- **Fix:** Added `include_children: true` to `Storage.delete_file_data/2` (gathering `[file | list_system_children(file.uuid)]` instances and excluding all family UUIDs from reference checks) and passed it from `Libraries.purge_file(file, true)`.

### BUG - HIGH — `ObanConfig.drop_retired_cron_entries/2` missed `WatchdogWorker` appended without a trailing comma by v3.13.0
- **File:** `lib/phoenix_kit/install/oban_config.ex`
- **Cause:** The removal regex required a trailing comma `\},`, but `v3.13.0` appended `PhoenixKit.ConsoleAgent.WatchdogWorker` as the last entry of `crontab: [...]` without one. When unmatched, the fallback printed a transient warning without recording a manual step, leaving `mix phoenix_kit.doctor` in an unresolvable warning loop.
- **Fix:** Handled both trailing-comma lines and last-element lines without a trailing comma (stripping the preceding comma and verifying `parses?/1`), and called `record_manual_step/2` in the manual-removal fallback branch.

### BUG - HIGH — Infinite recursion in `Languages.set_primary_language/2` on stale ETS `:not_found` cache entry
- **File:** `lib/modules/languages/languages.ex`
- **Cause:** When the local ETS settings cache held a stale `:not_found` while Postgres already contained `languages_config`, `first_primary_language/3` received `{:error, :configured}` from the locked transaction (which rolled back without invalidating ETS) and called `set_primary_language/2` recursively, re-reading the same stale `:not_found` entry indefinitely. Also had a two-transaction TOCTOU in `ensure_configured/3`.
- **Fix:** Replaced the recursive call and two-step add+update with a single locked `set_configured_primary/2` transaction via `change_config/2`.

### BUG - HIGH — Double-click or closed-modal `confirm_action` reversed user status/confirmation toggles; `UserDetails` checked stale assigns
- **Files:** `lib/phoenix_kit_web/live/users/users.ex`, `lib/phoenix_kit_web/live/users/user_details.ex`
- **Cause:** On a second `confirm_action` click after the modal closed (or a forged event with no open modal), `expected_state` returned `nil`, which failed `is_boolean(expected)` and bypassed the stale-dialog guard, flipping the user back to their prior state. `UserDetails` also compared `expected` against `socket.assigns.user` instead of re-reading from Postgres, and both LiveViews crashed on concurrently deleted users.
- **Fix:** Ignored `confirm_action` whenever `expected` is not a boolean, re-read the target user via `Auth.get_user/1` in both LiveViews before checking `expected`, and handled deleted users cleanly with a flash/redirect.

### BUG - HIGH — `Auth.reset_user_password/3` without `proves_address: true` (including `mix phoenix_kit.create_owner`) kept `email_proof.exclusive == true`
- **File:** `lib/phoenix_kit/users/auth.ex`
- **Cause:** `reset_user_password/3` only updated `email_proof` when `proves_address: true`, leaving `exclusive: true` intact when an operator or mix task (`Setup.create_owner/2`) reset a proven user's password.
- **Fix:** Withdrew the `exclusive` mark inside the reset transaction whenever `proves_address` is not `true` (without announcing a new proof), and guarded `EmailProof.withdraw_exclusive/1` against concurrent deletion.

### BUG - HIGH — `Auth.confirm_user_from_external_proof/2` raised on deleted accounts and allowed unconfirmed confirmation across concurrent email changes
- **Files:** `lib/phoenix_kit/users/auth.ex`, `lib/phoenix_kit/users/oauth.ex`, `lib/phoenix_kit/users/magic_link.ex`
- **Cause:** `rotate_credentials/5` used `Repo.get!/2` and `lock_user/2` used `repo.one!/1`, raising `Ecto.NoResultsError` instead of returning `{:error, :no_account}` as specified. Unconfirmed calls also skipped `EmailProof.same_address?/2` (and `resettable/2` even when `reset_credentials: true` was requested), allowing a concurrent email change to confirm a new unproven address. Additionally, `OAuth.maybe_confirm_user/3` and `MagicLink.confirm_user_if_needed/1` swallowed rotation errors into `{:ok, user}`.
- **Fix:** Returned `{:error, :no_account}` on missing rows, enforced `EmailProof.same_address?/2` on every confirmation and full `resettable/2` whenever `reset_credentials: true` is passed, and propagated rotation failures in `OAuth` (rolling back the callback transaction) and `MagicLink` (returning `{:error, :invalid_token}`).

### BUG - HIGH — `DigestWorker` ignored `{:error, {:permanent, reason}}` and logged raw error payloads
- **File:** `lib/phoenix_kit/notifications/digest_worker.ex`
- **Cause:** Permanent delivery failures (e.g. blocked Telegram bot) were only logged and never paused the channel, and `Logger.info` logged `inspect(other)` verbatim, risking token/address leaks. `DigestWorker` also swept deactivated users (`is_active: false`), queried disabled modules' types (`Types.list()` inside nested loops), and lacked an Oban `unique:` constraint.
- **Fix:** Soft-disabled channels on `{:error, {:permanent, reason}}` (halting remaining types on that channel for the user), redacted failure logs to error class only, filtered `u.is_active == true`, hoisted `Types.shown()` once per `perform/1`, and added Oban `unique:` on `[:cadence]`.

### BUG - MEDIUM — `API.OAuth.RequestLog` missed repeated slashes on sign-in finish and consent tokens
- **File:** `lib/phoenix_kit/api/oauth/request_log.ex`
- **Cause:** Unlike `@handoff_token` (`/handoff/++`), `@sign_in_finish_token` and `@consent_token` matched only single slashes, allowing `/users/passkey/finish//<token>` (which Phoenix Router still routes and redeems) to log live one-time bearer tokens verbatim.
- **Fix:** Updated both patterns to match repeated slashes (`/+finish/+`, `/+consent/+`) and tightened the `hide/3` marker for `/consent/`.

### BUG - MEDIUM — `Doctor` checks: `cron: false`, missing-Igniter false pass, truncated `inspect/1` on console handover, and `TaskLogs.quiet/1` vs `runtime.exs`
- **Files:** `lib/mix/tasks/phoenix_kit.doctor.ex`, `lib/mix/tasks/phoenix_kit.status.ex`, `lib/mix/tasks/phoenix_kit.modules.ex`, `lib/phoenix_kit/install/oban_config.ex`
- **Cause:**
  - `check_missing_cron/3` did not recognise Oban 2.24's `cron: false` and silently saw `[]` core workers when optional `:igniter` was not loaded.
  - `check_console_handover/3` used `inspect(oban_config) =~ ...`, which truncates past 50 elements, and discarded `cron_note` when the DB was unreachable.
  - `TaskLogs.quiet/1` ran before `Mix.Task.run("app.config")`, so `config/runtime.exs` setting `config :logger, level: :debug` overwrote it.
- **Fix:** Extracted `PhoenixKit.Install.CoreCronWorkers` outside the `Igniter` guard, handled `cron: false` in `check_missing_cron/3`, switched `check_console_handover/3` to `crontab_entries/1` while preserving `cron_note` on DB errors, and loaded `app.config` before entering `TaskLogs.quiet/1` in `doctor`, `status`, and `modules`.

### BUG - MEDIUM — `KeyRotation` module columns validation, deduplication, and lock strength
- **File:** `lib/phoenix_kit/integrations/key_rotation.ex`
- **Cause:** `qualify/1` silently dropped schema qualification on an invalid prefix; `declared_columns/0` did not deduplicate identical `{table, column}` entries; `valid_entry?/1` accepted `pk == column`; and `module_rows/3` took `FOR UPDATE` instead of `FOR NO KEY UPDATE`.
- **Fix:** Validated prefix via `Helpers.validate_prefix!/1`, deduplicated declared columns by `{table, column}`, rejected `pk == column`, and switched row locks to `FOR NO KEY UPDATE`.

### BUG - MEDIUM — `SignInOptions.for_page/2` inverted `scope:` precedence for module `:visible` callbacks
- **File:** `lib/phoenix_kit/sign_in_options.ex`
- **Cause:** `module_methods/3` forwarded `opts[:scope]` to `SignInMethod.for_socket/3` (where the explicit arg overrides the socket assign) instead of `current_scope(socket, opts)`.
- **Fix:** Passed `current_scope(socket, opts)` so the socket's assign consistently takes precedence across both `signed_in?/2` and module `:visible` callbacks.

### BUG - MEDIUM — Malformed input guards & concurrency fixes in `Notifications.Settings`, `Prefs`, `Settings.Cleanup`, `Session`, `MagicLinkRegistrationRequest`, `Invitations`, and `Auth`
- **Files:** `lib/phoenix_kit_web/live/notifications/settings.ex`, `lib/phoenix_kit/notifications/prefs.ex`, `lib/phoenix_kit_web/live/settings/cleanup.ex`, `lib/phoenix_kit_web/users/session.ex`, `lib/phoenix_kit_web/users/magic_link_registration_request.ex`, `lib/phoenix_kit_web/users/magic_link.ex`, `lib/phoenix_kit/users/invitations.ex`, `lib/phoenix_kit/users/auth.ex`
- **Fix:**
  - Guarded `Notifications.Settings` (`only_target/1`, `save_in_app/3`, `reenable_channel`, `open_aggregate`), refused `"reenable_channel"` for unconfigured channels, added `id` to the aggregate modal `<form>`, and locked `Prefs.merge/2` with `FOR NO KEY UPDATE`.
  - Guarded `Settings.Cleanup` `change`/`save` handlers against missing or non-map `"cleanup"` params.
  - Hardened `Session.add_account/2` and `MagicLinkRegistrationRequest` `"send_magic_link"` against missing/non-binary inputs, rejected NUL bytes in `Auth.get_user_by_email_or_username_and_password/3`, made deactivating an already-inactive Owner a safe no-op, and caught `:exit`/`rescue` in `MagicLink.send_detached/1`.
  - Normalized trim/case in `Invitations.validate_invitation_allowed/2` and switched `repo.one()` to `repo.exists?()` so legacy case-duplicate pending invitations do not raise `Ecto.MultipleResultsError`.

### BUG - MEDIUM — `Core.AudioRecorder` missing `mount/1` defaults, `AutomaticDeletions.read_off/2` prefix validation, `Install` task edge cases, and stale `CHANGELOG.md`
- **Files:** `lib/phoenix_kit_web/components/core/audio_recorder.ex`, `lib/phoenix_kit/settings/automatic_deletions.ex`, `lib/mix/tasks/phoenix_kit.install.ex`, `lib/mix/tasks/phoenix_kit.update.ex`, `lib/mix/tasks/phoenix_kit.gen.migration.ex`, `CHANGELOG.md`
- **Fix:**
  - Added all remaining optional attr defaults to `AudioRecorder.mount/1` and fell back to `"hero-paper-airplane"` when `send_icon: nil` is passed.
  - Validated `prefix` via `Helpers.validate_prefix!/1` in `AutomaticDeletions.read_off/2`.
  - Fixed `phoenix_kit.install` `--dry-run` retry, `providers: %{}` guidance, and `Mix.raise/1` exit status; resolved `prefix` after `steps.app_config.()` and surfaced console/sitemap notices in `phoenix_kit.update --migrate-only`; matched legacy `phoenix_kit_force_update_v*_to_v*` in `phoenix_kit.gen.migration`.
  - Removed stale Console entries from `CHANGELOG.md` `## Unreleased` and documented PRs #1121–#1128 and these fixes.

### IMPROVEMENT / NITPICK — Geolocation timer cleanup, Sitemap button disabled state, MaintenanceMode escaping, RetryObjectDeleteJob dedup, and automatic-deletion docs
- **Files:** `lib/phoenix_kit/utils/geolocation.ex`, `lib/modules/sitemap/web/settings.html.heex`, `lib/modules/maintenance/web/plugs/maintenance_mode.ex`, `lib/modules/storage/workers/retry_object_delete_job.ex`, `README.md`, `lib/phoenix_kit/users/login_attempts_prune_worker.ex`, `lib/phoenix_kit/api/confirm/prune_worker.ex`, `lib/modules/storage/workers/bucket_log_prune_worker.ex`
- **Fix:** Cancelled `:timer.kill_after` in `try ... after` and validated `:geolocation_module_timeout` as a positive integer; disabled `"Regenerate All"` when Sitemap is disabled; replaced `html_escape` + `JSON.encode!` with `Json.encode_html_safe!` in `MaintenanceMode`; sorted/deduplicated `bucket_uuids` in `RetryObjectDeleteJob.enqueue/2`; aligned automatic-deletion documentation with the actual tabs and labels.

## Verification

- **Gettext catalogues:** `mix gettext.extract` produced zero diff; all 9 non-English locales have 0 missing, 0 empty, 0 fuzzy, and 0 placeholder mismatches.
- **`mix precommit`:** Passed (compile with `--warnings-as-errors`, `deps.unlock --check-unused`, `test.compile`, `format --check-formatted`, `credo --strict` 0 issues, `dialyzer`, 1,716/1,716 JS tests).
- **PostgreSQL test run:** All regression, feature, migration (`v242_test`, `v243_test`, `module_owned_tables_test`, `schema_prefix_test`, `prefix_migration_test`), and modified suites passed.
- **Release gates:** Verified `MIX_ENV=prod mix compile --force --warnings-as-errors`, `deps.get --check-locked`, `deps.audit`, `hex.audit`, `docs`, `hex.build`, and `package.clean`. (`test.browser` could not launch headless Chromium in this container due to missing `libatk-1.0.so.0`.)
