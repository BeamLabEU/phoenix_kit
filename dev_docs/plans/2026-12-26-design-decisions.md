# Design decisions, 2026-12-26

The open design and product questions left over from the PR-review round of
#1118 (P1–P5) and from the general review of core (26 entries marked for the
owner). Each was checked against the code first, put to the external panel in
one brief (items D1–D30 below; P3 is D15), and decided on the arguments rather
than the count of votes, taking the smallest change that settles it and, when
close, the safer and more reversible one. Items that need a schema change, are
hard to undo, or change a contract every module depends on are not built: they
are listed under "For the owner".

**Panel:** codex, agy, grok, vibe and kimi each answered the whole brief, each
on its own scratch copy of the repository (no seat edited the live tree; zai
and m2 were not asked). Verdicts were near-unanimous on D1–D5, D10–D25 and
D27–D29; the split items are argued below.

## Built

| # | Question | Decision |
|---|---|---|
| D1 | Two Owners deactivating or deleting each other could both pass the last-Owner check (unlocked count). | Take the `phoenix_kit_last_owner_guard` advisory lock first in the deactivate and delete transactions, unconditionally (codex: an "only when the target is Owner" check is itself racy), then the row lock, then count. |
| D2 | Two concurrent language changes lost one (read, edit in memory, write). | `Settings.modify_json_setting_with_module/4`: read under the history row lock, apply the change, write, one transaction. Every Languages mutator goes through it. |
| D3 | Language, personal-provider and organization writes recorded no actor. | `opts \\ []` on every mutator (arities unchanged), forwarded to the settings writers; the LiveViews pass `actor_uuid:` and `source: "settings"`. |
| D4 | `update_settings/2` wrote key by key: one failure left the others committed. | Through `update_settings_batch/2` (one transaction); the `{:ok, _} \| {:error, msg}` shape is kept. |
| D5 | Deleting a setting recorded no history. | Delete under `History.lock_current/1`, record a `setting.changed` entry with `to: nil, deleted: true` (restricted values withheld), `opts` for the actor. No schema change: history is activity rows. |
| D6 | `hidden_admin_tabs` ignored a string entry, a typo atom and a non-list in silence. | Warn at boot for each, never raise (codex, agy): hiding is cosmetic, and failing a deploy over a sidebar entry is worse than the bug. grok, vibe and kimi preferred raising, as the workspace docs claim; the docs are wrong, not the code (follow-up below). A non-list no longer crashes `Enum.filter`. |
| D7 | `Manager.delete_file/2` answered `:ok` when any one bucket deleted, so a failing second bucket kept an object no row names. | `:ok` only when every bucket answered `:ok`, else `{:error, {:partial, bucket_names}}`; no enabled bucket is `{:error, :no_buckets}`. The retry machinery (codex: B) is for the owner, see below. |
| D8 | A fan-out recipient on a digest cadence got nothing: the digest counts stored rows by `target_uuid`, and fan-out recipients are in none. | Interim, no schema: a fanned-out recipient's digest cadence is delivered immediately (inbox row and channels); the entry's own stored target keeps its digest. codex warned this can flood a member of a busy project; agreed, and that is why the real fix (a recipient-keyed pending store) goes to the owner. Today the alternative is silent loss. |
| D9 | `rotate_key` re-encrypts core rows only; ciphertext a module keeps in its own tables (console identity key, photos logins) is unreadable after the restart. | The task lists installed non-core modules, says what is not rotated, and asks before rotating (`--yes` for scripts); `encrypt_value/1` documents it. The `encrypted_columns` callback is a cross-repo contract, for the owner. |
| D10 | The email channel switched itself off for good on a permanent failure, invisibly. | Both (agy's C): email never soft-disables (a missing address or a blocked recipient drops that one delivery: new `{:dropped, reason}` verdict), and the settings page shows a channel paused by any other channel, with its reason and a "Turn back on" button; saving the channel's types clears the pause too. |
| D11 | The in-app master switch greyed and locked the external channel cells, which routing ignores. | Model B as documented: the master greys only the in-app cells. |
| D12 | gen_smtp reads replies with a fixed 20-minute timeout, and the new-login alert is sent inside the sign-in request. | An SMTP send runs under an overall deadline (`:smtp_send_timeout`, 60 s) and reads as `{:delivery_exception, :timeout}` on expiry (may have gone out); the welcome and delivery workers get an Oban `timeout/1` above it. The login alert moves off the request to `PhoenixKit.TaskSupervisor` (agy: a reverse proxy cuts the sign-in at 30–60 s anyway, so a synchronous alert under a stalled relay breaks sign-in; the in-app notice and activity entry stay synchronous). |
| D13 | A send through a chosen connection could be queued, and the queue re-sends through the default connection. | `deliver_via_integration/3` never offers to the queue (as `skip_queue: true`); `deliver_email/2` through the default connection still does. |
| D14 | `status` and `update` said "up to date" when the database is ahead of the code. | Core gets the ahead-of-code state modules have: red in the tree, its own Next line, `--exit-code` fails; update writes nothing and says so. |
| D15 (P3) | A raise before the adapter call (interceptor, queue offer, credential read) read as "may have gone out", so the welcome email was cancelled. | New `{:not_sent, mod}` for a raise before the hand-off; `{:delivery_exception, _}` stays for a raise inside or after it. No consumer outside core matches the old tuple. |
| D16 | The notification email channel retried an ambiguous send (duplicate mail). | `{:delivery_exception, _}` drops the delivery (at most once); `{:not_sent, _}` is transient. |
| D17 | The magic-link email and page said 15 minutes whatever the lifetime. | `{{expiry_minutes}}` in the email, `%{minutes}` on the page, translated in every locale (pl/ru/uk use the abbreviation, so no plural form is needed). |
| D18 | A production host on Swoosh's Local adapter logged every auth mail's body (reset and sign-in links) at warning. | The body and address are printed only on a development server; elsewhere one line says the mail was not delivered. Returning an error instead (B) would change what auth pages show: not done. |
| D19 | Auth emails reached tracking as `user_notification` with no account. | The real template name and the recipient's uuid. |
| D20 | The magic-link request answered after ~100 ms for an unknown address and after the relay round trip for a known one. | The mail is sent from its own task once the token is stored, and both branches answer no sooner than a floor (`:magic_link_response_floor_ms`, 400 ms) after the submit. codex marked it for the owner; the visible effect is a 400 ms wait on a page that already shows a spinner, so it was built. |
| D21 | `update --force` wrote a migration that re-applies nothing and stays in the host forever. | `--force` is still accepted; on a current database it writes nothing and points at `mix phoenix_kit.repair`; help text updated. |
| D22 | `gen.migration` read the installer's file as V1 and wrote a v1_to_vN file on a current database. | With only the installer's file it writes nothing and points at `mix phoenix_kit.update`; `update --no-start` stops when the database does not answer instead of falling back to that guess. |
| D23 | A database error during `repair` read as "not installed" (or as a missing comment `--adopt` would stamp). | `{:query_failed, reason}` from the probe, refused with its own message. |
| D24 | Sitemap, llms.txt and IndexNow ignored the website password gate. | Sitemap files, the HTML sitemap and llms.txt answer 404 to a client the gate stops (`API.Auth.gated?/2`, as the public API); IndexNow submits nothing while the gate is on; the Website access page says so. codex marked it for the owner; it closes a leak on a site its owner chose to close, and is undone by turning the gate off. |
| D25 | The language switcher stripped any catalogue code (`/my/orders` on an en/fr site became `/fr/orders`). | Only a served language's segment is recognised (`Routes.path_locale/1`, whose doc already says so). |
| D30 (P5) | The installer's mailer config read files from the disk, not the Igniter project, and had no idempotence test. | Read through the Igniter project (`Igniter.exists?`, the project's sources), plus an idempotence test (codex, grok). |

