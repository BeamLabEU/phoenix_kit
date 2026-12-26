# PR #1118 review

- **Title:** Store the sitemap in the database, add IndexNow, harden the console agent, fix site-upgrade findings
- **Author:** mdon (regular contributor)
- **Reviewed:** 2026-12-26, head `d619cadcc`, merged onto `main` `6769b6730` in a scratch worktree
- **Size:** 342 files, about 11,400 added lines outside tests, translations and `dev_docs/`
- **Verdict:** good work, and it merges cleanly. Fix H1 and H2 before a release, and preferably before merging. Nothing was changed on the author's branch.

"Reproduced" means a throwaway test showed it on the merged tree. "Read" means the code path was traced but not run. The author's own reviews (`dev_docs/reviews/2026-12-24-pre-pr-review/`) were read first. Items they settled are repeated only where the consequence looks missed (M3, D1).

## Decision needed

### D1. Automatic deletion stops on existing sites too

Seven clean-up jobs become opt-in: activity, notifications, sign-in attempts, job runs, bucket log, trash and API approvals (`activity_prune_enabled`, `notifications_prune_enabled`, `login_attempt_prune_enabled`, `job_runs_prune_enabled`, `bucket_log_prune_enabled`, `trash_auto_empty_enabled`, `api_approvals_prune_enabled`).

This is a recorded decision (`dev_docs/plans/2026-12-26-design-decisions.md`, DEL1 to DEL6), argued as "an upgrade never starts deleting". The other side is not discussed: a site that deletes today **stops** on upgrade. Tables and storage then grow without limit, and personal data (IP addresses in the activity log, failed sign-ins) stays for ever, so a stated 90-day retention becomes untrue without anyone being told. README and AGENTS.md describe the new state, but nothing announces the change.

Options: keep the jobs on for existing installs and off for new ones, or keep the decision and announce it in the CHANGELOG, `mix phoenix_kit.update` and the doctor.

## BUG - HIGH

### H1. After the upgrade, one broken sitemap source means no sitemap at all (reproduced)

`lib/modules/sitemap/generator.ex`, `verdict/3`. A build with any failed source is refused, so that a bad build never replaces a good one. Right after the upgrade there is no good one. On `main` a source that raises is logged and left out, and the rest is served. Now `/sitemap.xml` answers 503 until that source is fixed, and "Regenerate" does not help because `allow_empty` does not bypass failures.

Reproduced: a source that raises, no published generation, both build calls return `{:sources_failed, …}`, status 503.

**Fix:** when nothing is published yet, publish the partial build and keep the warning on the admin page and in the doctor.

### H2. On several servers, a sitemap can be built from old settings and published to all of them (read)

`lib/modules/sitemap/scheduler_worker.ex`, `generator.ex`, `lib/modules/crawlers/crawlers.ex` `refresh_sitemap/0`. A settings write clears only the writing server's cache; the others keep the old value for up to five minutes ("Limits" in `settings/events.ex`). The rebuild is queued at once and any server may run it. An admin turns on noindex on A, B builds with noindex still off, and every server then serves the full URL list until the next scheduled build, 24 hours by default. The same applies to source switches, exclude patterns and `site_url`. Single-server sites are not affected.

**Fix:** drop the executing server's cached copy of the settings the build reads, before the build starts.

## BUG - MEDIUM

### M1. A full notice outbox rolls back the host's own transaction (reproduced)

`lib/phoenix_kit/console_agent/notices.ex`, `enqueue/2` and `put_event/2` leave `Items.update_settings/2` with a `throw` inside `repo.transaction`. When the host calls `ConsoleAgent.notify/2` inside its own transaction, the outer one is marked as failed. `notify` answers a normal `{:error, :outbox_full}`, and the host's transaction then ends as `{:error, :rollback}`. A console outage can therefore discard business writes. The `:unchanged` race does the same while answering `:ok`. `notify/2` can also raise on a database error, although its spec returns tuples.

