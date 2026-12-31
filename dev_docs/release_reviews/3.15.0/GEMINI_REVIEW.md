# Release review for 3.15.0 (Gemini review)

**Range:** `v3.14.1..2bcdd1ad1` (3.14.1 was published 2026-12-27; 283 commits) · **Reviewed:** 2026-12-31

## What the range holds

| Area | Highlights |
|---|---|
| Notification Types & Company OpenLink | Per-type `channel_defaults`, `email`, `render`, `shown_to`, host hiding/ordering/defaults, `ChannelConfig.type_enabled?/3`, `Notifications.OpenLink` / `PushOpenController` company-switch flow, sticky My Settings header & mobile layout, single security email + external channels with inbox off (direct commits `565bffc35`–`8efbd65ed`) |
| Mentions & Resource Visibility | Component-scoped `@`/`#` search (`data-mention-target` + `Mentions.Live.answer/2`), conversation people list, mention visibility across all user roles & core handlers (`Annotations`, `CommentResources`, `Integrations.ResourceLinks`) (PR `#1137`, direct commits) |
| Digest Delivery & Oban Hardening | Per-digest `DigestDeliveryWorker`, isolated user/channel failure handling, unique workers without `:suspended`, `ObanSchema` step-up generation, `doctor` Oban Pruner 24h check (PRs `#1148`, `#1151`, `#1153`) |
| Mailer, Redaction & Connection Checks | `Mailer.Redaction`, `Utils.Stacktrace`, `SendErrorMessage`, `Probe` crash redaction, `:mimemail` debug suppression (PRs `#1131`, `#1142`, `#1150`) |
| Storage, Uploads & Media Browser | Readable `ErrorText`, restore keeping file records & lock closing, silent/unreachable bucket handling, `RemakeLostSizesJob`, annotation thumbnail refresh, resumable upload races/re-entry/refused rows/leftovers (PRs `#1132`–`#1135`, `#1138`, `#1140`, `#1141`, `#1144`–`#1147`, `#1149`, `#1152`, `#1154`) |
| Localized Formats & Core UI | Localized `Utils.Date` (in-date months, weekdays, AM/PM, `for_viewer/3`), `Utils.Number`, public `Multilang.language_entry/3`, live `TimeAgo`, `SortParams`, `TableColumns` filter toggles, `bar_chart` overlay/axes/focus, `draggable_list` form mode/keyboard/touch delay, `load_more` cursor paging, `stat_card` plain/delta/info, `wrap_label` (PRs `#1143`, `#1161`, `#1163`, `#1164`, `#1170`, `#1171`) |
| Auth, API, CSP, Settings & Deps | `account_gate_path/1`, API `Actor` OAuth connection, referral unknown-IP global limit, `Activity.log` in rolled-back tx, `PhoenixKit.Test.CSP` + OAuth profile-picture CSP guide, `ModuleChain`, reconnect form recovery, org tax rate source, magic-link registration checkbox fix, cookie banner scope, `leaf >= 0.18.3`, `mint 1.12.2` security lock update (PRs `#1130`, `#1136`, `#1139`, `#1155`–`#1157`, `#1159`, `#1162`, `#1165`–`#1169`) |

## Verdict

Ready for `3.15.0` release preparation (`mix.exs` bumped to `3.15.0` and `CHANGELOG.md` populated for the entire range) after the fixes below. All 9 non-English gettext catalogues (0 missing, 0 empty, 0 fuzzy), `mix precommit` (0 warnings, 0 Credo issues across 2,551 files, Dialyzer clean, 1,797/1,797 JS tests), PostgreSQL unit/integration suites across all changed files and invariants, `MIX_ENV=prod compile --force --warnings-as-errors`, `deps.get --check-locked`, `deps.audit`, `hex.audit`, `docs`, `hex.build`, and `phoenix_kit.release_check` (6/7 passing; only `Git Tree Clean` awaits committing) are verified clean.

## Findings (all fixed)

