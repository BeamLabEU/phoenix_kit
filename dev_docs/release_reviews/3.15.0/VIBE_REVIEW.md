# Release review for 3.15.0 (Vibe review)

**Scope:** the whole `v3.14.1..HEAD` range, read as four parallel area passes (notifications;
utils/migrations/mix tasks; web components/JS/CSP helper; storage/mentions/auth-API) plus the
main reviewer's own pass over the notification open-link flow, the CHANGELOG and gettext.
The Claude and Gemini reviews (`CLAUDE_REVIEW.md`, `GEMINI_REVIEW.md`) were read first; nothing
below re-reports their findings. Their one open item — a raising
`notification_organization/2` read as "personal" — is fixed here. · **Reviewed:** 2026-12-31

## Verdict

The release holds. The area passes found one crash class the earlier reviews missed (a
malformed module type declaration taking down the whole type registry), a silent-green bug in
the new CSP test helper, a value-losing formatting bug in the new localized `:short` path, and
a set of fail-open/redaction gaps in the notification paths this release hardened. All fixed
below with regression tests; three design-level findings are recorded in `dev_docs/todos.md`
because they need an owner decision, not a review patch.

## Findings (fixed)

### BUG - HIGH: a module's malformed `actions` crashed `Types.list/0` cluster-wide
- **File:** `lib/phoenix_kit/notifications/types.ex` (`normalize/1`, `normalize_sub/3`)
- `actions` went straight into `Enum.filter/2` while every other field is shape-checked and
  dropped with a warning. A module declaring `actions: "post.liked"` (string, not list) raised
  `Protocol.UndefinedError` out of `list/0` — no rescue anywhere in the chain — taking down
  routing, rendering, the settings screens, the inbox and the bell, and every delivery job.
- **Fix:** an `actions/1` helper in the file's drop-with-warning style, used by both the type
  and the sub-type path. Test: "a malformed type declaration" in `type_options_test.exs`.

### BUG - MEDIUM: `PhoenixKit.Test.CSP` false-passed on end tags a browser honors
- **File:** `lib/phoenix_kit/test/csp.ex` (`@element`)
- The body scan closed an element only at `</name\s*>`. A browser also honors `</script x>`
  and `</style/>` (parse errors, still honored), so the lazy scan ran past them and swallowed
  every later inline tag — the nonce check saw nothing and passed. Verified at HEAD:
  `<script nonce="abc">…</script x><script>evil()</script>` yielded one element. The mirror
  image of the opening-tag bug fixed in this range.
- **Fix:** the close pattern is now `</name(?=[\s/>])[^>]*>` — exactly the browser's rule
  (`</scriptx>` still closes nothing). Regression test in `test_csp_test.exs`, including the
  RCDATA (`<textarea>`) case and the `</scriptx>` control.

### BUG - MEDIUM: `<.formatted_number format={:short} locale={…}>` truncated fractions under 1000
- **File:** `lib/phoenix_kit_web/components/core/number_formatter.ex`
- The localized `:short` path pushed every number through `short_input/2`, which truncates to
  an integer before formatting. Below the first abbreviation there is no K/M/B, so the fraction
  was simply dropped: `4.7` rendered "4", `Decimal("999.95")` "999" — while the unlocalized
  path writes the number as it is. Adding `locale=` silently changed displayed values.
- **Fix:** `keep_fraction?/2` — without `decimals:` and below 1000 (and for negatives, which
  never abbreviate), the number goes through `Number.format/2` with its fraction; everything
  else keeps today's truncating path (explicit `decimals:`, abbreviations, NaN/infinite
  Decimals). Edge cases verified by execution: `1E+2` still prints "100", NaN unchanged.
  Test: ":short below the first abbreviation keeps the fraction".

### BUG - MEDIUM: a raise during routing discarded the inbox row too
- **Files:** `lib/phoenix_kit/notifications/routing.ex`, `channels.ex` (doc), `channels/telegram.ex` (doc)
- `Routing.targets_for_action/2` was evaluated before the inbox insert, inside
  `create_from_activity`'s blanket rescue — so a channel that raised when asked cost the
  recipient their in-app notification, contradicting `do_create/3`'s own documented design
  ("the inbox row and external delivery are INDEPENDENT… a failure must never drop the
  user-visible inbox row") and the digest worker's per-channel isolation.
- **Fix:** a `fail_closed/1` guard around both public routing functions: a raise or exit
  answers no targets, logged by class only. Fail-closed means no targets, not no
  notification. Test: "a raise inside the target check answers no targets, logged by class
  only" in `routing_test.exs` (also pins that the exception's message — which names the
  missing key — is not logged).

