# PR #1103 — Notification channels of modules: own editable wording, hidden when the module is off, a failing channel does not break the others

**Author:** timujinne · **State:** open, merged locally as `db4d84990` (PR head `c4493cfad`, two commits) · **Reviewed:** 2026-12-10 onto `main` (`4fdff8580`)

**Verdict:** a careful piece of work. The never-raise wrappers, the per-channel digest guards,
the digest key and the throttled warnings are all right. Two things were wrong:

- Hiding a disabled module's channel from the settings, while still sending through it, made it
  a sender its user could no longer see or switch off.
- One of the database tests the author could not run fails.

Both are fixed on top, with tests. One doc gap is filled too.

**Run:** `mix precommit` passes. 3665 tests on a scratch database, 0 failures (see "Validation").

## What was checked and holds

- **E-mail and Telegram are unchanged.** `@parts`, `@variables` and the per-channel `@limits`
  give them the same parts, variables and limits as before. `shown_spec/1` never answers for
  them (`not is_map_key(@parts, channel)`), so `default_hash/2` still adds the translated
  labels, and their stored hashes do not move. `channels/0` keeps `email`, `telegram` first.
- **A module's spec is validated before use.** Part names must match `[a-z][a-z0-9_]*`, must not
  be reserved (`version`, `default_hash`, `updated_by`, `subject`, `markdown`), must be unique,
  and must each have a positive limit. A malformed spec is no spec, with a throttled warning.
  `clean_parts/2` refuses a part with no limit (fails closed) and no longer makes atoms out of a
  module's part names (`existing_atom/1`).
- **Never-raise calls.** `Channels.call/4` rescues and catches exits and throws, so a dead pool
  (an exit) is covered too, as the project rule asks. Core channels keep being asked directly
  in routing and the digest, so their failures behave as before.
- **The throttle.** It uses one `:atomics` cell per `{channel, call}`, created once in
  `:persistent_term` and claimed with a compare-and-swap, so there are no persistent-term
  rewrites on the hot path. Two first callers may both `put` the new cell (the second put
  replaces the first, which costs a global GC pass); that happens once per key per node and is
  acceptable.
- **The digest key.** `job_window/2` uses `inserted_at`, which Oban never rewrites, so a retry
  in a later window keeps the key. Cron runs one job per cadence window (UTC windows from the
  epoch; a daily cron at a local time still lands once per UTC day). The v5-layout UUID is
  built from 128 of SHA-1's 160 bits, with the version and variant bits set.
- **The digest's per-channel guard.** `deliver_guarded/3` catches a raise, an exit or a throw in
  one channel's `deliver/2` and goes on with the user's other channels and types. The per-user
  rescue stays for core channels.
- **The delivery job's `source_uuid`.** `build/1` already stamped it. The envelope now carries
  it, falling back to the activity or notification uuid for jobs queued before this change.
- **Messages page.** Channel tabs, parts, variables and limits are read in `handle_params`, not
  in `mount`. A module's preview and note go through the guarded calls. `maxlength` comes from
  the limit, and e-mail's subject keeps its 200.

## Findings

### BUG - MEDIUM — A disabled module's channel kept sending, now with no way to switch it off (fixed)

The PR moved the settings matrix and the Messages page to `Channels.shown/0`, which leaves out
a disabled module's channels. Routing (`Channels.list/0` + `target?/3`), the delivery worker
(`Channels.get/1`) and the digest (`Channels.get/1`) kept using every registered channel. The
moduledoc relied on "a disabled module's channel stops itself through `configured?/2`", but
nothing enforces that, and `ChannelsModule`-style test modules show how easily it is forgotten.

The result for a module whose `configured?/2` does not check its own switch (an SMS module, say):

1. The operator switches the module off.
2. SMS keeps going out for every user who had it on.
3. Those users' notification settings no longer show the SMS column, so they cannot turn it off.

Before the PR they could at least see it.