### BUG - HIGH — `PushOpenController.decide/3` opened personal/staff notifications under the active organization's identity
- **Files:** `lib/phoenix_kit_web/controllers/push_open_controller.ex`, `lib/phoenix_kit/notifications/open_link.ex`
- **Cause:** `own? = notification.recipient_uuid in [person, current.uuid]` redirected straight to the notification link when a person acting as an organization clicked a notification whose `organization` resolved to `nil` (personal or staff record), leaving them acting under the organization's session. Additionally, `decide/3` evaluated `Render.render/2` before authorization (exposing host `render/2` callbacks to unauthorized probes), called `notification_organization/2` twice, and `reader?/2` offered a multi-session account switch even when that account had been removed from the notification's organization.
- **Fix:** Added `OpenLink.company_for_uuid/2` to avoid duplicate lookups; deferred `link/2` until authorization succeeds; returned `{:leave, person_user, notification}` when acting as a company on a personal notification (prompting to switch back and calling `MultiSession.leave_organization/1` on POST); tightened `reader?/2` to check `organization_uuid/2` first; and wrapped prompt pages and switch flashes in the signed-in user's `RecipientLocale`.

### BUG - HIGH — `Integrations.Probe.run/2` leaked positional secrets, Erlang `MatchError` payloads, and thrown values in crash logs
- **File:** `lib/phoenix_kit/integrations/probe.ex`
- **Cause:** `catch :error, reason -> exit({reason, __STACKTRACE__})` did not strip stacktrace arguments with `Utils.Stacktrace.without_arguments/1`, did not normalize Erlang runtime tuples (`{:badmatch, secret}`) to exception structs (so `Redaction.walk/1` walked the unmatched payload), and did not catch `:throw, value` at all.
- **Fix:** Switched to `rescue error ->` and `catch :throw, _value ->`, stripping every stack frame through `Stacktrace.without_arguments/1` before exiting to the redacting monitor.

### BUG - HIGH — `Annotations.visible_resource_uuids/2` rejected owners and members of public user libraries without admin `media` permission
- **File:** `lib/phoenix_kit/annotations/annotations.ex`
- **Cause:** `file_visible?/2` branched on `Libraries.private_file?(file)`, which returns `false` for active public user libraries (`kind: "user"`, `visibility: "site"`). Those files fell into the admin-Media branch requiring `Scope.has_module_access?(scope, "media")`, breaking mention notifications and quotes for the library's own owner and collaborators.
- **Fix:** Switched to a single batched `Libraries.user_or_hidden_among/1` query so all user libraries (public or private) and all hidden/private/trashed/suspended system libraries check `Libraries.can?(scope, file, :read)`.

### BUG - HIGH — `UploadQueue.observe` did not mark failed entries (`row.error`) stale
- **Files:** `priv/static/assets/phoenix_kit_upload_manager.js`, `priv/static/assets/phoenix_kit_admin.js`
- **Cause:** Unlike `_finish`, `_stalled`, and `_stop`, `if (row.error)` did not set `this.stale[row.ref] = true`. An immediate Retry before the server cleared the failed row re-matched the old error row, dropped cancels were never retried by the ghost-cancel loop, and `lingering` slot accounting undercounted pending cancels.
- **Fix:** Marked `this.stale[row.ref] = true` in the `row.error` branch in both the standalone upload manager script and its verbatim mirror in `phoenix_kit_admin.js`.

### BUG - HIGH — `PhoenixKit.Test.CSP` swallowed subsequent `<script>`/`<style>` tags after a self-closing `<style/>` or `<script/>`
- **File:** `lib/phoenix_kit/test/csp.ex`
- **Cause:** `@element` allowed `/` in the opening tag name boundary (`(?=[\s/>])`) and unconditionally scanned `.*?(?:</\1\s*>|\z)`, so an inline SVG `<style/>` consumed to EOF and hid un-nonced `<script>` tags after it. The scanner also did not recognize HTML5 short comments (`<!-->` / `<!--->`), RCDATA bodies (`<textarea>`, `<title>`), or `<!--`/`<script>` inside quoted attributes of other tags.
- **Fix:** Updated `@element` (linear-time, disjoint alternatives) to distinguish self-closing `/>` from paired tags, handle HTML5 short comments, skip RCDATA bodies, and consume non-script/style opening tags including quoted attributes.

### BUG - HIGH — `CHANGELOG.md` was missing ~40 merged PRs and the `mint 1.12.2` security lock update since `v3.14.1`
- **Files:** `CHANGELOG.md`, `mix.exs`
- **Cause:** `## Unreleased` only recorded the 7 direct notification/mention commits (`565bffc35`–`8efbd65ed`).
- **Fix:** Bumped `@version` to `"3.15.0"` and wrote the complete `## 3.15.0 - 2026-12-31` changelog covering all direct commits, PRs `#1130`–`#1171`, dependency updates, and these release-review fixes.