### BUG - MEDIUM: the security single-email guarantee did not cover the standalone `:type` path
- **File:** `lib/phoenix_kit/notifications/notifications.ex` (`standalone_targets/2`)
- `Types.routed?/2` excludes the email channel for `user.new_login_detected` /
  `user.passkey_added` / `user.passkey_removed`, but it was applied only in
  `Routing.targets_for_action/2`. A host calling `Notifications.create(%{type: "security",
  activity: entry, …})` got core's generic notification email **in addition to** core's own
  security email — the exact double-send the CHANGELOG declares fixed.
- **Fix:** the `:type` path filters the brought activity's action through `Types.routed?/2`.
  Test: "a host's standalone notice by :type" in `security_notices_test.exs` — verified to
  fail without the fix (one email appears) and pass with it.

### BUG - MEDIUM: a raising `notification_organization/2` was read as "personal"
- **File:** `lib/phoenix_kit/notifications/open_link.ex` (the Claude review's open nitpick)
- On handler failure `ask/4` answered nil and the metadata was never consulted, so someone
  already acting for the right company was asked to switch back where the record opened
  before.
- **Fix:** a failed handler is asked as no handler — the activity's metadata decides, and the
  plain link when it names none. A handler that answers nil deliberately still means personal
  (metadata not asked). Tests: the updated raise case plus a new page-flow test ("a handler
  that fails still opens the record for someone acting for the company") in
  `company_notification_link_test.exs`.

### BUG - MEDIUM: redaction gaps in the paths this release hardened
- **Files:** `lib/phoenix_kit/notifications/notifications.ex` (3 sites), `prefs.ex` (4 sites)
- The release made `create/1` and `enqueue_standalone_delivery/4` log the exception's class
  only, but `create_from_activity`, `enqueue_immediate_delivery`, `find_collapsible` and the
  four `Prefs` rescues still logged `inspect(e)` / `Exception.message(e)` / exit reasons in
  full — an Oban exit reason like `{:timeout, {GenServer, :call, [pool, request, 5000]}}`
  logs the request, the exact shape the `Integrations.Probe` fix in this same release
  classified as a leak. The codebase rule (channels.ex, digest_worker.ex): the class only,
  never the message.
- **Fix:** class-only logging at all seven sites, matching the already-fixed spots.

### BUG - MEDIUM: the storage admin page misread public user libraries as site libraries
- **File:** `lib/phoenix_kit_web/live/users/media_storage.ex` (`visible?/2`)
- The same pattern as Gemini's fixed HIGH in `annotations.ex`: the branch discriminated on
  `Libraries.private_file?/1`, which is false for a **public** user library — "a public
  library is not private, but it is still its owner's, not the site's". Those files took the
  site-library rule and a `media.manage` holder could be refused a file `Libraries.can?/3`
  allows. The page's own comment states the intended rule.
- **Fix:** the library decides, via `Libraries.user_or_hidden_among/1` — the same fix shape
  as `Annotations.visible_resource_uuids/2`.

### BUG - MEDIUM (pre-existing, found in range files): `get_standard_vat_rate/1` crashed on real data
- **File:** `lib/phoenix_kit/utils/country_data.ex`
- `Decimal.new/1` has no float clause, and the countries data ships float standard rates
  (CH 7.7, FI 25.5). Verified at HEAD: both raised `FunctionClauseError`.
- **Fix:** `Decimal.from_float/1` for floats. Verified: CH → 0.077, FI → 0.255, others
  unchanged.

### BUG - LOW (pre-existing): `ExpectedSchema.Object.valid?/1` could raise despite "Never raises"
- **File:** `lib/phoenix_kit/migrations/expected_schema/object.ex` (`valid_revisions?/2`)
- `Enum.map(revisions, &elem(&1, 0))` ran before the element validation, and the `Enum.all?`
  fun's tuple pattern raised on a non-tuple entry — a hand-written module manifest entry
  crashed the "never raises" predicate.
- **Fix:** every element validated by a total `valid_revision?/1` before any `elem/2`.

### BUG - LOW: the annotated-thumbnail temp file leaked on hard kills
- **Files:** `lib/modules/storage/services/annotation_thumbnail.ex`,
  `lib/modules/storage/workers/annotation_thumbnail_job.ex`
- `temp_png/0` wrote `phoenix_kit_annotated_*.png` directly into the system temp dir: outside
  `TempFiles.root/0` (so the hourly sweep never walks it) and matching no legacy pattern
  (`annotated` is not hex). The `after` cleanup does not run on a kill. The job's `enqueue/1`
  also rescued but did not catch `:exit`, against the soft-failure rule and its own
  "never raises" moduledoc.
- **Fix:** `TempFiles.path("phoenix_kit_annotated", ".png")`; `catch :exit` in `enqueue/1`.

### IMPROVEMENT - MEDIUM: smaller fixes
- `Types.filter_lines/2` asked the host's `shown_to` callback twice per type (cost, and a
  non-deterministic answer produced inconsistent trees) — now asked once.
- `Types.in_order/1` used `notification_type_order` entries as map keys without stringifying
  (an atom entry was silently ignored; `hidden_keys/0` stringifies) — now stringified, `:rest`
  kept as the marker. Test added.
- `DigestDeliveryWorker.perform/1` pattern-matched `DateTime.from_iso8601/1`, so a malformed
  `expires_at` burned all 13 attempts; now parsed defensively and cancelled.
- `TelegramNotificationsCard.refresh/1` used `Auth.get_user!/1` — an account deleted while
  its page is open crashed the component; now falls back like the push card.
- `Utils.Date.with_seconds/1` flipped a `"h:i:s A"` format to 24-hour (`"H:i:s"`) when seconds
  were asked; added the missing clause.
- `mix phoenix_kit.doctor`: the moduledoc listed two checks numbered 19 (renumbered the
  tail), and the Oban Pruner check printed the same PASS when no pruner exists as when one
  was verified — now a distinct "no pruner configured" line.
- `PhoenixKit.Mentions`' moduledoc table claimed a forbidden mention is "a redacted chip —
  never the title", contradicting the implemented (and `MentionText`-documented) default of a
  live title plus lock, with `mentions_redact_titles` / `withhold_titles` as the opt-ins.
  The moduledoc — the contract module authors read — now states the real rule.
- Test flake: `MediaFiltersTest` "moving around keeps the filter" asserted a patch within the
  default 100 ms after a bare `send`; gave it the 5 s timeout the repo's other
  async-navigation tests use.

## Investigated, recorded for an owner decision (in `dev_docs/todos.md`)

- **Standalone delivery ignores digest cadences** — but filtering it would be worse:
  `DigestWorker.count_events/5` excludes self-actions, so a digest-cadence security notice
  (the standalone path's main caller) would never be delivered at all. The real gap is the
  settings UI offering a cadence for types that can never be digested. Not patched.
- **A disabled module's types still route on the immediate path** (the digest path gates on
  `Types.active/0`) — interacts with **the registry being rebuilt on every lookup** (no
  cache); both want one design decision (cache + invalidation policy, then one routing
  policy). Not patched.
- **Impersonation policy for preference writes is inconsistent across three surfaces**
  (matrix: no check; push card: refuses all; telegram card: refuses only connect). Not
  patched — a product decision.

## Checked and sound (not reported)

- Gettext: the new push-open page strings are present and translated in all ten catalogues.
- The mentions `@` search: the storage pass's "no authorization" candidate does not hold —
  `where_people(:all)` applies `where_pingable/1` (the admin-area rule in SQL); no core
  LiveView opts into `Mentions.Live`, so no unauthenticated core path exists.
- `Channels.target?/3` module-channel semantics, `ChannelConfig`/`Prefs` transaction
  handling, `OpenLink` id shape validation, locale threading in both digest workers, the
  upload queue and SortableGrid JS, hook cleanup in the bundles, CSP nonces on every inline
  tag in the touched components, `SortParams`/`TableColumns` crafted-input guards.

## Verification

- Compile with warnings as errors; `mix format --check-formatted`; `mix credo --strict`
  (0 issues, 2,551 files).
- Targeted suites, all green: notifications unit + integration (344), utils + migrations
  (1,538 + 66 doctests), storage + media filters + company notification link (579), CSP helper
  + repo-wide inline-tag scan, number formatter, security notices (the new test verified to
  fail without its fix), routing, type options.
- Full unit suite (`test/phoenix_kit/`, `test/phoenix_kit_web/`, `test/modules/`):
  13,298 tests + 134 doctests, 18 failures — **all 18 in OAuth test modules none of which
  this review touched, and all pre-existing**: re-run with the changes stashed fails
  identically, and the failing assertions show leftover rows timestamped hours before this
  review (the shared scratch DB state the AGENTS.md warns about).
- `MediaStorageTest` has one failure — "the page names the library and both profiles…" —
  **identical with and without this review's changes** (verified by re-running both ways);
  the same shared-DB leftover state the Gemini review noted.
- Not run: `mix dialyzer`, `mix test.browser`, the JS suites (no JavaScript was changed).