**Fix:** return a tagged "no change" value instead of throwing. Turn raises and exits into `{:error, :unavailable}`.

### M2. A refused notice is sent again for ever (reproduced)

`notices.ex`, `settle`, `unchanged?/2`, `hurry/1`. A refusal marks the key unknown, so the next `notify/2` queues it again and brings the check-in forward to 15 seconds after the last one. The guide invites calling `notify/2` on every poll. Reproduced: five polls gave five sends of one blocked notice, each scheduled about 14 seconds ahead, against the console's requested 60.

**Fix:** remember the refused text and treat the same text as unchanged for a back-off period.

### M3. `mix phoenix_kit.update --prefix X` overwrites a configured prefix before checking X (read)

`lib/phoenix_kit/install/prefix_config.ex`, called at `phoenix_kit.update.ex:325` and `:794`. A typo, or a copied `--prefix public`, rewrites `config.exs` and `test.exs` to a schema with no installation. The author's review rejected this as rare input; the cost is an app pointed at the wrong schema.

**Fix:** replace an existing prefix only when an installation is found at the new one.

### M4. The update exits 0 when a module's schema version cannot be read (read)

`phoenix_kit.update.ex`, `run_module_migrations/1`. Such a module is printed but not added to `{:module_failures, …}`, so a deploy script continues.

**Fix:** include `MigrationModules.failed/1` in the failures.

### M5. The 60-second SMTP limit can send the same mail several times (read)

`lib/phoenix_kit/mailer.ex`, `within_send_deadline/3`. On expiry core answers `{:delivery_exception, :timeout}`, meaning "may have gone out, do not retry". Two sibling packages retry it: `phoenix_kit_emails` `send_job.ex` (`permanent_failure/1`) and `phoenix_kit_newsletters` `delivery_worker.ex` (`permanent_failure?/1`). A relay that accepts a message but answers slowly can deliver up to 5 or 3 copies.

**Fix:** both packages stop on `{:delivery_exception, _}` and ship first, or core allows a longer limit for background senders.

### M6. Editing an admin note sends the user a notice they cannot switch off (reproduced)

`lib/phoenix_kit/users/auth.ex`, `update_admin_note/3` logs the new action `user.note_updated`. It is missing from `notifications/types.ex`, and from `icon_and_text` and `@account_actions` in `notifications/render.ex`. Reproduced with "Account" notifications off: creating a note sends nothing, editing it sends "User note updated", in English for a German recipient and with no link.

**Fix:** add the action to all three places and the render test, with translations.

### M7. All sitemap sources of a language now share one 60-second limit (read)

`generator.ex`, `do_generate_index/6` always calls `collect_all_entries/2`, and `collect_multilingual_entries/3` gives each language one 60-second task for every source together. A timeout there exits the build; the `{:exit, reason}` branch is never reached, because `on_timeout: :kill_task` is not set. A large multilingual site that built before can fail every time.

**Fix:** remove the limit (the job has its own, 50 minutes) or reuse the entries already collected per module.

### M8. A failed read of anything except a source publishes a wrong sitemap (read)

`domain_mode.ex` `domains/0` returns `[]` when the host's provider raises. The build then publishes only the default host, and `store.ex` `switch/6` deletes the other hosts' pointers, so those domains serve the default host's URLs until the next good build. A failed noindex read (`crawlers_no_index?/0`) counts as "off".

**Fix:** report these failures to the build, as source failures are.

### M9. Switching the sitemap on does not start its daily schedule (read; also on `main`)

`sitemap.ex`, `enable_system/0`. The only callers that schedule are the boot task, the schedule switch and the chain itself, and `disable_system/0` cancels the chain. It matters more now, because a job is the only thing that refreshes the sitemap.

**Fix:** call `SchedulerWorker.ensure_scheduled/0` when the module is switched on.

### M10. A module callback that exits stops check-ins from backing off (read)