### BUG - MEDIUM — Security notices rendered in the wrong locale and lost `Render.reason` when the inbox was ON; uncaught `:exit` in `Notifications.create/1` & `enqueue_standalone_delivery/4`
- **File:** `lib/phoenix_kit/notifications/notifications.ex`
- **Cause:** When inbox was ON for `LoginAlerts`/`Passkeys`, `do_create_standalone/1` ignored `attrs[:activity]`, stored `activity_uuid: nil` with no `"type"` metadata, and enqueued `%{"notification_uuid" => ...}` instead of `%{"activity_uuid" => entry.uuid}` — unlike `dispatch_without_row/1`. Neither `create/1` nor `enqueue_standalone_delivery/4` caught `:exit` from `Oban.insert/1`, and both logged `inspect(e)` verbatim.
- **Fix:** Linked `activity_uuid: entry.uuid` (and `activity: entry`, `%{"activity_uuid" => entry.uuid}`) when `attrs[:activity]` is an `%Entry{}`, preserved `"type"` via `put_meta_new`, added `catch :exit, _reason ->`, and redacted logs to `inspect(e.__struct__)`.

### BUG - MEDIUM — `DigestWorker` crashed on JSON `null` (`nil`) `"types"` or `"cadences"` maps
- **File:** `lib/phoenix_kit/notifications/digest_worker.ex`
- **Cause:** `Map.get(config, field, %{})` returns `nil` when the key exists with value `nil`, causing `Enum.map(nil, ...)` to drop all digests on that channel even when `"cadences"` was valid.
- **Fix:** Normalized `nil` to `%{}` via `(Map.get(config, field) || %{})` in `cadenced_types/3` and `inapp_cadenced_types/3`, while preserving `Protocol.UndefinedError` for corrupt non-map values so per-channel failure isolation and redacted logging keep working as designed.

### BUG - MEDIUM — `MediaBrowser` omitted `refused` entries on `<.upload_manager>` and lacked a dedicated `:incomplete_upload` message
- **Files:** `lib/phoenix_kit_web/components/media_browser.ex`, `lib/phoenix_kit_web/components/media_browser/browser.html.heex`, `priv/gettext/**`
- **Cause:** `incomplete_upload/3` only set a flash without passing `refused=` to `<.upload_manager>`, causing the JS upload panel to mark the vanished entry green ("Uploaded"), and `describe_upload_failure/1` fell back to the generic server error.
- **Fix:** Tracked `:refused_uploads` in `MediaBrowser`, forwarded `:incomplete_upload` refusals and `pk_upload_cancel` clears between parent LiveView and component, passed `refused={@refused_uploads}` in `browser.html.heex`, added `describe_upload_failure(:incomplete_upload)`, and translated the new string across all 9 non-English locales.

### BUG - MEDIUM — `RemakeLostSizesJob.state/1` returned `:gone` on an empty bucket list and double-probed buckets
- **File:** `lib/modules/storage/workers/remake_lost_sizes_job.ex`
- **Cause:** `Enum.all?([], &lacks?(&1, key))` vacuously returned `true` (`:gone`) when no site buckets were enabled, and buckets were probed twice via `Enum.any?/2` followed by `Enum.all?/2`.
- **Fix:** Returned `:unknown` when `asked == []` and probed each bucket at most once.

### BUG - MEDIUM — `Integrations.ResourceLinks.visible_resource_uuids/2` crashed on non-UUID inputs and decrypted credentials in an N+1 loop
- **File:** `lib/phoenix_kit/integrations/resource_links.ex`
- **Cause:** Missing `Ecto.UUID.cast/1` filtering caused `Ecto.Query.CastError` (failing closed for the whole mention batch), and valid UUIDs ran `Integrations.get_integration_by_uuid/2` per row (decrypting secrets unnecessarily).
- **Fix:** Filtered valid UUIDs upfront and queried `Setting` in a single batch, checking `:system` ownership directly on `value_json` without decryption.

### BUG - MEDIUM — `Settings` `reset_to_defaults` left stale `:setting_options["time_zone"]`
- **File:** `lib/phoenix_kit_web/live/settings.ex`
- **Cause:** Resetting from an IANA zone to legacy `"0"` updated `:settings` without refreshing `TimeZone.options(selected: "0")`, leaving no matching `<option>` in the dropdown.
- **Fix:** Rebuilt `:setting_options["time_zone"]` with `TimeZone.options(selected: updated_settings["time_zone"])` on reset.

