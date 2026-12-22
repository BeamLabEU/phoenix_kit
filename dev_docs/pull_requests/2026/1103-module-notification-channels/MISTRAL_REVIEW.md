# PR #1103 — Notification channels of modules: own editable wording, hidden when the module is off, a failing channel does not break the others

**Author:** mdon · **State:** merged at `db4d84990` · **Reviewed:** 2026-12-22 by Mistral Vibe
(at HEAD, which includes the later fix rounds recorded in `CLAUDE_REVIEW.md`)

**Verdict:** the isolation work is real — `Channels.call/4` rescues **and** catches every
kind, module-off hiding is enforced server-side on every send path, and wording edits are
authorized three times over (mount gate, per-event `gate/3`, `Messages.save/6` re-check).
The earlier review's findings are verified fixed (disabled module's channel no longer
sends, digest test throttle reset, `message_spec/0` doc). This round found the combination
the individual pins missed: a channel whose check *fails* stayed a routing target while the
settings matrix hid its column, so the person had no off switch. Fixed on the matrix side;
the keep-as-target half is documented design and was left alone.

## Findings

### 1. BUG - MEDIUM — a failing channel was kept as a routing target while the matrix hid it completely (fixed on the matrix side)
- **Where:** `lib/phoenix_kit/notifications/channels.ex` (`target?/2`), 
  `lib/phoenix_kit_web/live/notifications/settings.ex` (`assign_channels/1`,
  `configured_channel?/3`)
- **Problem:** `target?/2` deliberately keeps a module channel whose `configured?/2`
  raises as a target (`:failed -> true`, documented: "a failure of the moment loses
  nothing"), and `routing_test.exs` pins that. But the matrix split channels on the
  *guarded* `Channels.configured?/3`, which answers `false` on a raise or exit — so the
  failing channel got no column and no Connect link. Every matching notification then
  enqueued a delivery job that raised through `max_attempts` retries, indefinitely, and
  the person could not switch the channel off. Each half was pinned by its own test;
  the combination was pinned by nothing.
- **Fix applied:** new `Channels.configured_state/3` answers `:failed` where
  `configured?/3` answers `false`, so the page can tell "not set up" from "cannot say".
  `configured_channel?/3` keeps the column of a failing channel **when a config is
  stored** (the person had routed something to it) and leaves a config-less failing
  channel out, as before. Routing still asks `target?/2` on every send, so the column
  grants nothing. `target?/2` itself is unchanged — the keep-on-failure design is
  deliberate and pinned, and making it fail closed would lose notifications on
  transient failures.
- **Tests:** `settings_channels_test.exs` ("a channel whose check fails keeps its column
  when a config is stored"); the pre-existing "a channel that fails is left out" test
  still passes (no stored config in that scenario).

### 2. IMPROVEMENT - LOW — the forged-param filter used `Channels.keys()` (all registered), not the shown set (fixed)
- **Where:** `lib/phoenix_kit_web/live/notifications/settings.ex` (`save_channel_types/3`,
  `cadence_mode_keys/0`)
- **Problem:** the comment claims "anything not in the live registry is dropped rather
  than persisted", but `keys/0` is `list/0` — a crafted `form_changed` / `save_cadences`
  event still persisted `notification_channel:<key>` blobs for a **disabled** module's
  channel, which become live routing config (`enabled?` defaults true) if the module is
  re-enabled. Self-harm only (the user's own `custom_fields`), but it defeated both the
  stated hardening and the module-off hiding. The type keys *were* filtered by the shown
  set; the channel keys were not.
- **Fix applied:** one `shown_channel_keys/0` helper (`Channels.shown()` mapped to keys)
  now filters both `save_channel_types/3` and `cadence_mode_keys/0`.
- **Tests:** `settings_channels_test.exs` ("a crafted event cannot write a disabled
  module's channel config"; "a shown channel's config can still be written by an event"
  as the control that the filter is not over-blocking).

### 3. NITPICK — the synthetic key `"inapp"` was not reserved in the channel registry (fixed)
- **Where:** `lib/phoenix_kit/notifications/channels.ex` (`build/1`)
- **Problem:** `build/1` deduped only against keys already claimed; `"inapp"` — the
  synthetic inbox mode whose config lives at `notification_channel:inapp`, which routing
  reads as the inbox and the digest matches first — could be claimed by a module channel
  and conflate the two. `Messages` reserves its part names; `Channels` did not.
- **Fix applied:** `@reserved_keys ["inapp"]`; a channel claiming a reserved key is
  ignored with its own throttled warning (`warn_reserved/2`).

### 4. NITPICK — `ModuleRegistry.safe_enabled?/1` caught `:exit` only, not throws (fixed)
- **Where:** `lib/phoenix_kit/module_registry.ex`
- **Problem:** a module whose `enabled?/0` *throws* propagated through
  `Channels.shown/0` → routing → out of `Notifications.maybe_create_from_activity/1`
  (which catches `:exit` only) into the business action that logged the activity. Every
  other guard in this feature catches all kinds.
- **Fix applied:** `catch _kind, _reason -> false`.

### 5. NITPICK — failure logs carried the exception's full message (fixed, in two places)
- **Where:** `lib/phoenix_kit/notifications/digest_worker.ex` (`deliver_guarded/3`),
  `lib/phoenix_kit/notifications/channels.ex` (`call/4` → `warn_failed/4`, found while
  fixing the first)
- **Problem:** `deliver_failed` logged `Exception.message(e)` plus the recipient uuid,
  and the "digest deferred" info line re-logged the same detail; `warn_failed/4` logged
  the message of any failing channel callback. A module channel whose error text carries
  a token or an address wrote it to the log on every digest / every page view.
  `Watchers.log_failure/3` and `SignInMethod.module_enabled?/1` already document the
  class-only rule ("the message may name a person or the row").
- **Fix applied:** both now log the failure's **class** only (`inspect(e.__struct__)` /
  `to_string(kind)`); the `{:failed, detail}` return carries the class too, so the
  deferred info line is clean as well.
- **Tests:** `digest_worker_test.exs` now asserts `{:failed, "RuntimeError"}` and
  `refute log =~ "deliver failed"`; `channel_guards_test.exs` asserts the class-only
  warning and that the message stays out.

### 6. IMPROVEMENT - MEDIUM (recorded, not fixed) — every `shown()` walk pays uncached DB queries
- **Where:** `lib/phoenix_kit/notifications/channels.ex` (`shown/0`) →
  `ModuleRegistry.enabled_modules/0` → each module's `enabled?/0`
- **Problem:** no cache; `PhoenixKit.Notifications.enabled?/0` is deliberately uncached
  (a DB read). Routing pays one `shown()` per recipient plus one per module channel,
  the digest one `get_shown()` per user × channel config per cron run, each delivery job
  one. On 10k users × 2 channels the hourly digest issues ~20k extra DB queries.
- **Why not fixed:** a node-local cached enabled-module list invalidated on the
  module-toggle broadcast is the right shape, but it is a cross-cutting change to
  `ModuleRegistry` that this review should not slip in unreviewed. Recorded for a
  follow-up PR.

### 7. NITPICK (recorded, not fixed) — earlier review's `page_subtitle` in mount and `message_preview/3` in the LiveView process
Still present at `notification_messages.ex:63,83` and the `assign_preview` module clause;
reviewed and left as before.