## Decided, no change

| # | Question | Why |
|---|---|---|
| D26 | An IndexNow retry re-sends chunks already accepted. | Duplicate POSTs are tolerated by IndexNow; storing chunk keys changes the job shape for a few wasted requests. Documented in the worker. |
| D27 (P1) | Sitemap builds are not serialised. | The result is correct (newest generation wins), only load multiplies; a transaction lock cannot span a multi-transaction build, session advisory locks are unreliable behind PgBouncer, and a lease row is machinery for a rare overlap. |
| D28 (P2) | IndexNow loads every URL of both generations before the per-host cut. | Only multi-million-URL sites are affected; the fix is a streaming rewrite of the diff. Documented as a limit. |
| D29 (P4) | Settings → Console counts against 200 while a console could answer lower. | The current console always answers 200; revisit when one can answer lower. |

## For the owner (not built)

- **D7 — retrying a partial delete.** A failed bucket now reports `{:partial, names}`, but nothing retries it. A retry job per `{bucket, key}` must re-check references under the directory lock when it runs, because keys are content-addressed and a later upload can write the same key again (codex): a blind delayed delete could remove a newly referenced object.
- **D8 — digests for fan-out recipients.** The interim delivers them immediately. The fix is a recipient-keyed pending store the digest counts (a new table or column in core's chain).
- **D9 — rotating module ciphertext.** An optional `PhoenixKit.Module` callback (`encrypted_columns/0 :: [{table, pk, column}]`) that rotation includes in its decrypt check and rewrite, in the same transaction. A contract every encrypting module adopts (console, photos).

## Follow-ups outside this repository

- **phoenix_kit_emails (D13):** its `SendJob` re-sends through `deliver_email/2`; once it honours an `:integration_uuid` in the job, core can stamp it and stop bypassing the queue for an explicit connection.
- **Workspace `AGENTS.md` (D6):** "Bad entries raise and fail app start" is true of `custom_permission_keys:` only; `hidden_admin_tabs:` warns at boot.