### BUG - MEDIUM — `ExpectedSchema.Object.valid?/1` rejected objects carrying optional `:owner`
- **File:** `lib/phoenix_kit/migrations/expected_schema/object.ex`
- **Cause:** `has_exact_keys?/1` checked exact equality against `@object_keys` without allowing optional `:owner`, contradicting `@type t` and rejecting emitted V227+ and module manifest objects.
- **Fix:** Allowed optional `:owner` in `has_exact_keys?/1` and verified `is_atom(object.owner)` when present.

### BUG - MEDIUM — `SortableGrid` corrupted `ordered_ids` in nested lists and fired duplicate `input` events in a shared `<form>`
- **File:** `priv/static/assets/phoenix_kit_admin.js`
- **Cause:** `reordered()`, `updated()`, and `initSortable()` used `querySelectorAll(".sortable-item[data-id]")` instead of direct-child `this.items(...)`, and cross-container moves in form mode unconditionally fired `input` on `leftFrom` even when both lists shared one `<form>`. Also fixed lifecycle cleanup (`_initTimer`, `isConnected`, dynamic config re-init).
- **Fix:** Used `this.items(...)` throughout, skipped `leftFrom`'s `input` event when `leftFrom.form === input.form`, cancelled the mount timer in `destroyed()`, and tracked config attributes in `updated()`.

### BUG - MEDIUM — Localized date/number/chart/multilang/TimeAgo edge cases
- **Files:** `priv/static/assets/phoenix_kit.js`, `lib/phoenix_kit_web/components/core/chart.ex`, `lib/phoenix_kit_web/components/core/number_formatter.ex`, `lib/phoenix_kit/utils/multilang.ex`, `lib/phoenix_kit/utils/date.ex`
- **Fix:**
  - `PkDateInput`: Checked pure numeric tokens before `monthFromName` so digit-prefixed month names (Japanese `"1月"`, Korean `"1월"`) parse in `F j, Y`.
  - `TimeAgo.updated()`: Cleared running timer and state when `data-datetime` is cleared or invalidated.
  - `Chart.bar_chart`: Added `pointer-events-none` and gated hover classes on `@hover == :overlay` so `focusable` with default `hover={:native}` preserves SVG `<title>` mouse hover; replaced `max(v_max - v_min, 1.0e-9)` with `if v_max > v_min, do: v_max - v_min, else: 1.0` so tiny values `< 1.0e-9` scale cleanly.
  - `NumberFormatter`: Added `Decimal` handling in `short_input/2` so `<.formatted_number format={:short} locale={...}>` abbreviates `Decimal`s.
  - `Multilang.language_entry/3`: Returned `nil` for empty string `""` instead of resolving to `"en"`.
  - `Utils.Date.for_viewer/3`: Routed `viewer_time/2` through `strftime/3` so 12-hour display uses translated AM/PM.