**Fix:** core enforces it, in one place per path.

- `Channels.target?/3` answers false for a module channel that is not in `shown/0`, without
  asking it.
- `DeliveryWorker` fetches its channel with `Channels.get_shown/1`, so a job queued before the
  switch-off is discarded, not sent.
- `DigestWorker` does the same per user.
- Core channels are always in `shown/0`, so nothing changes for them.

The moduledoc and the guide now say so. Tests:

- `channels_test.exs`: a disabled module's channel is no target even when it answers true.
- `configured_failure_test.exs`, "the channel of a disabled module": not routed to (with an
  enabled control), no digest, and a queued job is discarded (with an enabled control that
  delivers).

`shown/0` calls each module's `enabled?/0` (cached settings reads). Routing now pays that once
per module channel per recipient. Delivery jobs and the digest pay it once per job and once per
user and channel.

### BUG - MEDIUM — `configured_failure_test.exs` "is not deliverable in the digest" fails (fixed)

The PR says the tests under `test/integration/notifications` were never run. Run against a
scratch database on the merged tree, 256 of 257 pass. This one fails with `left: ""`. Logging
the activity in `reply_entry/1` already routes it through `RaisingChannel`. `target?/3` logs
the `configured?/2 failed` warning then, taking the minute's throttle slot. The digest's own
warning inside `capture_log` is throttled away.

The code is right; the test is not. **Fix:** `run_digest/0` calls `Channels.reset_warnings/0`
first, with a comment.

### IMPROVEMENT - MEDIUM — Nothing tells a channel author how to read the saved wording (fixed)

The PR makes a module channel's wording editable and saved, but neither `Channel`'s docs nor
the guide say how the channel reads it back when it sends. Telegram and e-mail do it internally.
The answer is
`Messages.for_message(envelope.type_key, key(), envelope.content_locale)`, which returns only the
parts someone changed, laid over the channel's own `message_defaults/1`. It works in a worker
because `parts/1` resolves the channel through `shown_spec/1`. That is added to the
`message_spec/0` doc and to the guide.

### Note — Interaction with #1104 (fixed there)

Guarding `configured?/2` of module channels in routing broke the way two of #1104's tests made a
watcher's telling fail. That is #1104's test fixture, not this PR's code: see that review.

### NITPICK — The gettext catalogues' references were stale (fixed)

`mix gettext.extract --check-up-to-date` already failed on `main` before these merges
(`default.pot`), and the two merges shifted more line references. No msgid changed.
`mix gettext.extract --merge` refreshed them: 0 new, 0 removed and 0 fuzzy in all nine
locales. The one empty translation it showed, zh "Drag to resize, double-click to reset" (from
#1093), was filled in.

### NITPICK — `mount/3` calls `Messages.channels/0` for the subtitle

`page_subtitle/0` walks the shown channels and their specs on both renders. These are module
callbacks and cached settings reads, not queries, so it is left. `handle_params` computes the
same list for the tabs.

### NITPICK — A module's `message_preview/3` runs in the LiveView process

It is documented as "fast and free of side effects". A channel that loops would hang the
operator's page. A `Task` with a timeout would guard it, but that is over-engineering for a
callback whose author is told the rule. Left as documented.

## Validation

On the merged tree with the follow-up:

- `mix precommit` passes.
- On a scratch database, these suites ran with no integration test excluded:
  `test/integration/notifications`, `test/integration/integrations`,
  `test/phoenix_kit/notifications`, `test/phoenix_kit/integrations`,
  `test/phoenix_kit/users`, `test/phoenix_kit_web/components`,
  `test/phoenix_kit_web/live/notifications`, and the notification-messages and
  integrations-watchers LiveView tests. Result: 14 doctests, 3665 tests, 0 failures.
- Credo `--strict` flagged two nested-module calls in this PR's tests (`routing_test.exs`,
  `messages_channel_spec_test.exs`); they are aliased now.