`console_agent/items.ex`, `declare/0`, `module_items/1` and `safe_key/1` have `rescue` but no `catch`; the new `host_items/0` has both. An exit skips the failure bookkeeping, so the next check-in is already due and runs again at once. It also crashes Settings → Console. The module path is the same on `main`.

**Fix:** add `catch` to the three functions.

### M11. A trashed library counts against its owner's quota with no way to free it (read)

`lib/modules/storage/quotas.ex`, `charged/1`, counts trashed libraries "until purged". With automatic emptying off (D1) nothing purges them, and there is no "Delete permanently" action for the owner.

**Fix:** an explicit purge action for the owner.

### M12. A half-finished library purge stays stuck (read)

`lib/modules/storage/libraries.ex`, `purge_due?/3` and `queue_expired_purges/2` ignore `settings["purging"]`. A purge interrupted before the upgrade is never resumed while automatic emptying is off, and restoring is refused.

**Fix:** treat `purging` as due in both.

## BUG - LOW

- **L1.** `notices.ex` `remember/3`: open notice keys are never forgotten despite the cap of 200 (reproduced: 300 kept). Keys per order or per user make the link's row grow for good.
- **L2.** `notifications.ex` `record_digest_recipient/2` stamps the row with the entry's time, not its own. A recipient written after the digest has read its window is never counted. Stamp the write time.
- **L3.** `live/notifications/settings.ex`: unticking a type on a paused channel also switches the channel back on. Clear the pause only when something is ticked.
- **L4.** `users/magic_link.ex` `send_detached/1` logs the raw delivery error, which can hold the full address. Use `Mailer.describe_delivery_error/1`.
- **L5.** `integrations/key_rotation.ex`: a declared column that is not migrated yet crashes the rotation (it rolls back safely), and identifiers are not quoted. Check the column and quote the names.
- **L6.** `storage.ex` `delete_stored_object/2` fails when any site bucket fails, so a library on a user's own healthy bucket cannot be purged while an unrelated site bucket is down.
- **L7.** `local_store.ex` `read_enabled/1`: another server can serve a switched-off sitemap again for up to five minutes, because its next poll trusts the cached "true".
- **L8.** `sitemap/web/controller.ex` sends `Cache-Control: public` for an address the password gate lets through, so a CDN may give that copy to others.
- **L9.** `migrations/repair.ex`: a failed second read is reported as a concurrent migration.
- **L10.** `phoenix_kit.doctor.ex`: the adapters Mua, ExAwsAmazonSES, ProtonBridge and Sandbox get a false "needs an API client" finding.
- **L11.** `languages.ex`: `enable_system/1` and the first-configuration branch of `set_primary_language/2` still read and then write without the lock the other paths use.

## IMPROVEMENT - MEDIUM

- The PR does not touch `CHANGELOG.md`. The release entry needs at least D1, the sitemap's move to the database (V243), V244 and the 60-second SMTP limit.

## Checked and found sound

- V243 and V244: prefix handling, idempotence, no clash with V242, table ownership list.
- Sitemap storage: publishing lock, clean-up against a running build, local file handling, no path traversal.
- IndexNow: no request data reaches the outgoing address.
- Last-Owner guard, role editor reads, impersonation refusals, magic-link response time, case-insensitive invitations.
- Console link: consent switches, page authorization, signing and replay protection.
- Key rotation transaction, installer edits, object-delete retry, settings written as one batch.

## Checks

On the PR merged onto `main`:

- Full suite on fresh databases, in four parts: 20,179 tests and 103 doctests, 0 failures, 34 skipped, 1 excluded (it needs a database role that can create roles). The two request-size tests that fail on plain `main` (`api_body_guard_endpoint_test.exs`, `public_api_end_to_end_test.exs`) pass here.
- Compile with warnings as errors, format, credo, dialyzer, unused dependencies and the JavaScript tests: all pass.

**Not checked:** a real multi-server setup, a browser run, a real SMTP relay, and the quality of the new translations. The console's side of notices could not be checked, because the local `phoenix_kit_console` checkout has no notices code.