### IMPROVEMENT / NITPICK — Defense-in-depth, docs, and consistency cleanups
- **Files:** `lib/phoenix_kit/notifications/delivery_worker.ex`, `lib/phoenix_kit/notifications/channels/email.ex`, `lib/phoenix_kit/notifications/channels/telegram.ex`, `lib/phoenix_kit/mentions.ex`, `lib/phoenix_kit/mentions/live.ex`, `lib/phoenix_kit_web/live/notifications/settings.ex`, `lib/phoenix_kit_web/live/components/push_notifications_card.ex`, `lib/phoenix_kit_web/live/components/telegram_notifications_card.ex`, `lib/phoenix_kit/integrations/telegram/site_bot.ex`, `lib/phoenix_kit/utils/country_data.ex`, `lib/phoenix_kit/mailer.ex`, `lib/modules/storage/storage.ex`, `lib/modules/storage/services/annotation_thumbnail.ex`, `priv/static/assets/phoenix_kit_upload_manager.js`, `lib/phoenix_kit/utils/number.ex`, `lib/phoenix_kit_web/components/core/stat_card.ex`, `lib/phoenix_kit_web/components/core/time_display.ex`, `lib/phoenix_kit_web/table_columns.ex`, `lib/mix/tasks/phoenix_kit.doctor.ex`, `lib/phoenix_kit/oban_schema.ex`, `lib/phoenix_kit/migrations/module_chain.ex`, `mix.exs`, `guides/your-app-as-a-module.md`, `test/integration/general_review/web_test.exs`
- **Fix:**
  - Populated `activity_uuid` on `DeliveryWorker.load_source/1` transient structs and dropped raw `inspect(other)` from unexpected-result warnings; stringified `Channels.Email` `email/2` template variables inside `call_own/4`'s redacting rescue; fixed `Channels.Telegram` partial-permanent broadcast warning wording.
  - Caught `:exit`/`:throw` in `Mentions.visibility/3`, `visible/3`, and `deliver/2`; prevented client `params["context"]` from shadowing caller `:context` in `Mentions.Live.answer/2`.
  - Passed `email?` to sub-type `<.line_text>` in `Notifications.Settings`, and replaced non-routable heading checkboxes with headings in `PushNotificationsCard` and `TelegramNotificationsCard`.
  - Routed `SiteBot.clear/1` through `write_locked/2`; guarded `CountryData.parse_tax_percent/1` on non-`String.Chars` terms; added `:throw` + `Stacktrace.format/1` to `Mailer.send_from_template/4` and `send_magic_link_email/3`.
  - Hardened `Storage.key_records_other_bytes?/2` SQL against null/empty checksums; reloaded `file` on retry rounds in `AnnotationThumbnail.bake/4`; fixed `UploadQueue.release()` loop bound to tear down only the needed soft-skipped entries and cleaned up `waitingPaused`/`asked` maps on consume/stop/destroy.
  - Normalized blank locale strings and non-integer `decimals` in `Utils.Number`; added `%Decimal{}` delta support and removed redundant `tabindex="0"` from `StatCard`; rejected `id=""` / normalized `locale=""` in `time_ago`; pruned stale non-filterable IDs in `TableColumns.toggle_filter/3`.
  - Checked minimum `max_age` across all pruner entries, respected Oban `testing:` mode, and documented `"Oban Pruner"` in `phoenix_kit.doctor`; normalized `prefix: nil` in `ObanSchema.up_call_version/2`; hardened `ModuleChain` (`pg_catalog.`, trailing `;`, `Keyword.keyword?/1`) and exposed `ModuleChain` in HexDocs; mentioned `resource_links/0` in `guides/your-app-as-a-module.md`; removed an unused test alias in `web_test.exs`.

## Verification

- **Gettext catalogues:** `mix gettext.extract --merge` clean; all 9 non-English locales have 0 missing, 0 empty, and 0 fuzzy entries.
- **`mix precommit`:** Passed (compile with `--warnings-as-errors`, `deps.unlock --check-unused`, `test.compile`, `format --check-formatted`, `credo --strict` 0 issues across 2,551 files, `dialyzer` clean, 1,797/1,797 JS tests).
- **PostgreSQL test run:** All regression, feature, invariant (`schema_prefix_test`, `module_owned_tables_test`, `oban_unique_states_test`, `expected_schema/object_test`, `csp_inline_tags_test`), and modified suites passed (`FanOutDigestTest`, `ExecutorSessionTest`, `LogManyTest` verified 0 failures; only 1 unrelated shared-DB state assertion in `MediaStorageTest` where the persistent scratch DB's Default profile was at revision 9 instead of fresh revision 1).
- **Release gates:** Verified `deps.get --check-locked`, `MIX_ENV=prod mix compile --force --warnings-as-errors`, `deps.audit` (0 vulnerabilities), `hex.audit` (0 retired/advisory packages), `docs` (`doc/PhoenixKit.Migrations.ModuleChain.html` generated), `hex.build`, `phoenix_kit.release_check` (6/7 passed; only `Git Tree Clean` awaits committing), and `package.clean`.

## Follow-up polish (after `499ad2e62`)

- **Upload queue `doneBytes` on late refused rows (`phoenix_kit_upload_manager.js` & `phoenix_kit_admin.js`):** Subtracted `Math.max(0, over.size - over.base)` from `this.doneBytes` when a late refused row flips an item from `"done"` back to `"failed"`.
- **`Probe.exit_shape/1` frame sanitization (`lib/phoenix_kit/integrations/probe.ex`):** Restricted `{error, stack}` frames to valid BEAM stack tuples with `:file`/`:line` location keys only, replacing non-frame entries with `:frame_not_logged`.
- **`PhoenixKit.Test.CSP` linear scan on unclosed tags (`lib/phoenix_kit/test/csp.ex`):** Excluded `<` from unquoted attribute scans (`[^'"<>]`), eliminating quadratic rescanning on unclosed opening tags.
- **`StatCard` info popover (`lib/phoenix_kit_web/components/core/stat_card.ex`):** Added `tabindex="-1"` to `.dropdown-content` so clicking/selecting text inside the popover keeps it open without adding a keyboard Tab stop.
