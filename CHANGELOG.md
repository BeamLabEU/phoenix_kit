## 3.15.0 - 2026-12-31

No new core database migration (latest stays V243). Reload the kit's vendored JavaScript
(`phoenix_kit.js`, `phoenix_kit_admin.js`, `phoenix_kit_upload_manager.js`) with this update.

### Added

- **A notification type can decide more for itself**, so a host can move its own emails onto
  the kit's notifications. All of it is optional, on a type or a sub-type of
  `notification_types/0`:
  - `channel_defaults: %{"email" => true}` has the type on for that channel until the person
    switches it off. A stored choice always wins, and a type that names no default stays off,
    as before.
  - `email: {Module, :function}` sends the type's own template instead of core's email, or
    nothing (`:skip`). Address checks, retries and error handling stay core's.
  - `render: {Module, :function}` writes the text for each reader, in their language.
  - `shown_to: {Module, :function}` decides who sees the line on the settings screens, where
    `preference_permission` cannot tell two roles apart.

  Guide: [Your App as a Module](guides/your-app-as-a-module.md), "Notification types of your own".
- **A host can hide notification types it has no use for**, core's included:
  `config :phoenix_kit, :hidden_notification_types, ["posts", "comments.reactions"]`. They leave
  the settings screens only; stored preferences are kept.
- **A host can order the notification types on the settings screens**:
  `config :phoenix_kit, :notification_type_order, ["orders", :rest, "account", "security"]`.
  `:rest` is where the types not named go. Which type owns an action does not change.
- **A host can set what each notification type does before a person chooses**, core's types
  included: `config :phoenix_kit, :notification_type_defaults, %{"security" => %{"inapp" =>
  false, "email" => true}}`. A stored choice always wins, and what is not named stays as declared.
- **A component can answer the `@` / `#` search of its own text box**: the field carries
  `data-mention-target={@myself}` and the component replies with `PhoenixKit.Mentions.Live.answer/2`,
  which can offer only some people (`only: [user_uuid]`), the people of one conversation whatever
  their roles (`people: [user_uuid]`), and only people (`kinds: [:user]`). The
  comments module uses it for threads that limit who can be mentioned.
- **A notification about work for a company opens as that company.** Someone who acts for an
  organization gets notifications on their own account, but the record opens only while they act
  for it. Such a notification now leads to a page that says so, with "Switch and open"; whoever
  already acts for the organization goes straight to the record, someone acting for an
  organization who clicks a personal notification (a push too, whether or not account switching
  is on) is asked to switch back first, and someone
  signed out signs in first. It covers the bell, the inbox, email, Telegram, SMS and push. The
  site says which organization a notification is for, with `notification_organization/2` on the
  record's handler or `"notification_organization_uuid"` in the metadata
  (`PhoenixKit.Notifications.OpenLink`).
  Guide: [Your App as a Module](guides/your-app-as-a-module.md), "Notifications for a company".
- Settings → Notification messages says when a notification sends an email of its own, so that
  editing the wording there changes only its summaries and the standard email it may fall back to.
- `ChannelConfig.type_enabled?/3` says whether a type is on for a channel, defaults included.
  **A module with a notification channel of its own** that checks this again before it sends
  should call it instead of `type_enabled?/2`, which knows only the stored choice.
- **Localized dates, numbers and live relative times:**
  - `PhoenixKit.Utils.Date` translates month names (including the in-date genitive form),
    weekday names, AM/PM (`%p`) and `strftime/3` formats, and adds `Utils.Date.for_viewer/3`
    (viewer timezone, site date/time formats, and locale).
  - `PhoenixKit.Utils.Number` adds locale-aware number formatting and `separators/1`;
    `<.formatted_number>` accepts `locale:` (including `Decimal` values in `:short` mode).
  - `PhoenixKit.Utils.Multilang.language_entry/3` is public.
  - `<.time_ago live>` and the `TimeAgo` hook format live relative times in the page's locale.
- **Shared migration-chain plumbing for external modules** (`PhoenixKit.Migrations.ModuleChain`):
  prefix-validated version markers, `guarded_constraint/4`, and runtime version reading that
  raises `ModuleChain.UnreadableError` instead of falling back to `0`. The module manifest
  generator now delegates `materialize/2` to `ExpectedSchema.Object`.
- **Core UI component improvements:**
  - `<.bar_chart>` gains an instant hover/focus readout (`hover={:overlay}`), `x_labels` /
    `y_axis` with rounded scales, and keyboard Tab stops (`focusable`).
  - `PhoenixKitWeb.SortParams` provides the server-side companion to `sort_header_cell`.
  - `<.draggable_list>` and `SortableGrid` add form mode (`input_name`), keyboard moves
    (Arrow keys, Home, End), a touch-hold delay, inline drag handles, string sort fields,
    `scope` / `group`, and an `:empty` slot.
  - `TableColumns` and `<.column_settings>` add per-column filter toggles.
  - `<.load_more>` adds cursor paging and a has-more mode; `<.stat_card>` adds a `plain`
    variant, a signed `delta` (integers, floats and `Decimal`), and an `:info` tip;
    `<.search_toolbar>` adds a clear button; `<.nav_tabs>` adds sizes; `<.status_badge>` adds an
    optional icon; `<.translatable_field>` and `<.decimal_input>` add `wrap_label`.
- **Account-gate helper** (`PhoenixKitWeb.Users.Auth.account_gate_path/1` and
  `account_gate_ok?/1`) returns the page that unblocks an unconfirmed or gated account (and
  refuses deactivated accounts consistently).
- **OAuth connection details on the API actor**: `PhoenixKit.API.Actor` now exposes the OAuth
  connection (`oauth_grant_uuid`) and application (`oauth_client_uuid`) when authenticating via
  an OAuth token.
- **Content-Security-Policy test helper** (`PhoenixKit.Test.CSP` — `assert_nonced/1,2`,
  `directives/1`, `nonce/2`, `inline_tags/1`) checks both Plug responses and LiveView HTML
  against a policy; [Content Security Policy](guides/content-security-policy.md) adds the
  profile picture hosts used by OAuth sign-in providers (including Facebook).
- **Oban pruner and schema checks:**
  - `mix phoenix_kit.doctor` adds an **Oban Pruner** check warning when finished jobs are pruned
    in under 24 hours (which can cause duplicate notification digests).
  - `mix phoenix_kit.update` generates an Oban schema step-up migration even when the dev
    database is already up to date if no project migration steps older databases there, and
    `ObanSchema.warn_if_behind/1` logs at `:error` and reports `:unversioned` schemas.

### Changed

- **Minimum `leaf` dependency raised to `>= 0.18.3 and < 1.0.0`** (0.18.3 fixes document
  replacement on `content` updates and adds `document_key` and suggestion avatar improvements).
- **Security lock update:** `mint` updated to `1.12.2` for a security advisory, along with
  routine lock updates (`mdex` `0.16.1`, `mdex_native` `0.5.1`, `hackney` `4.15.2`, `swoosh`
  `1.32.1`, `tailwind` `0.5.3`).
- **`bcrypt_elixir` 4.x is accepted** (`~> 3.0 or ~> 4.0`), so a host may stay on 3.x or move to
  4.0. The hash format is the same and existing passwords keep working (#1172).
- **Each notification digest now delivers in its own Oban job** (`DigestDeliveryWorker`) instead
  of sending inline during the sweep, preventing lost or duplicate digests and isolating one
  unreadable user setting from halting the rest of the sweep.
- **Every unique Oban worker explicitly sets `states:` without `:suspended`** so unique inserts
  succeed on hosts still running Oban schema `< v14`.

### Fixed

- **The column names on My Settings stay in view while the list scrolls** ("In-app", "Email", and
  so on), so it is clear further down the page what each switch is for.
- **My Settings' notifications are readable on a phone.** The columns squeezed the text into a
  narrow strip. Below the `md` width each line now has its switches under the text, each with
  its name, and a channel that is paused or not connected is a line at the top.
- **A new sign-in or a passkey change sent two emails** to someone who had Security on by email:
  core's own and the general one. Now it is core's own only, which still goes out with the switch
  off; My Settings says so. Wording edited for Security by email in Settings → Notification
  messages no longer reaches these events.
- **A new sign-in or a passkey change did not reach Telegram, push or another channel** when the
  person had Security off in the inbox, and rendered in the wrong locale or without its reason
  line when the inbox was on.
- **A type that has actions of its own beside its sub-types had no channel switch on My
  Settings**, so it could not be sent by email from there. It has one now, and a cadence. Push
  and Telegram cards no longer show interactive checkboxes for non-routable heading types.
- **Mail, connection-check and redaction hardening:**
  - Delivery errors and connection-check crashes (including positional arguments, `MatchError`
    tuples, thrown values and the arguments of a call that exits in `Integrations.Probe`) redact credentials, tokens and URLs before
    logging; test-send failures surface readable messages (`SendErrorMessage`).
  - Failed mail adapter sends log a redacted stacktrace without leaking the message body;
    `:mimemail` debug logging of subjects and addresses is suppressed at boot unless configured.
- **Storage, media browser and upload manager:**
  - Storage admin screens show readable error text instead of raw terms; non-numeric upload sizes
    no longer crash, and a zero upload size no longer rejects every API upload.
  - Re-uploading or restoring a file no longer deletes file records when storage fails to write
    bytes, closes the restore lock gap, and cleans up first-upload edits properly.
  - Unreachable or silent storage buckets are no longer treated as lost objects; lost image
    variants with database rows and missing objects are requeued without piling up jobs while
    storage is unreachable or when no buckets are enabled.
  - Annotated thumbnails no longer retain stale images after shape or image edits.
  - Media picker and upload panel fixes: video/audio filter crashes, failed saves no longer shown
    as uploaded (including `:incomplete_upload` in `MediaBrowser`), resumable upload cancel/delete
    races, re-entry duplicate sends/counts, `max_entries` drop/skip stalls, stale ref tracking on
    failed rows, and per-row error messages.
- **Mentions and resource visibility:**
  - Mention notifications are no longer sent to users who cannot open the record, evaluating all
    of a user's roles rather than only the default one.
  - Public user library files are now visible to their owner and members in `Annotations` mention
    visibility without requiring the admin `media` permission; `Integrations.ResourceLinks`
    ignores non-UUID inputs and checks `:system` ownership in one query without decrypting secrets.
- **Auth, rate limiting, activity and settings:**
  - `Activity.log` no longer closes the database connection after a failed or rolled-back
    transaction.
  - Saving Settings → Authorization no longer disables magic-link registration.
  - Referral code checks from unknown IP addresses no longer share one single-IP bucket; a
    dedicated site-wide limit (`referral_validation_global_limit` /
    `referral_validation_global_window_ms`) protects against abuse without blocking visitors.
  - LiveView reconnect form recovery no longer overwrites immediate-save settings or resends
    read-only sitemap selects; Organization settings no longer overwrites billing tax rate with a
    stale value; General settings reset preserves `notification_default_link` and refreshes the
    timezone select options.
  - Cookie consent banner honors "Hide for authenticated users" on core pages.
  - `<.date_input>` works on translated pages using `"Month Day, Year"` format (including
    digit-prefixed month names such as Japanese `"1月"` and Korean `"1월"`).
  - `SortableGrid` handles nested sortable lists without leaking child IDs into `ordered_ids` and
    avoids duplicate `input` events when two form-mode lists share one `<form>`; `TimeAgo` clears
    its timer when `data-datetime` is cleared or invalidated.
- **Further release-review fixes:**
  - A notification type whose `actions` is not a list no longer crashes the whole type
    registry — and with it every notification page and delivery; the field is dropped with a
    warning, as every other malformed field is.
  - A channel that raises when asked costs only its own delivery: routing answers no targets
    (logged by class), and the recipient's in-app row is still created.
  - A standalone notice that names its `:type` and brings a core-emailed activity (a new
    sign-in, a passkey change) no longer sends a second email beside core's own.
  - Notification failure logs name the exception's class only, never its message or an exit
    reason, which can carry data.
  - A `notification_organization/2` handler that raises is asked as no handler: the activity's
    metadata decides, so someone already acting for the company still opens the record instead
    of being asked to switch back.
  - `<.formatted_number format={:short} locale={…}>` keeps the fraction below the first
    abbreviation (4.7 rendered as "4", 999.95 as "999").
  - `PhoenixKit.Test.CSP` honors the end tags a browser honors (`</script x>`, `</style/>`),
    which previously ran the body scan past them and hid every tag after from the check.
  - The annotated-thumbnail temp file lives under the swept temp root instead of leaking in
    the system temp dir on a hard kill, and its job's enqueue survives a dead pool.
  - `CountryData.get_standard_vat_rate/1` accepts the float rates the countries data ships
    (CH 7.7, FI 25.5) instead of raising.
  - A host's `notification_type_defaults` written with atom keys (`security:`,
    `:email`) is read, as the order setting already is. A string key still wins
    when both are set.
  - `Activity.log/1` logs an exception's class and an exit's shape only, as
    `log_many/2` already did. A changeset that is refused names the action and
    the fields, not the values.
  - A digest delivery job with no readable expiry is cancelled. Marking it done
    would record a summary that was never sent.
  - A throw while choosing notification channels answers no external targets, as
    a raise or an exit already did, so the inbox row is still created.
  - A module `notification_types/0` that raises is logged by the exception's
    class only.
  - `<.formatted_number format={:short}>` no longer prints scientific notation
    when a value rounds to the next suffix (`999_950` was `1.0e3K`; it is
    `1.0M`). The same rounding in file sizes (`1_023_949` bytes was `1.0e3 KB`)
    steps up a unit. Below 1,000, `decimals` keeps that many places (`4.7`
    with `decimals={1}` was `4`).
  - Re-uploading a file onto an empty mount (the folder is there, empty, and
    records say it holds files) does not write the bytes onto that folder.
    A bucket that says the object is gone still receives them.
  - `<.draggable_list input_name>` posts one blank value (`[""]`) while the
    list is empty, rendered that way or emptied by a move, so the form still
    names that list. A blank entry is not an id, and it goes when an item is
    dropped in. A source list whose form is not the destination's is told of
    the move also when the destination is in no form at all.
  - A company notice with no record link opens the notification default
    (`/admin`) directly. Opening its switcher URL on purpose still switches,
    then lands on that default. A blank default still lands on `/admin`
    after the switch.
  - Recording a digest recipient that exits (a dead pool) no longer skips
    the inbox row written after it. The log names the exit, not the reason.

## 3.14.1 - 2026-12-27

### Fixed

- **`mix deps.get` failed on 3.14.0 in a host with `credo` as a dev/test dependency and no
  `jason` line of its own** ("Dependencies have diverged: the :only option for dependency
  jason"). 3.14.0 named `jason` as an optional dependency, and that line caused the conflict.
  Core no longer names it at all. A host needs no change, and a `{:jason, "~> 1.4"}` line added
  as a workaround can stay or go. Jason itself is still installed, because `swoosh`, `req` and
  `mdex` need it; Phoenix, Postgrex and ExAws keep using it by default.

## 3.14.0 - 2026-12-27

Run `mix phoenix_kit.update` for V242 (proof of the email address) and V243
(recipients of notification digests) **before the new code serves traffic**:
without the V243 table every digest fails and digest entries are lost.

Check before upgrading:

- **Automatic deletions are off after the upgrade**, also on a site where core used to
  delete old records by itself. Switch on the ones you want (see "Automatic cleanup").
- **A site linked to a console** has to add `{:phoenix_kit_console, "~> 0.2"}`.
- **A site that pins `mdex` below 0.16** has to raise the pin.
- **Tests of a host that assert the new-login alert or the magic-link email** need
  `config :phoenix_kit, :login_alert_mail, :inline` and
  `config :phoenix_kit, :magic_link_mail, :inline` in `config/test.exs`: both are now sent
  from a background task.
- **A script that runs `mix phoenix_kit.integrations.rotate_key`** without `--yes` now stops
  at a question when an installed module does not declare its encrypted columns.

### Added

- **ElevenLabs has a base URL** (`Providers.base_url("elevenlabs")`), so AI consumers can call its
  speech API without a hardcoded address. Its setup steps now say which permissions a restricted
  key needs (Text to Speech; read access to Voices, Models and User) and that a key can have a
  credit limit of its own. Test Connection no longer reports a restricted key as a bad one.

- **Record how an account's email address was proven.** `PhoenixKit.Users.Auth.email_proven?/2`
  says whether the holder proved the account's current address and nobody else had a way into the
  account, and `email_proof/1` returns `%{email, method, at, exclusive}`. `confirmed_at` does not
  say this: an administrator sets it. A proof is written by magic-link sign-in and registration,
  by OAuth when the provider asserts it verified the address (not Facebook), by the email change
  link, by the mailed password reset, by `confirm_user_from_external_proof/2` and by the
  confirmation link (`"email_link"`, accepted only when listed in `methods:`). It is dropped when
  the address changes or the account is unconfirmed. Existing accounts have none and there is no
  backfill; a password account confirmed by the emailed link or by an administrator stays
  unproven until a password reset, or `reset_credentials: true`. An account stops being proven
  when somebody else sets its password, or when a provider account is linked to it without the
  provider vouching for the address (Facebook), until such a reset. New column
  `phoenix_kit_users.email_proof` (migration V242). Every new proof is broadcast as
  `{:email_proven, user, %{method, at}}` on the admin users topic and on the account's own; a
  host or module LiveView subscribed to the users topic needs a catch-all `handle_info/2`.
  A module that keeps something of its own that signs people in implements the new
  `sign_in_credentials/2` callback, so that it is ended and counted with core's own.
  `Auth.reset_credentials_blockers/1` says, changing nothing, what would keep
  `reset_credentials: true` from ending with that proof (a live Settings -> API key in the
  account's name, a module that does not answer), and
  `confirm_user_from_external_proof(user, reset_credentials: true, only_if_exclusive: true)`
  refuses with `{:error, {:not_exclusive, blockers}}` instead of resetting. `reset_credentials:`
  takes a boolean; anything else raises.
  Guide: [Proof of the email address](guides/email-proof.md).

- **Offer the site's sign-in methods on any page.** `PhoenixKit.SignInOptions.for_page/2`
  lists the ways in that are on right now for the log-in or registration page (passkey,
  magic link, QR code, the OAuth providers and every enabled module's `sign_in_methods/0`
  entry), and `<PhoenixKitWeb.Components.SignInOptions.sign_in_options>` draws the block
  the log-in page shows, with a local `return_to` on every link. A module's own page
  (a checkout, say) gets exactly the enabled methods, and a method added later by core or
  a module appears there with no change. The passkey button is now a LiveComponent
  (`PhoenixKitWeb.Live.Components.PasskeySignIn`) that owns the challenge, so passkey
  sign-in works on any LiveView, which needs no `handle_event` of its own; it still ends at
  `PasskeyLoginComplete` through the one-time token. The log-in and registration pages use
  the same code. A visitor who is already signed in is offered nothing, and passkey only on the
  `site_url` host. On the log-in page a failed passkey now shows its message under the
  button instead of as a flash, and the browser's passkey suggestions in the email field
  need `data-passkey-suggestions` on the hook element, so a host that copied the old
  log-in markup loses them. The passkey button's DOM id is now `<block id>-passkey`
  (`auth-methods-passkey` on the log-in page, was `passkey-sign-in`), so a host's CSS or
  test that selected the old id needs the new one. The component's hook is `PasskeySignInComponent`; a tab that
  still runs the old `phoenix_kit.js` has an inert passkey button until it reloads.
  Guide: [Offering sign-in on your own page](guides/sign-in-on-your-own-page.md).
- **Media offline can check the host build before replacing a saved page.**
  Set `config :phoenix_kit, :offline, build_id: ...` to a public string shared
  by nodes serving the same build. A tab from a different build must reload,
  even when script names stay the same. See [Deployments](guides/offline-media.md#deployments).
- **Automatic cleanup tab and opt-in automatic deletions.** Every automatic deletion in core
  is now off until switched on (`PhoenixKit.Settings.prune_enabled?/1`): activity log,
  notifications, failed sign-in records, finished job runs, bucket log, trash (files and
  libraries), and decided API approvals. Upgrading never switches a clean-up on; `mix
  phoenix_kit.update` (including `--migrate-only`) and `mix phoenix_kit.doctor` report which
  switches are off. Settings → General gains an **Automatic cleanup** tab for the switches
  that had no admin page (activity, notifications, job runs, API approvals). Owners can now
  permanently delete a trashed library, and half-finished purges complete regardless of the
  auto-empty switch.

- **Notification digests for fanned-out recipients (migration V243).** Adds
  `phoenix_kit_activity_recipients` so users receiving fanned-out activity on an aggregated
  cadence (hourly, 12h, daily, weekly) are counted accurately in `DigestWorker` without
  duplicating per-event inbox rows or targeted entries. `DigestWorker` now pauses channels on
  permanent delivery failures, skips deactivated users and disabled modules' types, and avoids
  logging raw channel error payloads.

- **Key rotation covers module tables.** Modules can declare encrypted columns via the
  `c:PhoenixKit.Module.encrypted_columns/0` callback so `mix phoenix_kit.integrations.rotate_key`
  rotates them in the same transaction as core's own secrets.

- **Doctor checks for Email, missing cron workers, and vendored library tags.**
  `mix phoenix_kit.doctor` checks mailer/sender configuration, flags expected core/module Oban
  cron workers missing from the crontab (while respecting `testing:`, `plugins: false`, and
  `cron: false`), and warns when a root layout loads a vendored library with its own `<script>`
  tag.

- **Your own geolocation provider.** `config :phoenix_kit, :geolocation_providers` now also
  takes a module of the site or of a package that implements `PhoenixKit.Geolocation.Provider`
  (`name/0` and `lookup/1`). Core runs it with a time limit, and a module that raises or
  answers something unusable passes the lookup to the next provider. The built-in services and
  the defaults stay the same. An entry that is neither is now named in a log warning.
  Settings -> Users names the services the site has configured instead of the defaults.
  Guide: [Your own geolocation provider](guides/geolocation-providers.md).

### Changed

- **Confirming an unconfirmed account by an external proof now ends every way into it.**
  `confirm_user_from_external_proof/2` (a magic-link or OAuth sign-in of an account that was
  never confirmed) already replaced the password and ended sessions; it now also removes
  passkeys and linked provider accounts, and ends personal API keys and OAuth connections
  whatever `api_pw_change_revokes` says, so someone who registered the address first keeps no
  way in (a key made on Settings -> API in the account's own name is kept); the removals are
  logged as `user.credentials_ended`. On an
  already-confirmed account it takes `method:` and, only when asked, `reset_credentials: true`.
  An unknown `method:` or option raises.

- **Media offline: the deployment check reads pages with the browser's parser.**
  Before keeping a page, the service worker asks the tab that started the download to
  read the fresh HTML. The tab parses it in an inert `<template>` and lists its scripts
  and styles the same way it lists its own. In 3.13.0 the worker matched the HTML with
  its own regular expressions, and every new kind of markup (templates, `<noscript>`,
  SVG, MathML, CDATA) needed another rule. Tabs that have not reloaded since the
  upgrade do not answer, so their downloads are refused with "Reload the page".
  Guide: `guides/offline-media.md`, "Deployments".

- **Console moved to `phoenix_kit_console`.** The site-side Console agent, wake route, and
  Settings → Console page moved out of core into the `phoenix_kit_console` package; the
  `phoenix_kit_console_agent_links` table (V240) is handed over intact so existing links and
  their encrypted keys are preserved (and still covered by key rotation until the package is
  installed). A no-op `PhoenixKit.ConsoleAgent.WatchdogWorker` stub remains until 4.0 so
  existing Oban crontabs still boot; `mix phoenix_kit.update` removes the retired crontab line
  and both `update` and `doctor` warn sites with active links that have not added
  `{:phoenix_kit_console, "~> 0.2"}`.

- **Core's sitemap is frozen and steps aside for `phoenix_kit_seo`.** When `phoenix_kit_seo`
  is installed, core yields its sitemap routes, worker, rebuild trigger, module card, and
  doctor checks to it. Without `phoenix_kit_seo`, core keeps serving and regenerating the
  file-based sitemap, with Settings → Sitemap read-only. Core's Oban Lifeline floor is raised
  to 50 minutes to accommodate SEO sitemap builds; `mix phoenix_kit.update` raises a
  `rescue_after` at or below it.

- **JSON is encoded and decoded by Elixir's built-in `JSON` module instead of Jason.** The
  `jason` dependency is now optional; Phoenix, Postgrex and ExAws still use it by default. A struct that a
  host hands to the kit for encoding needs a `JSON.Encoder` implementation; `@derive
  Jason.Encoder` alone is no longer enough. `PhoenixKit.Utils.Json` gains `encode/1` and
  `encode_html_safe!/1`.

### Fixed

- **Markdown and HTML sanitizing work with MDEx 0.16.** MDEx 0.16 no longer brings its
  parser, so a site that got it through `mix deps.update` raised "MDEx needs a parser" on
  every page with markdown or sanitized HTML, and in every mail with a markdown body. Core
  now requires `mdex ~> 0.16.0` together with `mdex_native ~> 0.5.0`; `mix deps.update
  phoenix_kit mdex mdex_native` brings both (add `makeup` if it is locked below 1.2). A site
  that added `{:mdex_native, "~> 0.5"}` itself may keep or remove the line; one that added
  `mdex_pure` should remove it, or name its parser in `config :mdex, parser: MDExPure`. One
  that pins `mdex` below 0.16 has to raise the pin. **If your own code calls
  `MDEx.safe_html/2`:** `sanitize: nil` now switches the sanitizer off, where 0.15 applied
  its defaults; leave the option out, or pass `MDEx.Document.default_sanitize_options()`.
  Core never passes `nil`.

- **A page that mounts the audio recorder as a live component works again.** 3.13.0 added
  `send_label`, `send_icon` and `sending_label`, and the recorder raised a `KeyError` when they
  were not passed. That took down the comment composer (`phoenix_kit_comments`, attachments on)
  and the agent's chat panel (`phoenix_kit_agent`, voice on). All optional attrs now carry
  defaults in `mount/1`.

- **Installer, updater, status, doctor, and repair fixes.** Hardened `--prefix` validation and
  refusal of mistyped empty prefixes, fixed `phoenix_kit.repair` on slow statements and DB
  errors, suppressed `:debug` SQL logs in read-only Mix tasks even when `config/runtime.exs`
  sets `:debug`, fixed `phoenix_kit.install` `--dry-run` / exit status / `Ueberauth` guidance,
  recognized legacy `phoenix_kit_force_update_v*_to_v*` migration filenames in
  `phoenix_kit.gen.migration`, and made the doctor's missing-cron check see a bare-atom
  `plugins: [Oban.Plugins.Cron]` entry (with `cron: false` it previously answered "cron is
  disabled" and skipped the comparison, though Oban still runs the listed plugin).

- **Email, SES, and AWS fixes.** Prevented mailer exceptions from crashing callers, avoided
  duplicate sends after unknown SMTP outcomes, fixed account emails (magic link, welcome,
  registration, confirmation), fixed the Transactional email settings page and actor history,
  and made AWS/SES region probing and provisioning partition-aware and race-safe. An SMTP
  send, upload included, now ends after 60 seconds and is reported as one that may have gone
  out; `config :phoenix_kit, :smtp_send_timeout` (milliseconds) raises the limit for large
  attachments over a slow relay.

- **Storage deletion, orphan query, and own-bucket purge fixes.** Retries failed object deletes
  via `RetryObjectDeleteJob` without blocking future retries after completion, confirms
  deletion of system-managed children (edit backups, tile chunks) on a user's own bucket
  before removing the bucket row during library purge — tile chunks and manifests under
  `_tiles/`, whose keys carry no library prefix, are resolved through the library the
  deletion names, on the purge and the permanent-delete path alike — keeps the objects (and the
  hidden unedited original) of a file that something still uses when its library is purged,
  where they were deleted before the database refused the file — and schema-qualifies
  all core tables in `Storage.orphaned_files_query/1` for named-schema (`prefix:`) installs.

- **Account, sign-in, language, crawler, and admin review fixes.** Fixed `llms.txt` respecting
  the website password gate and showing host sections in preview; fixed `Languages.set_primary_language/2`
  looping on a stale ETS `:not_found` cache entry; fixed `confirm_action` double-clicks and
  stale-assign checks in admin Users and User Details; withdrew `email_proof.exclusive` on
  non-mailed password resets (`reset_user_password/2`, `mix phoenix_kit.create_owner`);
  prevented unconfirmed external-proof confirmation across concurrent email changes or deleted
  accounts; hardened repeated-slash redaction for one-time sign-in finish tokens in
  `API.OAuth.RequestLog`; and fixed malformed-param handling in `Session.add_account/2`,
  `MagicLinkRegistrationRequest`, `Notifications.Settings`, `Settings.Cleanup`, and
  `Invitations.validate_invitation_allowed/2`.

- **Media offline preserves the working copy across more deployments.**
  A changed script after a `<noscript>` fallback or before a moved `<base>`,
  an SVG script under an element named `noscript`, and stylesheets with extra
  spaces or multiple `rel` tokens now trigger a reload before replacement.

- **Media offline: a `<link>` inside inline SVG no longer blocks saving a page.**
  The browser never loads such a link, but the download counted its `href` as
  a file the page needs. When that address did not answer, the page could not
  be saved. In 3.13.0 this happened with `<svg><link rel="stylesheet">`.

- **Media offline: pages that the 3.13.0 check refused every time can be saved.**
  This affects a script URL with an encoded character (HEEx writes `'` as `&#39;`), a
  `<!--` inside an inline script, and `<plaintext>`. The check read each of them
  differently from the browser, so every download asked for a reload.

## 3.13.0 - 2026-12-20

Run `mix phoenix_kit.update` for V240 (Console links and the Oban watchdog)
and V241 (relationships between organizations). If your app pins Ueberauth or
its strategies directly, check the minimum versions below. Anyone partway
through OAuth sign-in during deployment will need to start again.

### Added

- **PhoenixKit Console.** Under Settings → Console, an administrator with
  `settings.security` can link the site to a console and monitor it alongside
  other sites. Signed check-ins start after confirmation and include the
  site name, URL and PhoenixKit version. The administrator chooses which
  additional items to share, such as migration status, job queues and user
  counts. Modules can declare items and on-demand reports with
  `console_items/0`. The live view uses an outbound WebSocket. See
  `PhoenixKit.ConsoleAgent` and `PhoenixKit.ConsoleAgent.Items`.

- **Relationships between organizations.** A relationship type can now join two
  organizations instead of a person and an organization: "Client of" on one side and
  "Supplier of" on the other, or one name for both ("Partner"). An Owner or Admin links
  two organizations on the organization's admin page, in a new Relationships row next to
  People; a Relationships tab lists every link with who added and ended it. Ending a link
  keeps it as history, and an Owner can delete an ended one. The row and the tab appear
  once such a type exists. A link grants no access: nothing that decides what a person
  may do reads it. Any organization account can be linked, managed or with a login of its
  own. An organization with a live link cannot be changed to a person account. Host code
  uses `PhoenixKit.Users.AccountLinks` (`host_add/5`, `host_update/5`, `host_remove/4`,
  `linked/2`, `linked?/3`) and `RelationshipTypes.ensure/3` with
  `from_kind: "organization", to_kind: "organization"` and, for one name on both sides,
  `mutual: true`. Migration V241 adds `phoenix_kit_account_links` and
  `phoenix_kit_relationship_types.mutual`; rolling it back deletes the types between
  organizations and their links. Plan: `dev_docs/plans/2026-11-07-account-relationships.md`.
- **MCP switch on Settings → API.** A third switch decides whether the private and the
  public API are also served over MCP (`/mcp/admin`, `/mcp/public`). It is on after the
  upgrade, so existing MCP clients keep working, and it opens nothing by itself. With it
  off the MCP endpoints answer 404, MCP OAuth sign-in is off, the public guide and
  `/llms.txt` describe REST only, and "My API keys" names no MCP address; REST is not
  affected. The setting is `api_mcp_enabled`; code asks
  `PhoenixKit.API.Config.endpoint_enabled?/2`.

- **An Offline mode switch in Settings.** Settings → General → Features now has
  "Offline mode", off by default, and lets an administrator give it to everyone or
  only to people acting in chosen roles. It covers offline annotating in the media
  viewer and the browser outbox modules can use. Until someone saves it, a site keeps
  what its config says (`offline_annotations: true`, `config :phoenix_kit, :offline,
  enabled: true`). The settings are `offline_mode_enabled` and `offline_mode_roles`.
  Module code asks per person with `PhoenixKit.Offline.available_for?/1` (and
  `enabled_for?/1`); `OfflineMarker` already does. Turning it off deletes nothing on
  devices: the outbox goes at the next logout, and a device keeps Etcher's offline
  worker until its site data is cleared.
- **Media folders offline.** With offline mode on, "Go offline" in the account menu
  downloads the open Media folder (and, if chosen, its subfolders) to the device: the
  photos in the sizes the grid and the viewer use, every page of each folder, each
  photo's viewer and its drawing. At most 300 photos and 1024 MB per folder by default
  (Settings → Media, `storage_offline_max_files` / `storage_offline_max_mb`; the setting
  `storage_offline_folders` turns the offer off). With no connection the page keeps
  working: folders and their pages open in place, photos open in the viewer and can be
  drawn on, and an "Offline" mark beside the account menu counts what waits to be sent.
  Back online, each drawing is merged with what changed on the server meanwhile and sent
  (`GET`/`PUT <prefix>/api/media/offline/files/:uuid/shapes`, with a revision: a write
  merged against a drawing that has changed since is refused with `409` and merged
  again). A save from the online viewer at the same moment is not undone by it; a shape
  changed both ways keeps the last save, as between two viewers. A folder is marked
  ready only once every file, every page, the page itself and the kit's scripts it needs
  are on the device; an interrupted download or refresh stays "not ready" and the next
  one finishes it, and a file whose version changed during the download is fetched again
  with a new manifest; a photo whose edit is rendering (or failed) or whose size is not
  made yet is not downloaded until it is. A folder of more than 200 pages is refused.
  The kit's scripts may be on another origin (`phoenix_kit.js`, `phoenix_kit_modules.js`,
  `PHOENIX_KIT_LIB_BASE`) and may be loaded as modules: that origin must send CORS
  headers, or the scripts cannot be checked and the folder is reported not ready, with
  the reason. A host script of another origin that the page cannot start without can be
  marked `data-pk-offline-required`. Optional scripts download in the background.
  A saved page stays active until its replacement and all required assets have
  been written, even if a response cuts out halfway. This can take space for two
  copies of the page and scripts. If the page now references different assets,
  Media asks you to reload and retry. Only folders Media lists for the person
  can be downloaded: a hidden library a module keeps to itself
  (`media_listing: :none`) cannot.
  Core serves one service worker for this and Etcher's offline mode
  (`PhoenixKit.Offline.worker_url/0`); it answers kept page copies only for the account
  that kept them (the account of the latest request, whatever order the answers come
  in), Etcher's copies and the host's own pages included, and a drawing made
  offline is sent only by the account that made it. A copy has to name its account:
  kit pages carry `x-pk-user`; a host page that Etcher keeps offline needs
  `PhoenixKit.Offline.stamp_identity/1` in its pipeline, or it does not open offline. A
  page that loads slowly is waited for; the worker falls back to a kept copy only where
  one exists. Version your asset URLs (`mix phx.digest`): the worker cannot tell that a
  file changed behind an unchanged URL. Guide for hosts: `guides/offline-media.md`
  ("Media folders offline" on HexDocs); for contributors:
  `dev_docs/guides/2026-12-11-offline-foundation.md`.
- **Upgrading from 3.12 with Etcher's offline annotating in use:** let each device send
  what it drew offline before the upgrade (open the drawings online). A drawing kept
  under 3.12 names no author, so 3.13.0 never sends it; it stays on the device, the
  logout question counts it, and the logout deletes it. A page Etcher kept under 3.12
  opens offline again once it has been opened online under 3.13.0.
- **Logging out takes the device's offline copies with it.** A logout link first checks
  what the device keeps: with changes not sent yet the kit's dialog asks "Log out and
  delete unsent changes?" with the count, and Cancel keeps everything. Then the outbox,
  every kit cache, the downloaded folders and Etcher's offline copies are deleted. A
  logout that came another way is caught by the next page. Modules register what they
  keep with `PhoenixKitOffline.source/2`; `PhoenixKitConfirm.ask/1` is the kit's confirm
  dialog from code.
- **Sign-in methods from modules.** A module can add buttons to the log-in and
  registration pages with the optional `sign_in_methods/0` callback
  (`PhoenixKit.SignInMethod`), shown after the built-in methods while the module is on.
  The button links to the module's own controller, which must check that the module is
  on, rate-limit, pass `return_to` to `log_in_user/4` and, when it creates accounts,
  pass `first_owner:` and `site_wide: true` to `Auth.register_user/3`.
- **The recorder's finish button can be named** (`send_label`, `send_icon`,
  `sending_label` on `<.audio_recorder>`), for a page that attaches the clip rather than
  sending it.

### Changed

- **Etcher 0.33.0 or later is required** (it was 0.29.4) for Media offline. Run
  `mix deps.update etcher` if your lock holds an older one.
- **Geolocation uses HTTPS providers.** The lookup of a sign-in's address now tries
  ipapi.co, then ipwho.is, both over HTTPS, instead of ip-api.com, whose free tier is
  plain HTTP. Choose others with `config :phoenix_kit, :geolocation_providers,
  [:ipwho_is, :ipapi_co]` (`:ip_api` stays available). A list with no known name reads
  as the default, with a warning. The setting stays off by default.
- **Settings and modules from the command line.** Use `PhoenixKit.CLI` in
  release scripts and RPC calls. The deprecated `PhoenixKit.Console` still
  delegates to it. The Mix task names stay the same.
- **Sign-in with Google, GitHub and Facebook runs on Ueberauth 0.12.** The requirements are
  now `ueberauth ~> 0.12`, `ueberauth_google ~> 0.14`, `ueberauth_github ~> 0.9` and
  `ueberauth_facebook ~> 0.11` (they were `~> 0.10`, `~> 0.12`, `~> 0.8`, `~> 0.10`, so a
  host that updated its lock already resolved the new releases, which PhoenixKit had not
  been adapted to). What a host notices:
  - **A sign-in that was under way during the deploy has to be started again**: Ueberauth
    0.12 keeps its state in a cookie per provider, under a new name.
  - **The callback URL sent to the provider is worked out by PhoenixKit**
    (`PhoenixKitWeb.Plugs.EnsureOAuthScheme`) and no longer by Ueberauth, which stopped
    reading `X-Forwarded-Host` in 0.12. The host is `X-Forwarded-Host` from a trusted
    proxy (`config :phoenix_kit, :trusted_proxies`; from anyone else the header is now
    ignored, where Ueberauth 0.11 believed any client), else the `Host` header. A host
    application needs neither `Plug.RewriteOn` nor Ueberauth's deprecated
    `trust_forwarded_headers` for sign-in to work behind a proxy that replaces `Host`
    (Apache without `ProxyPreserveHost`). If nginx terminates TLS, add
    `proxy_set_header X-Forwarded-Host $host;` alongside the `Host` directive
    so nginx overwrites any forwarded host supplied by the client.
  - **`config :phoenix_kit, oauth_base_url:` now decides the whole callback address**:
    scheme, host and port, ahead of every header. Before, its host never applied and a
    proxy's `X-Forwarded-Proto` overrode it altogether. A host that set it should check
    that it names the public address; one that never set it is not affected.
  - A `?scope=` on a sign-in link is ignored (the strategies' new default), so a crafted
    link can no longer make a visitor grant the site's OAuth app more than it asks for.

- **The permissions matrix keeps its role names in view.** The table on
  `/admin/users/permissions` scrolls in its own area, no taller than the screen, and its
  header row is pinned to the top of it, on a phone too. The group headings ("Full
  Access", "Core Sections", …) keep their label at the left edge while the role columns
  scroll sideways.
- **Settings → API wording.** "Admin API" is now "Private API (with a key)" and the public
  side "Public API (without a key)": "admin" here never meant the admin area, whose path
  a host can rename. The section is titled "Access" and its tab "Access and modules"
  (both said "Switches"). Each switch shows the address it opens. The description no longer
  speaks of a catalogue, prices and stock, and the examples on the page name no module.
  Settings, addresses and code keep their names (`api_admin_enabled`, `/api/admin/v1`).

- **Modules page: two tabs.** Installed lists every installed module in one grid, on or
  off; Available lists the packages that are not installed. The Active and Disabled tabs
  are now a filter of the Installed tab (All, Enabled, Disabled). A module switched under
  a filter keeps its card in place until the filter changes, so enabling a module no
  longer removes its card and its Configure button. A newly installed module is on the
  page's first view. The tab and the filter are in the URL (`?tab=available`,
  `?show=enabled`, `?show=disabled`); the old `?tab=active`, `?tab=disabled` and
  `?tab=not_installed` links still open the matching view.
- **A disabled module's page** redirects to the disabled modules with that module's card
  marked and its switch focused (`?show=disabled&module=<key>`).

### Fixed

- **Files a site module referenced from its own tables are no longer trashed as
  orphans.** The orphan check applied a module's `file_references/0` only to tables in
  `public` named `phoenix_kit_*`. Two uploads of the same bytes at once no longer crash
  the second, and `POST /api/upload` and avatar uploads handle a duplicate.
- **The media viewer stays in Annotate** when you move to the next or previous photo, on
  a photo shown with its drawing burned in too. A newly opened viewer still starts in View.
- **A hidden admin page lights its parent tab** in the sidebar (`parent:`), and only one.
- **The user dashboard's stylesheet** loads under a URL prefix (it answered 404).
- **Console sharing stays suspended** after a fork or quarantine, including
  across failed check-ins, local pauses and live connections on other nodes.
  Sharing resumes after the console acknowledges a check-in. An old settings
  page can no longer resume a revoked link or crash when another administrator
  forgets the link.
- **A switch on Settings → API does what it was clicked for on a page that is behind.**
  The private API, public API, MCP and password switches flipped the stored value, so on
  a page another admin (or another tab) had got ahead of, switching the API off switched
  it back on and said it was saved. Each switch now asks for the state it does not show,
  and a second click for the same state changes nothing.
- **The organization search no longer takes the page down** for a term with a NUL
  character in it, or one that is not text (the People and Relationships rows of a
  user's admin page).
- **Modules page** follows a module switched on or off in another session. The admin
  hook consumed the message before the page's own handler, so the page kept the old
  state until a reload.
- **GitHub sign-in asks for the `user:email` scope it was configured with.** The scope was
  written to the Ueberauth provider table, which the sign-in controller's dynamic calls
  never read, so GitHub was asked for no scope, the address list could not be read, and
  with `oauth_require_verified_email` on (the default) a first GitHub sign-in to an
  account that already existed was refused. The options PhoenixKit runs a provider with now come from
  one place, `PhoenixKit.Users.OAuthConfig.strategy_options/1`.
- **A provider that shares no verified email address gets a message that says so.**
  `ueberauth_github` 0.9 reports an address only when GitHub marks it verified; the
  visitor was told "Authentication failed. Please try again", which could not help. A
  sign-in through an existing link still works without an address and no longer blanks
  the address stored on the link. For Google, PhoenixKit passes
  `allow_unverified_email: true` and keeps judging `email_verified` itself, so an
  unverified Google address still opens a new, unconfirmed account (with the confirmation
  mail), is still refused for an existing one, and `oauth_require_verified_email` keeps
  its meaning.

### i18n

- The nine translation catalogues include the new Console, organization
  relationship, Modules and API settings messages.

## 3.12.0 - 2026-12-12

Run `mix phoenix_kit.update` for V239, which records when a session was last used.
Previously expired sessions stay expired. Update Leaf alongside PhoenixKit with
`mix deps.update phoenix_kit leaf` if the host has a version below 0.15 locked.

### Added

- **Connection alerts (#1104).** Choose watchers under Settings → Integrations. When a
  website OAuth connection can no longer refresh its token, the first failed request
  alerts the watchers in their own languages. Active Owners receive the alert if no
  eligible watchers remain. Reconnecting allows a new alert. Only people with access
  to website integrations see the alert preference.
- **Module notification channels (#1103).** Modules can supply editable message templates,
  previews and limits. Settings and delivery follow the enabled modules. Immediate
  and digest deliveries include a stable `source_uuid` for deduplication.
- **Date and time inputs (#1105).** `Core.DatetimeInput` provides `datetime_input` and
  `time_input` in the site’s formats and time zone. The date and time field shows the
  equivalent local time when the browser has a different offset.
- **Offline support for module authors (#1106).** Pages can opt into connection status and
  a warning before leaving with unsent work. The optional IndexedDB outbox partitions work
  by user and namespace and requests a wipe on logout. Modules control replay.
- **Action confirmations (#1105).** Use `confirm_button` for a two-step action or
  `confirm_attrs/2` to customize the confirmation dialog. Plain `data-confirm` now opens
  the kit’s dialog. Hosts with their own confirmation handler can put
  `data-pk-native-confirm` on `<html>` to avoid asking twice.

### Changed

- **Leaf 0.15 (#1107)** enables the slash menu and table controls by default. Editors
  that need the HTML tab can set `html_mode={true}`.
- **Admin navigation (#1102, #1105).** Phone headers fit two lines of title text and the
  logo links to the parent page when available. Edit pages show the record name in the
  header and keep the edit action in the browser tab. Session menus put Revoke all last.
- **Language names (#1105)** omit the region for a single variant by default. The
  Languages settings can keep regions visible. Grouped switchers respect the requested
  languages, custom labels and hidden selection.
- **Shared components (#1101, #1105).** Status badges accept a custom color and a
  single-line option. Accordions animate both opening and closing.

- **A session now expires after 60 days without use, not 60 days after sign-in.** A session
  lived exactly 60 days from sign-in however often it was used, so someone active every day was
  signed out on day 60 to the second: the open tab went on working, and the next page load
  showed them signed out with no message. V239 adds `phoenix_kit_users_tokens.last_used_at`
  (backfilled from `inserted_at` for session rows, so an expired session stays expired), and
  every expiry check reads it: the session lookups, the organization (acting) session's check
  of the person's session it is bound to, the cross-domain handoff, and the lists, counts and
  "Expires" dates of the sessions pages. The period is defined once,
  `PhoenixKit.Users.Auth.SessionValidity` (60 days, no absolute cap, not a setting: the expiry
  is computed when a row is read, so changing the period would revive expired sessions or end
  live ones at once). `inserted_at` keeps meaning "when the person signed in": the passkey
  freshness window, the age a handoff inherits and the "Created" date still read it.
  - **Renewed on use, at most once a day.** `Auth.touch_session_tokens/1` is one conditional
    `UPDATE` that moves `last_used_at` only on a session that is still alive (an expired one is
    never revived) and was last written a day or more ago. An HTTP request calls it where the
    session is resolved: `PhoenixKitWeb.Plugs.Integration`, which every host has in its
    `:browser` pipeline (so a host's own pages renew without the fetch plugs), and the
    `fetch_phoenix_kit_current_user` / `fetch_phoenix_kit_current_scope` plugs. A marker in the
    session (`pk_session_used`) spares every other request of the day the query. A connected
    LiveView mount renews too, since a long-open tab makes no HTTP requests. Best effort: a
    failed refresh serves the request; a request refused by strict session fingerprinting
    renews nothing.
  - **What a use renews.** The active account's session and the root of the browser's account
    stack (the sign-in the remember-me cookie and the accounts mirror are bound to); an acting
    (organization) session renews the person's session it is bound to in the same statement.
    The other accounts of a stack are not renewed: one nobody switches to expires 60 days after
    its last use.
  - **The remember-me cookie follows the session.** The request that renews re-issues the
    remember-me cookie, and the accounts mirror cookie with it, with a fresh 60 days, but only
    when the browser already holds the cookie, only while `remember_me_enabled` is on, and only
    for a remembered session that is part of this browser's sign-in and still alive. A
    session-only sign-in never gets one.
  - **A handoff continues the idle clock too.** The session it signs in takes the source
    session's `last_used_at` as well as its `inserted_at` (`:inherit_session`), so handing a
    session over never hands out a fresh 60 days.
  - **The sessions admin page shows "Last used"**, and "Expires" is 60 days after it. The
    "Active sessions" list of a person's own settings shows the session's last use, or the
    device's last sighting when that is later.

### Fixed

- **Two-step actions.** Changing a button’s action or target between clicks now
  requires a fresh confirmation, even when LiveView keeps the same element ID.
- **Uploads (#1094, #1095, #1097).** Drop zones queue files, single-file picks queue once,
  and LiveView 1.1 resumable uploads stop on cancellation or navigation, including during
  the initial offset check and chunk hashing. Cover picks stay out of the media browser’s
  resume list. Opening the browser skips an unused orphan count (#1099).
- **Concurrent OAuth requests.** A late response cannot overwrite a disconnect, mark
  replaced credentials as broken or issue a stale alert. A request by connection name
  uses the same connection for its retry. Trying to refresh a disconnected account
  or an API key leaves its status intact. Two requests that renew the same expired
  token at once both go through: the one that saves second uses the stored token.
- **Notification delivery.** A module that exits while listing its channels or identifying
  one no longer prevents other channels or the inbox from receiving a notification.
  Saving Telegram preferences preserves hidden choices. Immediate delivery uses the
  channel an enabled module shows in settings, even when a disabled module registered
  the same key first.
- **Offline edits.** Acknowledged edits stay cleared after a connection loss. Outbox
  writes enforce the entry limit across tabs, and expiry cleanup preserves newer edits.
  When local storage is available, even an idle tab detects a completed logout wipe.
  A browser that aborts an IndexedDB write (the outbox is full, or a logout or wipe
  landed mid-write) reports that reason. Typing while a reconnect is settling still
  warns on leave if the connection drops again within 30 seconds.
- **Confirmations.** A mouse click confirms a two-step button LiveView replaced under
  the same id. Alt-click on a plain confirmation link keeps the browser's own save
  action. A LiveView link, a `phx-click` and a two-step link still ask.
- **Time zone.** A stored site zone that is neither a named zone nor a legacy offset
  stays UTC on General, Users and Authorization settings. Saving one of those pages
  no longer replaces it with the first zone in the list.
- **Session renewal.** An expired organization token cannot extend its manager’s session.
  A request that changes accounts checks the new account’s fingerprint separately.
- **Media processing.** Temporary job directories include the file UUID so installations
  sharing a temporary directory can use the same job numbers. Cleanup skips linked parent
  directories and reserves the job directory while removing it.

- **A processing job killed at its timeout no longer leaves its files in the temp dir.** Every
  temp file was removed in an `after`, which does not run when Oban kills a job, so each killed
  attempt of `ProcessFileJob` left the downloaded original and its partial renditions in
  `System.tmp_dir!()`, and the retry downloaded a fresh copy (one host collected 6.6 GB). An
  attempt now writes into its own directory under `System.tmp_dir!()/phoenix_kit/`, removed when
  Oban reports the killed run and emptied by the next attempt, and a sweep on every node (at boot
  and hourly, `config :phoenix_kit, :temp_file_max_age`, default 3 hours) removes what is left,
  including the `phoenix_kit_<hex>` files earlier releases left directly in the temp dir. A file
  whose last attempt was killed is now marked `"failed"` instead of staying `"processing"`.

- **FFmpeg stops when its job is killed.** It ignores `SIGPIPE`, so a killed job's transcode
  kept running to the end. FFmpeg and ffprobe now run under `Storage.BoundCommand`, which kills
  the program when the process that started it dies.

- **Large videos get the time to be transcoded.** `ProcessFileJob`'s timeout was a fixed
  5 minutes, and the sizes of one run had a fixed 10-minute wait of their own, so a large video
  was given up on after three attempts with no renditions. The timeout now grows with a video's
  size (5 minutes plus 60 per GiB, at most 6 hours) and can be set with
  `config :phoenix_kit, :file_processing_timeout` (`base:`, `video_per_gb:`, `max:`, or one
  value in milliseconds, or `:infinity`); the sizes are waited for as long as the job runs.

- **A PDF in the media viewer shows all its pages on iPhone and iPad.** The viewer showed a PDF in
  an `<iframe>`, which WebKit on iOS and iPadOS (Safari, and every other browser there) draws as a
  picture of the first page: no scrolling and no second page. It is now an `<object>`, which those
  browsers scroll through like a desktop browser does. A browser with no PDF viewer gets a note and
  an "Open PDF" link in its place.

## 3.11.0 - 2026-12-06

No migration. On upgrade: update `phoenix_kit_emails` to 0.10.2 or later together with this
release (`mix deps.update phoenix_kit phoenix_kit_emails`). It sends its SQS polling through
`PhoenixKit.AWS.Request`, and an SES connection can now be saved in regions where ExAws has no SQS
endpoint, where an older emails poller raises. `mix deps.update leaf fresco etcher tessera` now moves those
libraries on their own; their requirements are open to the end of 0.x. Leaf now needs 0.14 or later:
a host locked on an older Leaf updates it together with this release (`mix deps.update leaf`). A link to
`/admin/settings` now opens the Settings overview, not General.

### Added

- **Settings opens on an overview with a search.** `/admin/settings` now lists every settings
  section the viewer can open, each with a sentence and links to its tabs, and a search across
  what the sections change: typing "time zone", "smtp" or "passkeys" shows where it is set and
  links to that tab. The search works in the language of the page and by the English name, the
  query is kept in the URL (`?q=`), and Enter opens the first result. The sections are the
  subtabs of the Settings menu entry, so a module's or the host's settings page is listed and
  found as soon as its tab exists, grouped under "Modules"; a module is described by the
  `description` of its `permission_metadata/0`, and a tab says what its page changes in its
  `metadata` (`description`, `keywords`, `search`; reference `PhoenixKit.Dashboard.SettingsCatalog`,
  guide: external module development, "Settings tabs and the Settings overview").

- **Every settings page has a ▾ in the header to jump to another settings section.** The admin
  header adds it beside the section's name (`Settings / Users ▾`, `Settings / Media ▾ / Buckets`)
  on any page whose `page_section_path` is `/admin/settings`, a module's included; a page sets
  nothing for it.

- **Amazon SES works in every SES region (#1088).** SES, SQS, SNS and STS requests go through the
  new `PhoenixKit.AWS.Request` (`config/2`, `request/2` for `:ses`, `:sqs`, `:sns`, `:sts` and
  `:iam`), which builds the endpoint and signing region itself when ExAws's own table lacks the
  region (Zurich, Osaka, Jakarta, Malaysia, Calgary, Spain, Israel, Mexico and others), keeps
  ExAws's config where it has one (China keeps `.amazonaws.com.cn`), picks the IAM endpoint by
  partition, and keeps a typed key pair even on a host with an instance role. The connection
  check and Setup Infrastructure worked in none of those regions before. `PhoenixKit.AWS.SESRegions`
  lists the regions with the SES API; `config :phoenix_kit, :ses_extra_regions` adds the host's own.
- **The SES region is picked from a list and checked with the key (#1089).** The `aws_region` of
  an Amazon SES connection is a required select (a saved region not in the list is offered as
  "<code> (saved)"), checked on the server at Create and Save. **Check regions** tries the typed
  key in every region and shows production, sandbox, paused, under review, not enabled, denied or
  no answer, with the verified domains; one check at a time per person, and it never saves.
  `PhoenixKit.AWS.SESAccount`, `SESRegionProbe` and `KeyPair` read an account in any region. The
  SES policies gain `ses:GetAccount` and `ses:ListEmailIdentities`.
- **SES setup instructions as tabs, starting from the region (#1090).** Both connection forms
  render `IntegrationsUI.setup_instructions/1`; an instruction section may carry `ways:` instead
  of `steps:` (shown as daisyUI radio tabs, filtered by scope in `Providers.instructions_for/2`).
  The first way is an AWS CloudShell script (`PhoenixKit.AWS.SetupScript`) that creates the IAM
  user with exactly the policy the module needs; the other is the console by hand.
- **One-click SES setup with a temporary admin key (#1091), system connections only.** Paste a
  temporary key that can manage IAM (an `ASIA…` key takes its session token), press one button,
  and the site creates the IAM user, its policy and its access key, saves the connection and
  deletes the admin key (`PhoenixKit.AWS.IAMProvisioner`). A root key and a key outside the
  commercial partition are refused, and the admin secret is kept out of the log.
- **Duplicate in the media browser (#1079, #1086):** a link to the same file in another folder,
  nothing copied. `MediaBrowser` takes `allow_link` (default `false`; never in a picker); the
  Media page offers it with `config :phoenix_kit, media_allow_link: true`, except to a viewer
  limited to their own files. The Move / Duplicate dialog is a `<.resizable_modal>` with an empty
  state, focus on Cancel, and an error flash when a move or link is refused while it is open.
- **The media browser has the admin lists' footer and a page size that fits the screen (#1084).**
  25, 50, 100 or Auto, kept per person (`"media"."page_size"` in the view preferences; the
  measured Auto size is never saved, it rides in the URL as `per_page` so a reload shows the same
  files). `pagination_bar` gains `ends` (first and last page) and an events mode for a
  LiveComponent.
- **The media viewer window resizes by its edges and corners (#1085)** from a 64rem viewport, its
  size kept per browser and per orientation; a double click on a grip resets it. `PkResizable`
  gains the opt-in attributes it needs.
- **Leaving a dialog with unsaved data can ask first (#1080).** `<.modal close_guard={:ask}>` (and
  `<.resizable_modal>`) answers Escape or a backdrop click on unsaved data with "Stay" / "Close
  without saving"; the default stays `:confirm`. `<.close_ask>` is public for a hand-written
  `PkDialog`, and `<.confirm_modal>` gains `keep_in_dom`, `actions_class`, `on_confirm` /
  `on_cancel` for a browser-only confirm. The media viewers use it (#1087): unsaved details, a
  comment draft or a staged file asks before close, the arrows, swipe, "Edit image" and the
  folds; a successful save no longer warns.
- **Paste to upload.** Files on the clipboard (a screenshot, a copied picture, files copied in the
  file manager) upload with Ctrl+V wherever they could be dropped: any `phx-drop-target` and the
  media browser's listing. With a dialog open only a zone inside it takes the paste; a paste into
  an editor or a text field stays there.
- **Cron entries written for a switched-off module are marked (#1076).** `mix phoenix_kit.update`
  and `install` still add them, now with a comment line above naming the worker and saying the
  job is expected to do nothing until the module is enabled, and the task output lists them.
- `PhoenixKitWeb.CSP.stamp_styles/2` puts the page's style nonce on the `<style>` elements of an
  HTML document shown in an `<iframe srcdoc>` (#1072).
- **The bucket pages follow running jobs.** The Buckets tab of Media settings and a bucket's own
  page read their totals and contents again while a storage job runs (debounced) and every 30
  seconds otherwise.
- **A stack's files can be put in any order.** `Stacks.reorder/3` takes the stack and its file
  uuids in the new order; the first becomes the cover. Files the list leaves out (ones the caller
  does not see, trashed ones) keep their order after the listed ones. It checks that the caller may
  edit every file of the stack, refuses a uuid that is not in the stack or one given twice
  (`:bad_order`), and announces the change on `phoenix_kit:media:file_changes` like the other
  stack functions.

### Changed

- **The General settings page moved to `/admin/settings/general`.** A link to one of its tabs at
  the old address (`/admin/settings?tab=datetime`) is sent on. The Settings entry of the sidebar
  opens the overview for everyone who sees it, instead of the first settings page they may open;
  the overview is gated by the same rule that shows the entry. `Auth.settings_landing_path/1`,
  which sent a visitor refused General to another settings page, is gone with the case it handled.
- **Leaf, Fresco, Etcher and Tessera are open to the end of 0.x (#1077, #1083):** leaf
  `~> 0.14` (0.14.0 and later; the 0.4–0.13 lines are no longer admitted), fresco `>= 0.17.1`, tessera `>= 0.3.13`,
  etcher `>= 0.29.4`, each `< 1.0.0`. A new release reaches a host through `mix deps.update`
  alone; the floors still move by hand when a fix must reach every host.
- **Membership of an organization through `users.organization_uuid` is authorized (#1078).**
  `Auth.set_organization/3`, `remove_from_organization/2`, `change_account_type/3` (when it writes
  or drops the tie) and `Invitations.create_invitation/4` take `actor:` in `opts`, while
  `PersonOrganizations.attach/4`, `detach/4` and the new `remove_member/3` (drops only that
  company's tie) take `actor` as their first argument — the session's
  `ManagedOrganizations.Actor`, requiring an Owner or Admin acting for themselves; the admin pages
  pass it. Before, the `users` permission alone was enough. A member invitation
  needs an Owner or Admin as inviter when it is made and when it is accepted; acceptance takes a
  confirmed address (or, where confirmation is off, an account older than the invitation or one
  holding its token) and re-reads the invitee and invitation under lock. The admin user form no
  longer changes the editor's own email.
- **Tailwind's `hover:` works on an iPad with a trackpad or a mouse (#1082).** The stylesheet the
  `:phoenix_kit_css_sources` compiler writes redefines the variant on `(any-hover: hover)`, for
  the host's whole stylesheet; phones still get no hover. `config :phoenix_kit,
  css_hover_variant: false` keeps Tailwind's own.
- The sitemap shown in a browser (the HTML sitemap and the four XSL styles) links CSS files served
  from `priv/static/assets` instead of inline styles, so a nonce Content-Security-Policy no longer
  strips them (#1073).
- `Integrations.Providers.all/0` and `used_by_modules/0` are cached per language, so a provider's
  name and instructions are no longer shown in the language of whoever asked first.

### Removed

- **`<.aws_region_select>`** (`PhoenixKitWeb.Components.Core.AWSRegionSelect`): unused in core and
  in the modules since the SES connection's region became a select of the provider (#1089).
- The opt-in CDN fallback of the vendored libraries (`config :phoenix_kit, library_cdn_fallback:`)
  (#1077). The setting is ignored, with a warning.

### Fixed

- E-mail previews (Email preview, Notification messages) keep their `<style>` under a nonce
  Content-Security-Policy (#1072), and the audio waveform keeps its shadow-root style
  (`cspNonce`, #1075).
- The account menu's language submenu accepts a press with an iPad trackpad in Safari (#1081).
- A failed settings read no longer marks an enabled module's cron entry as switched off.
- An OAuth client whose name is written with combining marks gets its connection again under
  Ecto 3.15, which counts `validate_length/3` in code points by default: an API key's name is
  counted in characters as a person counts them (up to 100 graphemes) and bounded by the column's
  160 code points on every Ecto version.
- The modal's Escape handling for inline LiveView edits, uncast uuids in the media browser's
  selection, and a dead-end flash after a refused invitation cancel.
- A security notice opens the tab where the reader acts on it, not the first tab of the account
  settings page: a new sign-in (bell and email), an administrator signing in for support and an
  account added to another sign-in session open **Sessions**, where a session that is not theirs
  can be ended; a passkey added or removed and repeated failed sign-ins open **Security**. The
  link comes from the new `tab:` option of `Routes.user_settings_path/1`, which a host's
  `user_settings_path` override ignores (the link then opens that page). Customised email
  templates keep working: the variable is still `security_url`.

### i18n

- New strings are in all nine catalogues: the Settings overview and its section switcher, the SES
  region select, Check regions, the setup tabs and the temporary admin key, Duplicate and the
  folder dialog, the media browser footer and page size, and the close-guard question.

## 3.10.0 - 2026-11-28

Two migrations, V237 (a watermark on variant sets) and V238 (a per-key API rate limit):
`mix phoenix_kit.update` runs them (`--migrate-only` runs only the database steps). On upgrade:
an install that has no Owner yet no longer makes its first registrant the Owner (create one with
`mix phoenix_kit.create_owner EMAIL` or the setup link each boot logs); commit the
`.phoenix_kit.exs` file the updater now writes; `mix deps.update phoenix_kit` moves leaf, fresco
and etcher to the floors this release needs.

### Added

- **A new installation gets a dedicated key for stored credentials.** `mix phoenix_kit.install`
  writes a generated `integrations_encryption_key` to `config/dev.exs` and `config/test.exs`, and
  makes the `:prod` block of `config/runtime.exs` read `PHOENIX_KIT_INTEGRATIONS_ENCRYPTION_KEY`,
  refusing to boot without it. The first saved integration is no longer met by the "protected only
  by a shared application secret" warning. Existing installations are not touched (a project with a
  PhoenixKit migration, an encryption key or a key store in its config is skipped, and
  `mix phoenix_kit.update` does not add the key): there the way is still
  `mix phoenix_kit.integrations.rotate_key`.

- **The kit's inline scripts and styles can carry the host's Content-Security-Policy nonce.**
  `config :phoenix_kit, csp_nonce_assign_key: :csp_nonce` (or `%{script: …, style: …}`) names the
  `conn` assign the host's own plug fills; every inline `<script>` and `<style>` the kit renders
  then has `nonce="…"`, in the kit's LiveViews after the socket connects as well
  (`PhoenixKitWeb.CSP`). Off by default, nothing changes without the setting. The HTML sitemap and
  the public API guide (cached documents) are not covered. Guide:
  `guides/content-security-policy.md`.

- **`mix phoenix_kit.doctor` checks the Content-Security-Policy setup**: a
  `csp_nonce_assign_key` of the wrong shape (it read as "no nonce" with nothing said) and the
  plugs of `pipeline :browser` that run after `PhoenixKitWeb.Plugs.Integration`.
- `PhoenixKitWeb.CSP.nested_session/1`, for a LiveView rendered with `live_render/3` that
  renders kit components under a nonce policy.

- **A person's card opens beside their name (#1065).** A click on a mention chip, or on any
  element with `data-mention-user="<uuid>"` (Enter or Space on a chip without a link), opens that
  person's card in a small box next to it (a bottom sheet under 640 px) instead of leaving the
  page for their profile. An element with `data-people="uuid,…"` (a task's assignee group) opens a
  side drawer with every person's card, at most 20. The card is
  `GET <prefix>/people/:uuid/card` (`PersonCardController`), checked against the viewer's live
  scope on every request: only a viewer of the admin area who passes its account gate (email
  confirmation, referral code; `WebAuth.account_gate_ok?/1`) gets one, the email, the Gravatar
  (a hash of the email; `<.user_avatar gravatar={false}>` is new) and "Open profile" only with
  the `users` permission or for oneself, and an unknown, inactive or service
  account is a bare 404. It is shown in the page's language. A card that cannot be loaded says so
  and the page stays where it is; modifier and middle clicks still follow the chip's link, and a
  chip inside an editor is left alone. A module adds buttons to the card with the optional
  `person_actions/2` callback of `PhoenixKit.Module` (a callback that raises, or a link off the
  site, adds nothing). From JavaScript: `window.PhoenixKitInternals.openPersonCard(uuid, el)` and
  `openPeopleDrawer([uuid, …])`.
- **`<.person_chip>`: one look for a person in text and in lists (#1065, #1067).**
  `UserInfo.person_chip/1` (imported everywhere) draws face and name as one piece on the line's
  baseline, sized in `em` so the line never grows, spans only so it fits inside a `<p>`, neutral
  and never underlined; with `uuid` it opens the person's card. `<.mention_text>` renders
  mentions with it, so a mention and a task's assignee look the same. Every face follows the rule
  of `user_avatar/1`: the uploaded picture placed by its stored crop, then the OAuth provider's
  picture, then Gravatar only when the viewer's `scope` holds `users` (a Gravatar URL is a hash of
  the address), then initials. `UserInfo.avatar_brief/3` gives that face as data
  (`%{url, style, initials, gradient}`), and the `@` list shows each person's face, name and
  `@username` with it.
- `PhoenixKit.Mentions.forget_source/2` takes a deleted record's words (`quote`, `preview`) out of
  every `mention.created` activity written in it or about it; the ping and its link stay. A module
  calls it when it deletes the record (feature-detect it) (#1065).
- `<.confirm_modal>` takes an `id`, so a page's confirm and a dialog's confirm in one document no
  longer share `pk-modal-<on_cancel>` (#1065).
- `PeoplePicker` takes `stacked`: the chosen people as one full-width card per row, the remove
  button at the right edge (default off) (#1067).
- **An optional Theme row in the account menu (#1067).** `UserDashboardNav.user_dropdown/1` takes
  `show_theme_switcher` (default `false`): a "Theme" row, signed in or not, with System and the
  light and dark theme of the configured pair as three icon buttons. The row brings
  `ThemeControllerScript` with it. `ThemeController` gets `mode: :inline` (a group of toggle
  buttons for a menu, `aria-pressed`), and the choice is stamped before the first paint as
  `html[data-theme-choice]` (`"system"` or a theme's name).
- **The language switcher under the sign-in and registration forms can be hidden (#1064).** The
  `auth_language_switcher_enabled` setting (default on; Settings → Authorization → Login Page
  Branding, a `settings.security` key) gates the dropdown `AuthPageWrapper` draws. An explicit
  `show_language_switcher` attr still wins.
- **`mix phoenix_kit.create_owner EMAIL`** creates a confirmed, active Owner, or promotes an
  existing account, with a password generated and printed once (`--password-stdin`, `--password`,
  `--force` to add another Owner). A password given for an existing account is set like a
  password reset: its sessions end (and its personal API keys and OAuth connections, with
  `api_pw_change_revokes`). A service user or a managed organization is refused. In a release:
  `PhoenixKit.Users.Setup.create_owner/2` through `bin/my_app rpc`. See "The first Owner" under
  Changed.
- **`mix phoenix_kit.settings` and `mix phoenix_kit.modules`.** `settings list | get KEY |
  set KEY VALUE | set KEY --stdin` over the keys the settings forms own (written through
  `Settings.update_settings/2`, source `"console"` in the history; unknown keys refused, secrets
  never printed), and `modules list | enable KEY | disable KEY` after the Modules page's
  dependency check (logged as `module.enabled` / `module.disabled`, mode `console`). The tasks
  boot the repo and a few kit processes, not the host application; a write needs `--yes` under
  `MIX_ENV=prod`. `PhoenixKit.Console` is the same for a release.
- **Field-level "what changed" for the activity feed.** `Activity.changes/2,3` builds
  `%{"field" => %{"from" => old, "to" => new}}` from a changeset or from before/after values:
  JSON-safe values, `only:` / `except:` / `redact:`, a secret-looking field (password, token,
  passphrase, a `*_key`, cookie, authorization, session id …) recorded as changed without its
  values, long strings and lists capped, an insert recorded from `nil`. `log/1`, `log/3` and
  `log_many/2` take `changes:` and store it under the reserved `metadata["changes"]` key, writing
  nothing when nothing moved.
- **Sitemap sources with millions of URLs.** A source may implement the optional `stream/1`
  callback and return a lazy enumerable: it is read in 50k chunks inside the source repo's
  transaction and written file by file, forces index mode, and stays out of the HTML listing and
  of domain files; a stream failing mid-way drops only that source's files. `Source` gains
  `streaming?/1`, `safe_stream/2` and `stream_repo/1`. Pattern: `lib/modules/sitemap/README.md`.
- While the Crawlers noindex switch empties the sitemap, `generate_all/1` and
  `Sitemap.regenerate/1` return `reason: :no_index` beside `total_urls: 0` and log the cause.
- `RobotsTxt.build/1` takes `extra:`, the host's own lines for the leading `User-agent: *` group
  (a `User-agent` line is refused).
- `Routes.locale_switch_path/3` takes `prefix: false`, for language links to the host's own pages
  outside the kit's `url_prefix`.
- `PhoenixKit.Migration.installed_version/1` (the schema version the database reports, at
  runtime) and `current_version/0` (the version this release ships), for scripted rollouts.
- **`PhoenixKit.Migrations.up_to!/2` for generated step migrations.** The step migrations
  `mix phoenix_kit.update` and `mix phoenix_kit.gen.migration` write now call it: a no-op on a
  database already at or past the target, a `BelowFloorError` naming the bridge release below the
  floor, never a silent success. A target past this release's chain raises `TargetAheadError`,
  from `up(version:)` too. Existing generated files are untouched.
- **`mix phoenix_kit.update --migrate-only`** runs the database steps with only the repo started
  (`Ecto.Migrator.with_repo/3`): it refuses a database below the floor, writes the core step-up
  migration from the version the database reports and an Oban schema step-up when due, runs
  `ecto.migrate`, then the installed modules' migrations. The host application never boots, so
  its pollers and bots do not start beside the running copy. Every step-up file goes into the
  repo's own migrations directory, and the run re-reads the installed version afterwards: a
  database still behind stops it with an error instead of a success line. `--no-start` writes
  its step-up the same way and checks the same.
- **`mix phoenix_kit.update` stops re-adding what a host removed.** Optional edits have stable IDs
  (`module_js_seed`, `oban_queues` and `oban_queues:<queue>`, `daisyui_themes`,
  `css_sources_import`, `theme_bootstrap`) and a committed ledger, `.phoenix_kit.exs`, records each
  as applied or declined. `--skip-patch ID` or an inline `phoenix_kit:skip ID` marker declines
  one, `--repair-patch ID` applies it again; a patch recorded as applied and now missing is
  treated as declined and listed at the end of the run. The first run records what is present.
  Required configuration and the body guard cannot be declined. `mix phoenix_kit.install` on a
  project that already has a ledger keeps what it declined.
- **`mix phoenix_kit.install` settles the proxy question.** `--trusted-proxy CIDR` (repeatable)
  writes `config :phoenix_kit, trusted_proxies:`; otherwise a terminal run asks (no proxy writes
  `[]` and silences the warning; `--yes` asks nothing and writes nothing). It also writes
  `project_title` (the humanized app name) and `hide_disabled_routes: true`. All three, and the
  dedicated encryption key, are for a new installation only (`PhoenixKit.Install.FreshInstall`:
  no PhoenixKit migration in any of the host's migration directories, and a database that does
  not report one); a re-run of install over an existing one writes none of them, apart from an
  explicit `--trusted-proxy`. `mix phoenix_kit.update` writes none of the three.
- `PhoenixKit.Config.project_title/0` reads `config :phoenix_kit, :project_title`: a string as
  is, `:host_app` for the host's humanized OTP app name, unset stays "PhoenixKit". Every fallback
  of the project title goes through it.
- **A watermark on chosen renditions (V237).** A variant set has a `watermark`
  (`Storage.Watermark`; NULL is none, so every existing set is unchanged): a strip below or over
  the bottom of the picture, or a corner mark, with a text (`{site_url}`, `{site_name}`) and/or a
  stored logo, on the sizes it names. It is drawn by ImageMagick after the size is made, never on
  the original, video renditions, PDF thumbnails or animations. It is part of each size's spec
  hash, so saving it (`VariantSets.update_watermark/3`, the Watermark card of a rendition profile)
  remakes only the sizes whose pixels change. A watermark that cannot be drawn leaves the clean
  rendition and logs an error. The logo must be an image anyone may see (not in a user library or
  a private one): it is refused when saved and again when drawn. Text uses the configured
  `annotation_font` or an installed font. The kit's image components (`<.image_set>`,
  `<.photo_gallery>`, the media gallery) offer no clean original of a watermarked file, nor a
  clean size wider than the narrowest watermarked one (`Watermark.public_renditions/2`); a URL
  to the original built elsewhere still gives the clean picture.
- **A public photo gallery.** `<.photo_gallery>` (`PhotoGallery`) renders a thumbnail grid and a
  `<dialog>` lightbox for stored files (variants as `srcset`) or plain URLs: swipe or arrow keys
  between photos; pinch, double tap, wheel and +/- zoom with pan; drag down, Esc or the backdrop
  to close; `:actions` and `:caption` slots per photo; focus trap and return; reduced motion. Its
  listeners are delegated in `phoenix_kit.js`, so it works on controller pages too.
  `PhotoGallery.open(id, index)` is the `Phoenix.LiveView.JS` that opens it at a photo
  (`open/3` adds it to an existing `js`).
- **A photo editor in the upload component, opt-in.** `<.file_upload edit_images>` opens a chosen
  or dropped JPEG, PNG or WebP in a dialog before LiveView sees it: crop (free or at a fixed
  aspect), turn a quarter, mirror. The result goes to the upload; other files go up untouched. A
  browser that cannot save the edit says so instead of uploading the original.
- **Form drafts, opt-in.** The `FormDraft` hook keeps a form's fields in `localStorage` or
  `sessionStorage` while the person types (never passwords, hidden, file or CSRF fields, nor names
  listed in `data-draft-exclude`; a password shown through `<.input password_toggle>`'s eye
  button stays out too: every password `<.input>` carries `data-draft-skip`, and a field marked
  `autocomplete="current-password"`/`new-password`/`one-time-code` is skipped), offers them back through `<FormDraft.form_draft_bar>` or a
  server event, restores only the fields the person changed, and clears them when the submitted
  form leaves the page or on `FormDraft.clear/2`. `<.simple_form draft>` wires both.
- **Per-key API rate limits and a total cap (V238).** `phoenix_kit_api_keys.rate_limit_per_minute`
  (NULL for every existing key) replaces `api_admin_rate_per_min` for that key, higher or lower.
  It is set on Settings → API's create form or a key's Rate limit dialog, taken by
  `Keys.create_key/4` (not for personal keys), copied on rotation, and changed with
  `Keys.update_rate_limit/3`, which needs `api` and the right to manage the key and writes a
  permanent `api.key_rate_limit_updated` entry. The new `api_total_rate_per_min` setting (empty by
  default: no total) caps what all keys spend together; a call it has no room for is refused
  before the key's own bucket is charged. Keys without a limit of their own, on an install
  without the total, are limited exactly as before.
- **`PhoenixKit.Plugs.RateLimit` for the host's own routes**, on the counters the kit already
  keeps: `bucket:`, `key: :ip | :user | fun/1`, `limit: {n, unit}`, optional `cost:`. Answers 429
  with `retry-after`, and lets a request through when the limiter itself fails.
- **Host API tools may keep their own names.** A host tool may use an undotted name
  (`[A-Za-z0-9_-]+`) and list `aliases:`. An alias resolves to its tool before scopes, rights,
  rate limits and confirmations see the call, listings show only the name, and
  `api_disabled_tools` hides a tool named there by an alias.
  `ModuleRegistry.check_api_tool_names!/1` raises at registry start (and in `register/1`, `rescan/1`) on a name or alias that collides
  with another tool or a reserved namespace. Dotted names alone keep the old rule.
- **Host sections in `/llms.txt`.** `config :phoenix_kit, llms_txt_sections: {Mod, :fun}` is
  called with `%{base_url:, locale:, host:}` and returns markdown or `[%{title:, body:}]`. It runs
  in its own process under a deadline; a raise, exit, timeout or wrong shape is logged without
  request data and the file is served without the sections, and the callback is not asked again
  for 30 seconds; the callback also ends itself after the deadline when the request process is
  gone. Answers are cached per host and locale.
- **`phoenix_kit_routes(root: ...)`** chooses which files the kit declares at the site root
  (`:all`, the default and today's table, `false`, or a list of `:mcp`, `:llms`, `:sitemap`,
  `:well_known`, `:sitemap_assets`); a group left out is free for a host route. With
  `config :phoenix_kit, hide_disabled_routes: true` (default false) the sitemap's stylesheets and
  its `sitemap.html` redirect answer 404 while Sitemap is off, as the other root files already do.
- **Language links for the host's own `/:locale` pages.** `PhoenixKit.I18n` (`enabled_locales/0`,
  `languages/0`, `resolve_segment/1`, `localized_url/3`, `hreflang_links/2`, `language_links/2`)
  builds them from the kit's Languages settings, with a host URL function or an explicit
  `strategy:` (`:path`, `:query`, `:kit`). `PhoenixKitWeb.Plugs.HostLocale` (a plug and an
  `on_mount`) checks the segment against the served languages (404 on an unknown one, or
  `on_unknown: :primary`), redirects a prefixless primary's segment and other spellings, sets
  Gettext and the `current_locale` assigns, and warns when a wide `/:locale` scope captures a kit
  path. Headless `<.language_switcher_items>` (slots) and `<.hreflang_tags>` render over them (with
  `strategy:` they need `context` or `current_path`, and raise without, instead of linking every
  language to its home page); the daisyUI switchers are unchanged. Absolute links read the site
  URL through the settings cache (`Routes.cached_base_url/0`), not one query per link. Guide: `guides/locale-routing.md`, "Host locale routes".
- **A host or a module can refuse to serve a stored file.**
  `config :phoenix_kit, :file_access_guard, {Mod, :fun}` (or a list) and the optional
  `file_access_guard/2` callback of `PhoenixKit.Module` are asked before `/file/...` (every
  variant), `/api/files/:uuid/info`, `/api/files/:uuid/unedited` and the image tiles serve a file.
  `:allow` serves as before, `:private` serves it `private, no-store` and never as a redirect to a
  bucket URL, `:deny` is the 404 of a missing file; a guard that raises or answers anything else
  denies. On `/file/...` the URL token is checked before the guard is asked. `:allow` is served
  with public cache headers, so a file a guard denies to anyone must be answered `:private` to
  everyone it lets through. The kit's own media screens use the guarded route, so a guard must
  let the people who manage the files through (as `:private`). A file in a public bucket reached at the bucket's own URL is not guarded.
  With no guard declared nothing is called. Contract: `PhoenixKit.Modules.Storage.AccessGuard`.
- `Storage.RemoteFetch.download/2` takes a documented `resolver:` for a caller with its own
  allowlist (a LAN host it trusts); `:unsafe_resolver` keeps working as its old name.
- `Scope.user_id/1` is back as a deprecated alias of `user_uuid/1`, so code written before the
  rename compiles again, with a warning.

### Changed

- **The kit's own pages no longer depend on where the host's nonce plug sits.** The kit's
  routes read the nonce again after the whole `:browser` pipeline, and its hand-written pages
  read it from the connection. The order still matters for kit components on the host's own
  pages; one log line says so when a nonce appears after `Plugs.Integration` has run.
- **The fallback root layout loads `phoenix_kit.js`** (and `phoenix_kit_modules.js`) when the
  host serves them from `/assets/vendor/`. A page rendered under it had no listeners for the
  kit's controls unless the host's `app.js` imported the bundle.
- **Including `phoenix_kit.js` twice on a page is a no-op.** Only its first section was guarded;
  the later ones installed their listeners again.
- **The kit renders no inline event handlers.** The `onclick`, `onerror`, `onfocus`, `oninput`,
  `onscroll` and `onsubmit` attributes of core's components (copy buttons, dropdowns that close
  after a choice, broken-image fallbacks, `<.decimal_input>`'s zero, the language search, the
  preview card's carousel, the cookie-consent buttons) are replaced by `data-pk-*` attributes and
  listeners in `phoenix_kit.js`, so they work under a `script-src` without `'unsafe-inline'`. A
  host that loads an older copy of `phoenix_kit.js` loses those behaviours until the file is
  refreshed (`mix compile` or `mix phoenix_kit.update` does it). A handler a host passes to
  `<.decimal_input>` is rendered unchanged and still runs after the kit's.
- **The username suggested from an email address reads better.** A `+tag` is dropped
  (`john.doe+shop@` gives `john_doe`, was `john_doeshop`); dashes and other punctuation become one
  underscore (`first-last@` gives `first_last`, was `firstlast`), never doubled and never at the
  ends; a shared mailbox or a part shorter than three characters gets the domain's name
  (`info@acme.com` gives `info_acme`, `jo@acme.com` gives `jo_acme`, was `jo_1`); a part with
  nothing usable gives `user`, was `user_`; a long part is cut at a word boundary.
  `User.generate_username_from_email/2` takes `pad: false` for showing a name while it is typed.
  Existing usernames are not changed.
- **The first Owner.** Public sign-up no longer makes whoever registers first the Owner of an
  install that has none (`PhoenixKit.Users.Setup`, `config :phoenix_kit, first_owner:`). With the
  default `:auto` the first Owner is made by `mix phoenix_kit.create_owner`, through the one-time
  setup link every boot logs while no active Owner exists (`/users/register?setup=TOKEN` under
  the `url_prefix`; only its hash is stored, and each boot replaces it), or by a registration on
  a dev server from a loopback client at `localhost` (the TCP peer and any forwarded address
  must be loopback; the LiveView doors need both `:peer_data` and `:x_headers` in the socket's
  `connect_info`, a missing list reads as not local).
  `:token` drops the dev case, `:open` brings
  back the old behaviour. While there is no Owner the kit's registration form, magic-link
  registration and OAuth sign-up refuse a registration without that proof (no account is
  created) and say where to look. A host's own form that calls `Auth.register_user/3` with
  `site_wide: true` is refused the same way unless it passes
  `first_owner: Setup.claim_from_socket(socket, token)` (or `claim_from_conn/2`). Seeds, imports
  and `PhoenixKit.Test.Fixtures` still make the first user the Owner;
  `Auth.admin_create_user/2` never does. An install that already has an Owner sees no change.
  `mix phoenix_kit.install` and `mix phoenix_kit.update` end by pointing at the admin area, or at
  `create_owner` when there is no Owner, with the `url_prefix` in the paths.
- **A mention chip opens the person's card instead of their profile page (#1065)**, for a viewer
  who gets a card; anyone else follows the link as before. The chip is `<.person_chip>` and one
  line tall (24 px, no vertical padding), so a line with a mention no longer sits apart from its
  neighbours.
- **The theme bootstrap stays out of the host's root layout.** `mix phoenix_kit.install` and
  `mix phoenix_kit.update` no longer add `ThemeBootstrap` there, where it stamped `data-theme` on
  the host's public pages too. The admin shell renders it in its own chrome, and the auth layout
  renders it with the new `if_unset` attribute, so a host's own theme script keeps control.
  `--install-root-theme` adds it to the root layout; `--remove-root-theme` removes a kit-marked
  copy and records `theme_bootstrap` as declined. Existing snippets are never removed
  automatically.
- **The installer and the updater add only the Oban fallback queues of packages that are
  installed.** Existing queues are never removed.
- `mix phoenix_kit.install` and `mix phoenix_kit.update` print the daisyUI heads-up for a copy
  between 5.1.0 and the 5.6.0 floor once per kit and daisyUI version pair (remembered in
  `.phoenix_kit.exs`). A copy below 5.1.0 is still warned about on every run, and the doctor
  always reports.
- **Activity entries record what changed in the reserved shape.** `log_user_change/4` writes
  `metadata["changes"]` instead of flat `field_from` / `field_to` pairs; `user.roles_updated`
  records the roles from/to that way (`added` / `removed` stay for notifications),
  `user.status_changed` records `is_active` from/to, and `relationship_type.updated` records
  name, inverse name, position and status. The one-line Details summary cuts each side of a
  change at 60 characters and shows a blank side as a dash; the entry page keeps the full value.
- `mix phoenix_kit.doctor`'s duplicate root route check covers `/assets/sitemap/:style`,
  `/assets/sitemap-index/:style`, `/.well-known/oauth-authorization-server` and
  `/.well-known/oauth-protected-resource/*`.
- **Docs:** `guides/upgrading-to-3.0.md` describes the one route from 1.7.x (1.7.236 to V135,
  2.65.0 to V225, then 3.x), what to do before running the update, and the settings keys and
  functions renamed or removed since 1.7; the README and the update task's docs carry a short
  version. `guides/integration.md` says what the app and root layouts receive from kit pages.
- **Dependencies:** leaf `~> 0.13.5` (a message copied from Telegram Desktop pastes as its text;
  arrowing into a nested list no longer flattens it; its stylesheet carries the CSP nonce), fresco
  `~> 0.17.1` (its stylesheet carries the nonce, and the media viewer and board canvases pass
  `style_nonce`, so the canvas's inline styles go out as `data-fresco-style`) and etcher
  `~> 0.29.3` (offline zoom keeps every rung, a photo added offline is uploaded before the sync,
  "Synced" only once the server confirmed; its stylesheet and SortableJS script carry the nonce)
  (#1063, #1068). Under a nonce-based `style-src` the editor, viewer and annotation layer had no
  CSS. `mix.lock` also moves db_connection 2.10.3, eqrcode 0.3.0, ex_aws 2.8.2, ex_aws_s3 2.6.1,
  ex_doc 0.40.5, hammer 7.6.0, igniter 0.9.0, lazy_html 0.1.16, mdex 0.14.9, postgrex 0.23.0 and
  rewrite 1.3.1; the requirements in `mix.exs` are unchanged for these.

### Fixed

- **A language with a domain of its own now opens in that language on the kit's pages (3.8.0).**
  The account menus handed a kit page (the admin area, sign-in, the dashboard) to the other
  domain with no locale segment, and the kit takes the language from the URL only, so the page
  opened in the primary language. A kit page now keeps the target language's segment (none for
  a prefixless primary); a host page outside the kit's prefix still goes without one, and is no
  longer moved under the prefix. `Routes.kit_path?/1` is new.
- **The plain language switch could link off the site.** `Routes.locale_switch_path/3` turned
  `/de//evil.com` into `//evil.com` (a protocol-relative URL) on a root-mounted kit with a
  prefixless primary, and the menus rendered it as a link. A leading run of `/` or `\` now
  collapses to one, there and in `Routes.domain_page_path/2`, and the menus keep only a local
  result. ASCII control characters are dropped first (a browser strips the tab of `/\t/evil.com`
  and lands on `//evil.com`), through the new `Routes.safe_local_path/1`.
- **A handoff no longer outlives a revocation that commits during the redeem (3.8.0).** The
  source session was read before the new session was written, with nothing between them and a
  "sign out everywhere" or a password change. The redeem now reads it again once the new session
  exists (`Handoff.keep_handed_session/2`) and deletes the new one if the source has gone; the
  browser keeps whatever session it had. The guide says that the two domains' sessions are
  independent afterwards: a log out or a revoked session on one leaves the other signed in.
- **`mix phoenix_kit.update` no longer crashes when nobody can answer its migration question.**
  With standard input closed or redirected (`< /dev/null`, a tool runner, a finished pipe) the
  prompt returned `:eof` and the task died with a `FunctionClauseError`, before it wrote the
  module migration files and before it said what to run. It now checks that standard input is a
  terminal before asking, and treats no answer as "not confirmed", never as the Enter default:
  the task stops with the usual "not migrated" error that names `--yes` and `mix ecto.migrate`.
  The install path had the same unmatched `:eof` behind its terminal check. (#1066)

- **Nested LiveViews lost the CSP nonce once the socket connected**: the header widgets, the
  notifications bell and the admin home are processes of their own and never ran the live
  session's `on_mount`. Their session now carries the nonce and the view restores it.
- The light/dark toggle rendered a literal `nonce={…}` attribute on its `<style>` tag (a HEEx
  expression written into a plain string), so a nonce policy blocked the style and both icons
  showed.
- A CSP nonce is dropped from the process when the response is sent, so a later request on the
  same connection that never reads one cannot render it.
- `mix phoenix_kit.doctor` names `csp_nonce_assign_key: true` or `false` as an unusable setting.
  `false` is an atom, so the check used to pass it where the router source belongs and report
  an internal exception.
- A copy button pointed at an element with a `value` property of its own (an `<li>`) copied that
  value instead of the text.
- **Styles and scripts the kit's JavaScript inserts can carry the page's Content-Security-Policy nonce.**
  A `<style>` created by `phoenix_kit.js` or `phoenix_kit_admin.js` takes the document's style
  nonce before it is inserted, or the loading script's nonce when the page uses one nonce for
  both and put it on that script tag. A script the consent widget approves keeps the nonce of
  the tag it replaces (the browser hides it from the attribute list). The table's first paint
  rebuilds its column rules from the stored column numbers, so a stylesheet string in browser
  storage is never given the page's nonce. `PhoenixKitWeb.CSP.nonce/2` reads the connection it
  is given and nothing else: a nonce left in the process by an earlier request cannot land on
  the next one. The `live_session` printed by `mix phoenix_kit.gen.user.dashboard` carries the
  nonce into the socket. The check for an inline tag without a nonce sees a tag that closes on
  a later line.
- **PhoenixKit no longer writes an inline script into the host's own pages.**
  `PhoenixKitWeb.Plugs.Integration` put a `<script>` after `<head>` on every HTML response of the
  `:browser` pipeline, which a `script-src` policy without `'unsafe-inline'` blocked on every page
  of the site. `phoenix_kit.js` already does the same clearing of the cached LongPoll fallback, so
  the plug now leaves the response body alone. PhoenixKit's own layouts still carry inline scripts.
- The sign-up page no longer shows a padded name for the first two letters of the email (`f_1`,
  `fo_1`): the username field fills in from the third letter.
- A generated username with a number added for uniqueness stays within the 30-character limit
  (a 30-character name became 32 characters, which the profile form refused to save again).
- **The user dashboard's account menu logs out with a DELETE (#1062).** Both log-out entries of
  `UserDashboardNav.user_dropdown/1` were `<.link navigate=…>`, which drops `method="delete"`, so
  they navigated with a GET; they now send the CSRF-carrying DELETE, with the locale in the path,
  as the admin dropdown does. The plain entry signs out the active account only, the "all" entry
  every account in the browser.
- **Mention pings (#1065).** With mentions switched off `Mentions.notify/2` sends nothing
  (`sync/4` still indexes, so backlinks keep working). Access is asked again at delivery: an email
  to someone who lost access to the record in between goes out without the quote and a push is
  not sent. A stored notification link is re-spelled in the reader's language at render, and the
  digest's and a summary push's inbox links use the recipient's own dialect; only links under the
  kit's mount or admin area are touched, never a host page's own URL. A push kept its comment
  anchor (`#pk-comment-<uuid>`) and a summary push opens the inbox for anyone with the admin area,
  not only holders of `notifications`. A picked name of more than 60 multi-byte letters no longer
  turns into plain text that pings nobody (the parser counted bytes, the builder characters). Two
  saves of one field at once no longer keep both versions' people.
- **The `@` list no longer gives away email addresses.** Only a searcher holding `users` can match
  by an email prefix (others match username and name), and API-only accounts are left out.
- A mention inside a paragraph no longer breaks it in two: the chip's avatar was drawn with
  `<div>`s, which close a `<p>`.
- A recorded audio clip from a browser that names no type is sent as `audio/webm`; an upload that
  accepts `audio/*` refused it as "File type not allowed".
- `<.accordion>` keeps its edge on dark themes: it is drawn like core's cards (`border-base-300`,
  `shadow-sm`).
- **An Activity entry is no longer lost to a NUL character in its metadata**: jsonb refuses
  `\u0000`, so the insert failed. Every NUL (keys, values, nested) becomes U+FFFD first.
- **The "What changed" table no longer shows secrets from older entries**: the old
  `log_user_change/4` stored `hashed_password_from` / `_to` with the hashes, and the table showed
  them. A secret-looking field is shown as changed, without its values.
- Sitemap sources written while Languages was off no longer list each hreflang alternate once per
  language: `collect/1` must return only `opts[:language]`'s entries when it is set, and the
  generator collapses repeated locs and alternates.
- A sitemap source that shrank, or switched between one file and several, no longer leaves its
  older files beside the new ones (index mode served them all), also on a direct
  `Generator.generate_module/2` call. The cleanup leaves alone another source's file and a
  sibling group's file whose names have the numbered shape (`news` and `news-2`).
- **A large sitemap group no longer overwrites a sibling group's chunk.** Groups `news` (over
  50,000 URLs) and `news-2` both wrote `sitemap-…-news-2.xml`, and the index listed that one file
  for both. A chunk takes `news-2-1` … when its plain name belongs to another group.
- A domain sitemap no longer keeps serving the numbered chunks of an earlier, larger run (or of a
  run before the host turned noindex); they are removed once every write of the new run succeeded.
- **`mix phoenix_kit.update` no longer writes before it refuses, and honours `--dry-run`.** A
  database below the release's floor is refused right after the database check; a refused run
  used to edit `config.exs` and write module migrations first. When `config.exs` lacked the
  Ueberauth, Hammer or Oban configuration, the first pass now adds only that configuration.
  `--no-start` reads the installed version and refuses below the floor before generating a step
  migration (it used to write a stray file and raise a bare `BelowFloorError`). `--dry-run` lists
  and skips the steps after Igniter, and the root-layout and `app.js` edits only describe their
  change. A first pass that stops says the update is unfinished.
- **`mix phoenix_kit.update` migrates the configured repo and no longer reports success on a
  database that is still behind.** It used the first `:ecto_repos` entry (and that repo's
  directory) where `config :phoenix_kit, repo:` names another, and took a step-up file left in
  `priv/repo/migrations` for one Ecto would run. It now uses the configured repo's own migrations
  directory, and reads the version again after `ecto.migrate`: still below the chain head is an
  error. `mix phoenix_kit.install`, `mix phoenix_kit.gen.migration`, the status listing and the
  wrapper consolidation use the repo's migrations directory too (a nonstandard `:priv` included),
  and a re-run of install over squashed migration files no longer adds a second initial wrapper.
- The Oban edit of `config.exs` reports one outcome per run; an edit that would not parse is
  skipped with the file, line and surrounding lines, and listed again in the closing manual
  steps.
- `mix phoenix_kit.install` and `mix phoenix_kit.update` no longer print empty `* ` notice
  bullets.
- `mix phoenix_kit.doctor` and the updater read a supervisor children list built with `++`; the
  updater rewrites the order only when the list is one plain `children = [...]` and otherwise
  prints the order to set by hand. A file without `children = [` no longer raises.
- The asset rebuild of install and update no longer waits on its own build lock
  (`MIX_OS_CONCURRENCY_LOCK=0` for child commands); the esbuild and tailwind fallbacks use the
  profile the host configured, and npm runs only with a `package.json`.
- A relative `admin_dashboard_tabs` path (`"analytics"`, the documented style) is routed under
  `/admin`, as the sidebar resolves it (`Tab.resolve_path_string/2`); it was routed outside the
  admin area.
- The router's generated `__mix_recompile__?/0` no longer crashes `mix compile` after pinning back
  to an older PhoenixKit; any failure recompiles the router.
- `PhoenixKit.Test.Fixtures.log_in_user/2` works on a plain `build_conn()` without a session.
- **The Hex package ships `guides/`.** The README and CHANGELOG linked to
  `guides/upgrading-to-3.0.md` and `guides/your-app-as-a-module.md`, which the package left out.
  `guides/content-security-policy.md` is in the docs.
- `GET /api/files/:uuid/info` answers `private, no-store`: its signed links depend on the reader.

### i18n

- New strings are in all nine catalogues: the person card ("Open profile", "Couldn't load this
  person."), the account menu's "Theme", the auth language switcher setting, the Watermark card,
  the API rate-limit fields and dialog, and the three messages of the first-Owner setup link on
  the registration page.

## 3.9.0 - 2026-11-24

### Added

- **The account menus take the page's own URL per language (#1061).** `user_dropdown/1` (signed-in
  and guest), the admin header's dropdown and the standalone language switcher accept an optional
  `language_urls` — the page's own URL per language, as publishing's
  `phoenix_kit_publishing_translations` list or a plain `%{code => url}` map — so a page whose
  address differs per language (a translated slug) leads to the right page. One lookup,
  `LanguageSwitcher.translation_url/3` (exact code, then bare base, then any dialect of the base).
  A URL is used only when it is a local path or an absolute URL of the host it leads to; anything
  else is ignored, so the attr never leads off the site. `Handoff.hand_over_languages/2` now also
  returns each language's host. New `Routes.domain_page_path/2`.

### Fixed

- The locale-switch event's full-page redirect matches the handoff `start` as a whole path
  segment (`/handoff/startx` is not it), on top of the 3.8.0 `Routes.local_path?/1` guard (#1061).
- `Routes.locale_switch_path/3` no longer crashes on a path that merely starts with the URL prefix
  (`/phoenix_kit?x=1`); the prefix is now split on segment boundaries, and a root with a query or
  fragment switches locale correctly (`/de?x=1` → `/es?x=1`) (#1061).

## 3.8.0 - 2026-11-24

### Added

- **Cross-domain handoff (#1058, migration V236).** A host serving several domains from one
  app (for example one domain per language, resolved through `:canonical_host_resolver`) can
  carry a sign-in and per-module state across domains: four GET endpoints
  (`/handoff/start|prepare|mint|redeem`; `/handoff` is a reserved segment), a one-time token
  bound to the visitor's browser, the target host, a nonce and the User-Agent, and module
  hooks that carry and re-apply their own state. Impersonated and organization-acting
  sessions are refused. Run V236 (`mix phoenix_kit.update`) before linking to `start`.
  `PhoenixKit.Handoff` is the API (`start_path/2`, `allowed_hosts/0`, `enabled?/0`). Full
  reference: `guides/cross-domain-handoff.md`.
- **The account menus' language switch goes through the handoff (#1060).** An alternative
  language that has a host of its own, different from the host the page is served on, now
  leads to `/handoff/start`: an `<a rel="nofollow">` in the link mode, the saved-preference
  `phoenix_kit_set_locale` event redirecting there in the admin header. New
  `Handoff.hand_over_languages/2`; the menus learn the page's host from a `current_host` attr
  (threaded by both layouts, `LayoutWrapper.app_layout/1` and the `:url_host` assign of every
  kit-mounted LiveView). `Routes.locale_switch_path/3` accepts `locale: :none` and now strips
  a bare locale root that carries a query (`/de?x=1`).
- **`in_menu: true` tab key for `nav_tabs` with `overflow={:menu}` (#1054).** Keeps a named
  tab behind «⋯» on every width, rendered server-side; the active tab always stays in the
  strip.
- **MediaBrowser embed options, and one security fix (#1055).** `comments: false` and
  `show_path: false`; the viewer's annotation gate now honours `own_files_only` — previously
  an embedded outside viewer could draw on, reply to and wipe the annotations of a file
  someone else uploaded.
- **A host-defined file mark in MediaBrowser (#1056).** `mark: %{uuids:, icon:, on_label:,
  off_label:, unmark_label:}` — a host-owned on/off set on tiles, in the list view, the kebab
  menu and the viewer sidebar; the browser persists nothing, the host owns the
  `{:set_mark, _, _}` event.
- **MediaViewer embedding options (#1057).** `can_annotate`, `own_files_only`, `write_scope`,
  `comments`, `annotate_only`, `details: false` and `authors: false` pass through to the
  standalone lightbox; forged events no longer crash the component and prev/next only land on
  files that may be shown.
- **"Other versions" in the media viewer's sidebar (#1059).** The variants dropdown no
  longer reads "Download" twice.

### Fixed

- **The language submenu of the account menu did not switch the language in Safari** (iPad,
  iPhone, Mac). Safari does not focus a pressed button or link but the nearest focusable
  ancestor, here the account menu's own list. The submenu read that as focus leaving it and
  closed before the click arrived. Focus landing on an ancestor of the submenu no longer
  closes it.
- The locale-switch event no longer sends a full-page redirect for a forged `phx-value-url`
  carrying ASCII control characters: the handoff branch of `Auth.leave_for/2` runs the target
  through `Routes.local_path?/1` first (#1060 review).
- Review fixes from the post-3.7.0 PRs (#1054–#1059), including the gettext catalog after the
  #1058 merge.

## 3.7.0 - 2026-11-22

### Added

- **Browser push notifications** (#1053, migration V235). "Browser" is a notification channel
  next to email and Telegram, built in core on Web Push (RFC 8030/8291/8292) with no new
  dependency. A person turns it on per browser or phone from the Browser card of their
  notification settings (at most 10 devices) and chooses its types there. The first time, the
  types they get by email are ticked. A borrowed session, a managed organization and a service
  user can't turn it on.
  - **One push per window.** Notices are grouped per account for `push_group_seconds`
    (default 30, 5–600) into one push per device: "New notification" or "N notifications
    pending". By default a locked screen shows nothing else. `push_show_line` (default off) shows
    the notification's line. The quoted comment is never pushed, and neither is a notice the
    reader can no longer see. All three settings, with `push_enabled` (default on), are on
    Settings → Notification messages.
  - **A click opens an encrypted handle** (`<prefix>/notifications/open/<handle>`, valid 7 days).
    The account in use goes straight to the notification. For another account this browser holds
    and may switch to, the page offers "Switch and open". Anything else gets a page that names no
    one.
  - **Devices end with the account's access.** Logging out drops the binding, and so does
    removing an account from the switcher or logging out an added account. Deactivation, a
    password change or reset, signing out everywhere or the other sessions, conversion to a
    managed organization and deletion end all of the account's devices, as they end a linked
    Telegram chat. A device the push service reports gone (404/410) is deleted.
  - **For hosts.** The site's VAPID key is made on first use (`push_vapid_key`, a restricted,
    encrypted setting), so push needs a working encryption key. Endpoints must belong to a known
    push service (FCM, Mozilla, Apple, Windows, plus `config :phoenix_kit, :push_service_hosts`)
    on a public address. The service worker is served at `<prefix>/push/sw.js`, scoped to
    `<prefix>/push/`, with no fetch handler. A Content Security Policy needs `worker-src 'self'`
    and `manifest-src 'self'`. iPhone and iPad get push only from a site on the Home Screen; the
    card links `<prefix>/push/install`, which carries its own manifest. Jobs run on the existing
    `:notifications` queue. Run `mix phoenix_kit.update` for V235.
- **Settings → Notification messages: edit the wording per type and language** (#1052). For all
  notifications or one type, edit the email subject and Markdown body, or the Telegram text, in one
  language at a time. The editor starts from what readers get today, lists the channel's
  variables, and previews live with sample values (the email in a sandboxed iframe). It also has
  Reset to default, a notice when the default changed since the wording was saved, and a list of
  languages with their own wording. A save from an older copy is refused, and so is `{{{raw}}}`.
  Delivery tries the type's wording in the reader's dialect, then its base language, then the
  wording for all types, then the host's file and the translated default. Saved wording is stored
  in settings (`PhoenixKit.Notifications.Messages`), with history. The page needs the new
  sub-permission `settings.messages`: Admin gets it at boot, and it is not backfilled to other
  `settings` holders.
- **Notifications are sent as parts: a title, a button, the quote** (#1052). A module may set
  `notification_title` (the email subject, Telegram's first line) and `notification_action` (the
  button's label, e.g. "Open task"; "Open" otherwise) in an activity's metadata. A notification
  type may declare `visible: {Mod, :fun}`. If the reader can no longer see the record when the
  message is sent, it goes out with its line only, without the comment.
- **Cloudflare Turnstile is a website integration** (`cloudflare_turnstile`). Add and test a
  widget under Settings → Integrations, then select it under Settings → Authorization → Abuse
  protection. Installations keep working with the keys they saved before. Other features can use
  the same connections: `Integrations.connected_choices(:turnstile, :system)`,
  `PhoenixKit.Integrations.Turnstile.site_key/1` and `verify/3`.
- **Turnstile per auth form, and on password sign-in.** Abuse protection lists the protected
  forms. The five email forms are selected by default; password sign-in is a separate opt-in that
  verifies the token before checking credentials. The master switch keeps the selection while it
  is off. A form passes its server-defined key to both `<.turnstile_widget auth_form="…">` and
  `BotCheck.run/4`.

- Map a site or personal CDN connection to a serving bucket. The Bunny source check verifies a cold read, a cache hit after origin deletion, and withdrawal after purge. The setup form includes instructions for private S3-compatible origins.
- Filter integration providers by service. Bucket setup opens the CDN picker and preserves the bucket while selecting a provider.
- Configure site preferences in Media settings and save per-library overrides through the storage API for public CDN renditions. Delivery defaults to off. The source check uses disposable objects, and photo URLs continue to use existing storage delivery.
- Check a Bunny zone’s configured origin and hostname with `mix phoenix_kit.cdn.check_origin`.

- Bunny CDN connections for site and personal integrations. Each named connection validates one existing pull zone. Hosts can resolve its public delivery hostname and purge individual objects through `PhoenixKit.Integrations.BunnyCDN`.

- **A host application can put its own per-person numbers on admin menu entries.**
  `config :phoenix_kit, :scope_badges, MyApp.MenuBadges` names a module implementing
  `PhoenixKit.Dashboard.ScopeBadges`: its `badges(scope)` returns
  `%{tab_id => %PhoenixKit.Dashboard.Badge{} | nil}` for the person viewing the menu, and
  the sidebar puts each onto the matching tab (the host's own `:admin_dashboard_tabs`
  ids, a module's or core's). It is called once per sidebar render, after the
  permission gates; a raise, exit or answer of the wrong shape is logged (the exception's
  module only) and leaves the tabs' own badges. `ScopeBadges.changed(user_uuid)` redraws
  the menu of every open admin page signed in as that account, with no reload: the
  message travels on the account's existing scope topic and is halted before the page's
  own `handle_info/2`, and a burst of changes is drawn once per page.

- **MCP clients can connect to `POST /mcp/admin` by signing in (OAuth 2.1), instead of pasting
  an API key** (#1039–#1043, migrations V233 and V234). Off by default: `api_oauth_enabled`, which
  also needs `api_admin_enabled`. Settings → API → Sign-in (OAuth) holds the switches, the token
  lifetime, the client policy and its trusted hosts, the limits, the metadata URLs, a status card
  and the client list. The admin guide (Settings → API → Guide) explains how to connect an app.
  - **The flow.** `GET /oauth/authorize` takes PKCE S256 only, an exact `redirect_uri` (RFC 8252
    loopback ports), `resource` (RFC 8707) and scopes. `/oauth/consent/:id` needs a sign-in, is
    bound to the browser that started it, and refuses impersonated sessions, service users and
    managed organizations. It shows the rights per module (reading preselected, writing never).
    `POST /oauth/token` serves `authorization_code` and rotating `refresh_token`; a reused code or
    refresh token ends the connection. Also `POST /oauth/revoke`, RFC 9728 protected-resource and
    RFC 8414 authorization-server metadata, and `iss` on every redirect (RFC 9207).
  - **Rights.** Each connection owns one hidden personal key, never listed, counted or usable as a
    `pk_` token. An access token's rights are the scopes granted ∩ the person's rights at the time
    of each call; removing a right, the grant or the account stops the token on the next call.
  - **Clients.** Three kinds: pre-registered by an administrator, Client ID Metadata Documents
    (an `https` `client_id`, fetched through `Storage.RemoteFetch`: public addresses only, no
    redirects, size and time limits), and Dynamic Client Registration (`POST /oauth/register`,
    off by default: `api_oauth_dcr_enabled`).
  - **Client policy `approval` (the default).** A client whose hosts are all trusted, or a
    pre-registered one, connects at once. Any other connection waits for an Owner (Settings → API
    → Sign-in, "Waiting for approval"): it gets tokens and the tool list, but every call is refused
    with `approval_pending`. A connection that waits more than 7 days ends. The other policies are
    `any` and `allow_list`. The trust settings are Owner-only.
  - **"Connected apps"** under My API keys lists a person's connections and disconnects them. The
    person gets one mail (`app_connected`) when a connection is made.
  - **`api_pw_change_revokes`** (off by default): a password change or reset also ends the
    person's personal keys and OAuth connections, in the same transaction.
  - **Limits against unauthenticated load:** waiting sign-ins per install
    (`api_oauth_requests_ceiling`) and per network (`api_oauth_requests_per_network`, default 20);
    metadata-document clients without a connection stored in a day
    (`api_oauth_cimd_clients_ceiling`, default 1000); downloads and registrations per minute,
    hour and day. A connection keeps the redirect address it was issued for, and the Owner sees
    that address when deciding.
  - The daily `OAuth.PruneWorker` (a new cron entry; `mix phoenix_kit.update` adds it) removes
    expired requests, codes and tokens, ended grants, and idle registered clients. `/oauth` is now
    a reserved path segment, and an `admin_path` of `/oauth` is refused. The OAuth endpoints keep
    their tokens out of the request log (`OAuth.RequestLog`, a global Logger filter).
- **A people picker for every module** (`PhoenixKitWeb.Components.PeoplePicker`, #1046). It
  searches people through a `PeoplePicker.Source`, shows chips with faces and caller-supplied
  tags, the viewer's Recent picks and "Add me", and confirms inline when the source asks first. The
  default `UserSource` offers active, confirmed accounts, never service users, and shows no email.
  A module passes its own source for teams, departments or staff records. The picker also supports
  remove-only lists with `can_edit: false` and `can_remove: true` (#1051). When a person appears
  under several groups, selecting or clearing them updates every visible row.
- **Every notification says which setting sent it** (#1046), with a link to that line:
  `Render.reason/3`, shown in the inbox, as `{{reason}}` / `{{settings_url}}` in the
  `notification` email, and as a last line on Telegram. A notification type can declare an
  `example` per line, and a channel the person has not connected yet can offer a Connect link
  (`Channel.connect_path/0`, optional).
- **A notification can carry a quoted message** (#1046): an activity's metadata
  `"quote" => %{"text", "author_uuid", "author_name"}` is shown as its own block (sanitized
  markdown in the inbox, plain and escaped in email, a paragraph on Telegram). Mentions use it to
  quote the comment.
- **Offline annotating in the media viewer, opt-in** (#1047): `config :phoenix_kit,
  offline_annotations: true`. A file annotated once online opens, draws and measures with no
  connection, keeps the edits on the device and sends them when the connection is back, merged
  shape by shape. A shape with a comment thread is never deleted by an offline device. Core serves
  Etcher's service worker at `/assets/etcher-offline-sw.js`. Signing out does not yet clear the
  device's copies, so don't turn it on for shared computers.
- **A modal the person can resize by its edges and corners** (#1048): `<.resizable_modal>`
  (`PhoenixKitWeb.Components.Core.ResizableModal`) takes the same attributes as `<.modal>` plus
  `height`, `min_width` and `min_height`; the `PkResizable` hook in `phoenix_kit.js` drags the box,
  clamps it to the viewport and to the configured minimums, and keeps the chosen size under the
  modal's `id`.
- **A `PkFitHeight` hook for overlays that hang over the page** (#1049): with
  `phx-hook="PkFitHeight"` an element's `max-height` is the room between its top and the bottom of
  its nearest scrolling ancestor (or of the viewport), re-measured on patch, reveal and scroll,
  with `data-fit-margin` / `data-fit-min` overrides. A menu or list inside a dialog stays in the
  dialog instead of giving it a scrollbar. The measurement accounts for padding and borders on
  content-box overlays.

### Changed

- Storage profile summaries link to each bucket and show its storage service, role in the profile, and any restrictions on its use.
- The Storage profiles tab lists each profile’s bucket, library and copy counts. Each profile opens in its own editor, with folder layout details available on demand.

- Upgrades require Phoenix 1.8.17 or later in the 1.8 series and a patched LiveView
  (1.1.34+ on 1.1, or 1.2.14+ on the later 1.x line). These versions fix upstream
  advisories affecting Presence, channel broadcasts and LiveView session hooks.

- The session menu shows the current language. Hover, click or tap it to open a scrollable
  menu of the other enabled languages, each listed under its own name.

- **Notification settings save each switch as it is flipped** (#1046). The page has no Save
  button. A channel switch no longer flips back when the page redraws. Switches under a master
  that is off are disabled and keep their stored values.
- **An avatar without a picture shows two letters from the name shown**, not from the email
  (#1046).
- **Opening a row menu closes any other open row menu** (#1046).
- **Dependencies:** fresco `~> 0.17.0`, etcher `~> 0.29.0`, tessera `~> 0.3.12`, leaf admits
  `~> 0.13.0` (#1045); mint `~> 1.11` (#1041).
- **The sign-in and sign-up pages put the other sign-in methods first and are tighter** (#1050):
  an even divider, a full-width Turnstile widget, a closer checkbox; the username field fills in
  live from the address being typed (the save still regenerates it from the final email).
- **Form errors wait for the field to be touched** (#1050): typing in one field no longer marks
  the others red, and a LiveView reconnect (form recovery) shows no errors before a submit. Core's
  form components read LiveView's `_unused_<field>` markers (`Core.Input.field_untouched?/2`).
- **Confirming an email refreshes the account's open pages** (#1050): the confirmation broadcasts
  a scope refresh (`ScopeNotifier.broadcast_account_changed/1`), so a "check your email" notice
  disappears in every tab without a reload.
- **The default `notification` email is Markdown** (#1052): the line, the quoted comment, a
  button, and the setting line with a "Change" link, with only the paragraphs a notice has. Every
  value is substituted after rendering and escaped, and the subject is always one line. Telegram
  sends plain text with an inline button and no link preview, within 4,096 characters, cutting the
  quote first. A button Telegram refuses is sent again as a link in the text, and Telegram stays on.

### Fixed

- **`mix igniter.install phoenix_kit` no longer hangs at "Run migration?".** Igniter runs
  the queued `phoenix_kit.post_install` task through `Mix.shell().cmd/1`, whose child
  inherits `TERM` but gets no keyboard input, so the prompt there could never be answered.
  The installer now asks "Run the migration after installing?" itself, before "Proceed
  with changes?", and passes the answer on (`--migrate` / `--no-migrate`). An explicit
  `--yes` runs the migration; with no terminal and no `--yes` nothing is asked and the
  "run `mix ecto.migrate`" note is printed. `post_install` run by hand asks only when
  standard input is a real terminal (`MigrationStrategy.interactive_terminal?/0`), not
  whenever `TERM` is set.
- **A Turnstile connection that can no longer verify does not lock the doors.** The
  widget was hidden while every protected submit, including password sign-in, was
  refused. The check is now off until the connection can verify, and Settings →
  Authorization says so. Resending a registration link for the address that just
  passed no longer asks for a widget the success screen does not have. Adding
  another account uses the same password-sign-in check. "Wrong email?" on the
  parked confirmation page uses the confirmation-resend check and its rate limit.
- **The account-menu language list keeps sibling dialects apart.** `en-US` and
  `en-GB` no longer share one URL, and leaving a real `/en-gb/…` page no longer
  stacks a prefix that does not route. The public switcher strips that segment too.
- **A notification button stays on the site.** A `notification_link` that is not a
  local path is dropped, so `@evil.com` and `.evil.com` are not turned into
  off-site email or Telegram buttons. Wording that mentions `href="{{url}}"` inside
  code still gets the real record and settings links.
- **A CDN pilot object is removed when the check is interrupted.** Origin delete
  and edge purge run even if delete itself fails or the page is left mid-check.

- **The sitemap's boot-time scheduling check no longer crashes on hosts with scheduled
  regeneration enabled.** The module's `children/0` task called
  `SchedulerWorker.ensure_scheduled/0` right away, but the installer puts `PhoenixKit.Supervisor`
  before Oban in the host's children, so with `sitemap_schedule_enabled` on the task raised
  `No Oban instance named Oban is running` on each boot and the recovery of a broken
  regeneration chain never ran. The task now calls `ensure_scheduled_on_boot/1`: with scheduled
  regeneration off it returns `:disabled` at once, otherwise it waits until the Oban instance is
  registered (up to 60 s) and then runs the check; if Oban never comes up it logs a warning and
  returns `:oban_unavailable`.
- **Provider sign-in buttons are offered only when the provider has credentials** (#1050): a
  provider whose switches are on but whose client id or secret is missing — or undecryptable — no
  longer shows on sign-in or sign-up, in the account menu, or in the profile's connect list; all
  four use the same configured-provider check.
- **Opening a confirmation link no longer spends the token on its own** (#1050): a
  JavaScript-capable preview of the emailed link could confirm the account before the person read
  it, so the page is back to an explicit "Confirm" submit (a plain fetch, like a mail scanner,
  never ran the page's JavaScript and never spent the token either way).
- **The library notice tells a stale copy of the install facts apart from missing facts** (#1037):
  the page reports missing facts at once and refines to "stale" only when it ran a copy of
  `phoenix_kit_modules.js` that lacks the file.
- **Image-set cover tiles no longer download the full-width image** (#1038): gallery thumbnails
  use the tile sizes, cropped tiles no longer stretch wide pictures, and an aspect ratio whose
  quotient is unrepresentable falls back to natural image widths instead of raising.
- **Local media storage probes no longer wait behind a stalled file server**: a thumbnail copy
  occupying the Erlang file server could time out another size's existence check and leave that
  size out of the linked copy; local existence checks now read the filesystem directly
  (`File.exists?/2` with `[:raw]`).

### i18n

- **Turnstile settings and the password sign-in check** are in the catalogues: the
  flash when the check is missing, the form list, and the connection picker.
- **Notification messages and browser push** are translated in all nine catalogues: the
  editor (43 strings), the Browser card, the install page, the click pages and the pushes.

## 3.6.1 - 2026-11-16

### Changed

- **`phoenix_kit_templates` floor is `~> 0.2.5`.** `Email.Markdown` finds placeholders with
  `PhoenixKit.Templates.Substitution.split/1` instead of its own copy of the placeholder regex, so the Markdown
  renderer and the substitution it feeds can no longer disagree about what a placeholder is. No change in output.

### Fixed

- **The prefixless auth endpoints answer in the site's primary language.** The
  sign-in, registration and password-change forms of the primary language post to
  the prefixless `POST /users/log-in`, whose scope (`generate_basic_scope/1`) had
  no locale step, so the flash ("Account created successfully!", "Welcome back!",
  "Password updated successfully!", the error messages) and the redirect followed
  the host's gettext default: a Russian site with an English default sent a new
  account to `/en/users/confirm` in English. The scope now runs
  `:phoenix_kit_locale_validation`, as its `/:locale/` twins and the prefixless
  pages do, so every endpoint in it answers in the primary language: also
  `GET`/`DELETE /users/log-out`, the OAuth request and callback, the magic-link,
  QR, passkey and registration-link completions, and context and organization
  switching. A host no longer needs `config :gettext, :default_locale` set to the
  site's language for this.
  - `GET /api/consent-config` (the cookie banner's texts, fetched by pages that
    render no `#pk-consent-root`) now comes in the primary language, whatever
    language the page that asks for it is in.
  - A host that sets the PhoenixKit Gettext locale in its own `:browser` pipeline
    is now overridden on these endpoints by the primary language, as it already
    was on the prefixless pages. A per-domain default set with
    `Languages.put_request_default_language/1` now applies to them.

## 3.6.0 - 2026-11-15

Run `mix phoenix_kit.update` (V230, V231, V232, and the JavaScript now split into
`phoenix_kit.js` and an admin bundle: see "Public pages no longer download the
admin JavaScript" under Changed).

### Added

- **Stacks of files** (V232, `phoenix_kit_file_stacks`): two or more files of one
  library seen as one thing, such as the pages of a document or a burst.
  `Storage.Stacks`: `create/4`, `add/3`, `remove/2`, `unstack/2`, `make_cover/2`,
  `update/3`, `files/1`. A stack stores no date and no cover: its date is its files'
  capture dates and its cover is the first file the reader may see. A stack left
  with fewer than two files is taken apart, by `remove/2` and by a permanent delete
  alike. Changes are announced on a topic of their own
  (`Storage.subscribe_to_file_changes/0`).

- **Dates and places set by hand.** `Storage.ManualDate.set/3` gives files a capture
  date (the first file gets the date, the others move by the same amount) and
  `reset/2` goes back to the file's own; `Storage.ManualLocation.set/4`, `clear/2` and
  `reset/2` do the same for where a photo was taken. Nothing automatic replaces a
  value set by hand.

- **An overflow menu for `<.nav_tabs>`**, opt-in: `overflow={:menu}` keeps the strip
  on one row and moves the tabs that do not fit into a trailing "⋯" menu. The active
  tab always stays in the strip. The default (`:wrap`) renders as before.

- **Mention notifications that say who, in the reader's language, and link to the
  mention.** `Mentions.notify/2` takes `link:` (a local path; anything else is
  dropped). A new `mentions` notification type owns `mention.created`, so a mention
  can be muted or routed to email.

- **Media viewer: one dark bar, a View | Annotate switch and Export as PDF**
  (fresco 0.16). The PDF is made from the original, not the screen-sized picture.

- **A laser measure tool in the media viewer**, off by default:
  `config :phoenix_kit, laser_measure: true` (etcher 0.26). It reads a Bosch GLM / PLR
  distance meter over Web Bluetooth (Chrome and Edge, over HTTPS) into the label of
  the line being drawn. `MediaCanvasViewer.laser_measure_tools/0`.

- **A new file has its size and capture date at once.**
  `ProcessFileJob.read_metadata/2` reads them from the copy the uploader still has
  on disk, and a file is announced when its metadata is in and again when its small
  sizes are stored, before a video's renditions are made.

- **`PhoenixKit.AWS.IamPolicy`**: `setup/1`, `running/1` and `sending/0` build the
  policies from the actions the code calls (`InfrastructureSetup.iam_actions/0`)
  and the names the setup creates (`InfrastructureSetup.resource_names/1`,
  `project_name/0,1`); `json/1` prints one for the AWS console and
  `names_from_tracking/1` reads the names a finished setup saved. An instructions
  section of an integration provider may carry `policies: [:setup, :running]`.

- **Other modules' rows in the media viewer's file details**:
  `config :phoenix_kit, :media_file_info, [{module, function}, …]`, each called with
  the file's row and returning `%{label:, text:, href:}` maps (only an `http(s)` link
  is kept; a function that raises adds nothing).
  `PhoenixKitWeb.Components.MediaCanvasViewer.extra_info/1`. phoenix_kit_photos uses it
  to show where a file fetched from a link came from.

- **Sign in with a passkey** (Face ID, Touch ID, Windows Hello, a phone or a
  security key), off by default: Settings → Authorization → Passkeys
  (`passkey_login_enabled`). The sign-in page offers the passkey in the email field
  as it loads and through a "Sign in with passkey" button; people add, rename and
  remove passkeys on the Security tab of their account settings, and an admin can
  remove a person's passkeys from the user page. Adding one needs the person's own
  session from the last 15 minutes (not while impersonated or acting for an
  organization), and adding or removing one sends an email (`passkey_added`,
  `passkey_removed`) and an in-app notice. The site keeps only public keys
  (V231, `phoenix_kit_user_passkeys`). ⚠️ A passkey works only on the domain it was
  made for (the `site_url` host): turn this on once that is final.
  `mix phoenix_kit.doctor` warns about passkeys made for another domain. New
  dependency: `wax_`. `PhoenixKit.Users.Passkeys`,
  `PhoenixKitWeb.Live.Components.Passkeys`.

- **An alert for a sign-in from a new country.** A second switch under Settings →
  Authorization → Login Notifications (`new_country_login_alert_enabled`, off by
  default): the account holder gets the new-login email and in-app notice when they
  sign in from a country none of their earlier devices was seen in, a browser they
  already use included. A failed lookup never alerts, and an account with no known
  country yet records one first. The country comes from the IP address, so a VPN can
  set it off. V230 adds `phoenix_kit_user_known_devices.country_code`.
  `LoginAlerts.place_for/1`, `device_alerts_enabled?/0`, `country_alerts_enabled?/0`.

- **A site-wide cap on public sign-ups**, and a page that shows every limit.
  Password reset, magic link and confirmation resend each had an hourly cap for the
  whole install; registration had only its per-address and per-IP limits, so a
  botnet with a fresh address and a fresh IP per request could sign up any number
  of made-up addresses, each one sending a mail that bounces.
  `registration_global_limit` (default 300 an hour, `nil` switches it off; in
  `config :phoenix_kit, PhoenixKit.Users.RateLimiter`) is now charged by the
  sign-up form and by the request for a registration link. ⚠️ Raise it before a
  launch or a campaign: once reached, the public forms refuse every sign-up until
  the hour rolls. `Auth.register_user/3` charges it only with `site_wide: true`,
  so fixtures, imports, OAuth sign-ups and users an admin adds are neither stopped
  by it nor spend from it; a host's own public sign-up form should pass the option.
  Settings → Authorization → **Abuse protection** lists the limits of sign-in,
  registration, magic link, password reset and confirmation resend (per address,
  per network, whole site) with what each site-wide counter holds now and when it
  resets. Read-only; `RateLimiter.overview/0`.

- **Cloudflare Turnstile on the public forms that send mail**, off by default:
  Settings → Authorization → Abuse protection (the switch, the site key and the
  secret key from the Cloudflare dashboard; `settings.security`). With it on, the
  sign-up, registration link, password reset, magic link and confirmation resend
  forms show the widget and refuse a submit without a passed check, before the
  request counts against any rate limit. The secret key is checked with
  Cloudflare when it is saved (a wrong one is refused), stored encrypted
  (`turnstile_secret_key` is a restricted setting) and never rendered back. If
  Cloudflare cannot be reached the forms keep working on the rate limits alone.
  ⚠️ Needs the new `phoenix_kit.js` (`mix phoenix_kit.update`) before it is
  switched on, and a host with a Content-Security-Policy must allow
  `https://challenges.cloudflare.com` in `script-src` and `frame-src`. A host's
  own public form adds `<.turnstile_widget id="…" />` inside the form and calls
  `PhoenixKitWeb.Users.BotCheck.run/3` first in its submit.
  `PhoenixKit.Users.Turnstile`, `PhoenixKitWeb.Components.Core.TurnstileWidget`.

- **An email address check at sign-up**, on by default: Settings → Authorization →
  Abuse protection (`email_domain_check_enabled`). On the sign-up form and the
  registration-link request, an address whose domain cannot receive mail is
  refused before anything is sent (the domain does not exist, has neither a mail
  host nor an address, or publishes a null MX), and a likely typo of a big
  provider (`gmial.com`, `hotmail.con`) gets a "Did you mean …@gmail.com?" hint
  the person can take or ignore. Only a definite DNS answer refuses: a timeout
  or a resolver error lets the address through. The lookup runs on submit, after
  the bot check and the rate limiter. `Auth.register_user/3` checks only with
  `check_email_domain: true`. ⚠️ A host test suite that signs up through the
  kit's form with `@example.com` addresses (a domain that really publishes "no
  mail") sets `config :phoenix_kit, :email_domain_check, false` in its
  `config/test.exs`. `PhoenixKit.Users.EmailDomain`.

### Changed

- ⚠️ **Public pages no longer download the admin JavaScript.** `phoenix_kit.js` is
  now the public half: the hooks a public page can render and a stub under the name
  of every admin hook. The admin and user-dashboard hooks are in
  `phoenix_kit_admin.js`, fetched on the first mount of any of them. A public page of
  an empty host goes from 152 KB to 34 KB of PhoenixKit JavaScript (minified, gzip).
  **A host with the `:phoenix_kit_js_sources` compiler and the facts tag
  (`vendor/phoenix_kit_modules.js`) changes nothing; any other host runs
  `mix phoenix_kit.update` once**, or the admin hooks do nothing. A router compiled
  without the compiler warns, and `mix phoenix_kit.doctor` checks the admin bundle.
  Also: Chart.js is its own vendored library and `window.Chart` is no longer defined
  at page load (`window.PhoenixKitLibraries.chartjs()` returns it); the vendored files
  are minified in production with the host's esbuild (`js_minifier:` names another);
  a module's `js_sources/0` entry may say `scope: :admin, hooks: [...]`;
  `config :phoenix_kit, library_base_url:` says where the files are served from.
  Guide: `guides/public-and-admin-javascript.md`.

- **Processing a file is about twice as fast.** The original is fetched once instead
  of once per size, each question about it (size, transparency, EXIF) is asked once,
  and an object's copies are written to their buckets at the same time.

- **The Brevo connection check tells an SMTP key from a bad API key** and shows
  Brevo's own message: an `xsmtpsib-` key is refused with where the API key is, a
  refused IP says where to allow it. `Validators.brevo_api/2` (#1031).

- **The profile's Libraries list** opens a library on the host's page when the host
  names one (`:library_public_path`), lists the site's Media only for someone with
  the `media` permission, and says "You own N libraries (up to 10)".

- **Dependencies:** fresco `~> 0.16.0`, etcher `~> 0.26.0`, tessera `~> 0.3.11`,
  leaf 0.12, new `wax_` (passkeys); `ex_aws_ec2` removed.

- **Amazon SES: one answer to "which IAM policy does the key need?"** The connection
  form, the guide, the README and the generated mailer config gave seven different
  ones (from `ses:SendEmail` only to `ses:*`, `sqs:*`, `sns:*`), and the guide's
  least-privilege policy named resources the setup never creates. Now there are two
  policies, used one after the other: a **setup policy** while the delivery-event
  infrastructure is created and a **running policy** afterwards (send and read the
  two queues, create nothing); a key that only sends needs the `Send` statement.
  Settings → Integrations → Amazon SES shows them with the site's resource names
  and the connection's region filled in, and `guides/aws-email-setup.md` is
  rewritten around them. Existing keys keep working: nothing new is required, and
  the List permissions older instructions asked for can be removed.
- **Amazon SES setup no longer turns on open and click tracking.** The event
  destination is created with the eight delivery events; `OPEN` and `CLICK` are
  a choice, `InfrastructureSetup.run(track_opens_and_clicks: true | false)`. With
  them on, SES adds a tracking pixel and rewrites every link through its own
  redirect host, sign-in and password-reset links included. Given the choice,
  the setup also brings an event destination that already exists in line with it
  (`ses:UpdateConfigurationSetEventDestination`, part of the setup policy); not
  given it, as by `phoenix_kit_emails` up to 0.9.0, an existing one is left as it
  is. ⚠️ An account that is already set up therefore keeps tracking opens and
  clicks until the setup is run with the choice: the guide says how.
- **Test Connection on an Amazon SES connection** shows the AWS account and no
  longer probes `sqs:ListQueues`, `sns:ListTopics`, `ses:ListConfigurationSets`
  and `ec2:DescribeRegions`. Nothing uses those permissions, and the
  "management API: SES, SQS, SNS" line they produced led people to grant them.
- **A failed Amazon SES setup that AWS refused for a missing permission** says so
  and points to the setup policy (`InfrastructureSetup.access_denied?/1`).

- **An account that has not confirmed its address gets only the mail its holder
  asks for** (the confirmation, a password reset, a sign-in link). Notification
  and digest emails, the new-login and failed-sign-in alerts and the passkey
  notices are no longer sent to it: an unproven address may be a typo or made up,
  and every mail to it is a bounce or a complaint against the sender. In-app
  notifications are unchanged. With `require_email_confirmation` off the rule
  does not apply (such a site has no confirmed accounts to tell apart).
  `Auth.unsolicited_mail_allowed?/1`.
- The new-login email now says "a new device or location" (it can be either), and the
  Security notification type's description says the same.
- `LoginAlerts.check/2` returns the conn (it sets the device cookie) instead of `:ok`.

### Fixed

- **Passkey sign-in could be refused to everyone at once.** On a host that passes no
  client address to the socket, every visitor shared one bucket of ten attempts a
  minute. An unknown address is no longer limited, as for the mail endpoints.

- **A submit that cannot register no longer spends the site-wide sign-up cap.** The
  cap was charged before the form was validated, so a script posting forms that
  could never succeed (a password too short) closed sign-up for everybody without
  sending a mail. The address and the IP are still charged for every submit; the cap
  only for one that passes the form's own validations
  (`RateLimiter.charge_registration_site_wide/0`).

- **The sign-up typo hint no longer swaps one country's domain for another's.**
  `yahoo.in` was "corrected" to `yahoo.it`, `hotmail.se` to `hotmail.de`, `op.pl` to
  `wp.pl`: one click registered the person under a stranger's address. A hint now
  needs the typo to be in the provider's name, with the same ending, and a name of
  four letters or more.

- **Deleting a stacked file for good takes the stack apart** when fewer than two
  files are left. It used to leave a stack of one, or a stack row with no file.

- **A download through the server is no longer cut to 8 MB.** A ranged request for a
  file in a private bucket was answered with one 8 MB part whoever asked. A browser
  playing video asks again; `curl`, `wget -c` and download managers ended with a cut
  file that looked finished. Only audio and video shown in the page get a part now;
  a download, or a range longer than a part for anything else, gets the whole file.

- **A storage provider that throws fails its one bucket** instead of taking down the
  upload: copies are written in linked tasks, and a `throw` was not caught.

- **A blocked Turnstile says so.** When the browser cannot load Cloudflare's script
  (a content blocker, a network filter), the form showed an empty box and every
  submit answered "wait for the verification to finish". The box now says the
  verification could not load and what to allow.

- **A device whose cookie was replaced is still recognized after a browser update.**
  A row matched by network and browser kept its first cookie's hash for good; it
  now carries the cookie the browser holds.

- **A picker upload that matches a trashed file is restored and picked**, and an
  upload that cannot be picked says why in the upload panel (#1026).

- **Annotated thumbnails with text are made again** where ImageMagick's default font
  is not installed: a font that exists is chosen (`config :phoenix_kit,
  :annotation_font` names one) (#1025).

- **Drag and drop with two media panels on a page**, and on rows LiveView reuses: each
  hook keeps its own handlers (#1027).

- The overflow menu of `<.nav_tabs>` no longer closes a surrounding dialog on Escape.
- PhoenixKit's own dev/test router no longer warns about a host's profile tab pages
  when compiled as a dependency.

- **Stored integration credentials are readable before the endpoint has started.**
  With no `config :phoenix_kit, :secret_key_base`, the legacy encryption key came
  only from the running endpoint (`MyAppWeb.Endpoint.config/1`), so anything that
  ran before it started (the settings cache warmer, a job picked up at boot) or on
  a node that never starts it (`mix run --no-start`, a release `eval`) resolved no key and
  treated every `enc:v1:` credential as missing: an AI call went out without its
  API key and the provider answered "invalid API key" for a valid key. The key now
  also comes from the endpoint's entry in the host app's env
  (`config :my_app, MyAppWeb.Endpoint, secret_key_base: ...`), which is loaded
  before anything starts. The order is: `config :phoenix_kit, :secret_key_base`,
  the running endpoint, the endpoint's app env (skipped when the endpoint defines
  the deprecated `init/2`, which may replace the secret). When none resolves, the
  credential is still treated as missing (never derived from an empty secret),
  and the log now says which setting to add: once per VM from
  `Encryption.decrypt_value/1` (it returned `{:error, :encryption_unavailable}`
  silently) and on every stripped field from `decrypt_fields/1`. Documented in the
  integration guide.

- **The upload manager's rows keep their state while the panel is shrunk.** A
  batch that ends cleanly shrinks the panel to one line, and the rows were then
  no longer redrawn: each stayed at the `data-state` it had when the panel
  shrank, usually `uploading`. A host form that asks the rows whether files are
  still in flight (the agent Dock refuses to send while a row says `queued` or
  `uploading`) held the send back until the user opened the panel. Shrunk, the
  panel now keeps each row's `data-state` current, adds a row for a file added
  while shrunk, and drops the rows of files that left the queue (including the
  last ones, when Dismiss empties it, or Clear finished with the panel open); the
  full redraw still waits until it is opened.

- **Finishing a registration from a mailed link no longer counts as another sign-up
  attempt.** The request for the link took one of the address's three hourly
  attempts and every submit of the completion form took another, so the third try
  at the form (a password too short, twice) answered "Too many registration
  attempts". The completion is not limited again: the request was, and the token
  proves the address (`register_user/3`, `rate_limit: false`).

- **"Too many registration attempts" is shown on the sign-up form.** The refusal
  came back as a changeset with no action, which a form renders without errors:
  the page simply did nothing. It is translated now, too.

- **Invite-only: a person an admin adds is no longer parked on the code screen, and
  the code form speaks the site language.** With `referral_codes_required` on, an
  account added from Admin → Users or by a managed-organization flow was sent to
  `/users/referral` at its first sign-in, holding a password the admin had given and
  no code anyone could issue. `Auth.admin_create_user/2` now marks the account as
  admitted (`referral_satisfied_via: "admin_created"`), whether or not invite-only
  is on at that moment. `Referrals.validate_for_signup/2` returned its three
  rejections ("Referral code is required", "That code can't be used", "Too many
  attempts. Please try again shortly.") as English literals, which the registration
  and magic-link forms print as they are; they now go through gettext, and
  "Referral code is required" is added to the template and to the ten catalogues.

- **Invite-only: the OAuth callback no longer redeems codes for accounts that already
  exist.** `?referral_code=` on `/users/auth/:provider` was redeemed on every
  callback, so an account parked by invite-only could guess codes by repeating the
  provider sign-in, outside the per-account limit of the code screen. The code is
  now honoured only for the account the callback has just created, and that check
  is charged to the per-IP budget the signup forms use
  (`check_referral_validation_rate_limit/1`). Existing accounts enter a code at
  `/users/referral`. An over-limit new account is created and parked, not refused.

- **A long or private video keeps playing and seeking.** A video on a `"signed"`
  bucket was redirected to a link that lived 5 minutes, and a browser reads that
  link for as long as the video plays: after 5 minutes every seek failed. Video and
  audio links now live 4 hours (`Manager.get_file_access/2`'s new `:signed_seconds`;
  `bucket_access/5`); the redirect is still never cached. A file the app proxies (a
  `"private"` bucket, a library only for signed-in people) was downloaded whole for
  every request, so every part a browser asked for cost the whole video: a request
  for a part now reads just that part from the bucket, at most 8 MB per answer
  (`Manager.read_range/3`, the providers' new optional `read_range/4`, done for S3).

- **Videos show their length and can be played and seeked before they have all
  arrived.** Files are served in parts when asked (`Range` → 206, `416` past the
  end, `If-Range` honoured, one range at a time; a stand-in for a variant not
  made yet is still sent whole). Before, every request got the whole file, so a
  video whose index sits at the end showed 0:00 until it had all downloaded.
  New H.264 renditions are also written with `-movflags +faststart`, so the
  index comes first; existing ones play too, through the ranges.

- **A copy between libraries no longer fails when object storage is slow.**
  `Storage.link_copy/3` and `relink_file/3` asked the buckets (is each object there,
  does the thumbnail hold its bytes) inside their transaction, so one request that
  took longer than the pool's 15 s rolled the copy back. The buckets are now asked
  first, with nothing locked and no connection held, a few requests at once, each
  for at most `config :phoenix_kit, :storage_check_timeout_ms` (8 s by default); the
  transaction uses an answer only for an instance row that is still the same. A size
  without an answer is not shared and is made again. New error
  `{:error, :storage_unavailable}`: no answer about the donor's original in time,
  nothing written, worth trying again (not a reason to store the bytes again). What
  the rows refuse (`:incompatible`, a donor that is gone) is refused before any
  bucket is asked.

- The profile's Media row counts only the files the viewer can see. Viewers
  restricted to their own uploads see those uploads' count and size.
- A returning device with no country on file can establish the sign-in country
  baseline before the account holder travels: a row with no country is looked up
  again at a sign-in, at most once a day (new `:login_country_lookups` cache). A
  country resolved this way after a failed lookup, and that the account was never
  seen in, alerts like any new country; a device from before V230 never does.
- `Passkeys.mint_login_token/1` returns `{:ok, token}` or `:error` (the account
  was deleted since it was verified) instead of raising.
- Passkey verification refuses, instead of crashing the page, whatever the
  WebAuthn library raises on malformed input.
- The passkey button keeps its prompt when browser suggestions arrive late.
  Concurrent passkey sign-ins preserve the highest recorded signature count
  and keep a single outstanding completion token per account.

- **A browser update no longer reads as a new device.** A browser was recognized by a
  hash of its whole user-agent string, version number included, so each update sent a
  "new login" email, about once a month per browser. Every sign-in now gives the
  browser a device cookie (`_phoenix_kit_device`, random, http-only, 400 days), and the
  device row keeps a per-account hash of it (V230,
  `phoenix_kit_user_known_devices.device_token_hash`; the raw value is never stored). A
  browser that carries it is known at any version and any address. Without it the old
  user-agent match still applies, so nothing alerts less than before: a stranger with
  the same browser and OS still alerts.
- **Amazon SES infrastructure setup no longer reports success without a
  subscription.** The step that subscribes the SQS queue to the SNS topic passed
  every error off as "already exists", so a key without `sns:Subscribe` finished
  the setup with a queue no event would reach. It now fails like the other steps.
- **A project title with no ASCII letter or digit** (e.g. "Фотки") no longer makes
  the setup create resources named `-email-queue` and `-emailing`: the name falls
  back to `myapp`, as an unset title does.

### Removed

- `PhoenixKitWeb.Components.Core.AWSCredentialsVerify` (`<.aws_credentials_verify>`),
  `PhoenixKit.AWS.CredentialsVerifier.check_permissions/3` and
  `get_available_regions/3`, and the `ex_aws_ec2` dependency. Nothing rendered or
  called them outside the Amazon SES Test Connection.


## 3.5.0 - 2026-11-09

Run `mix phoenix_kit.update` (V229 and the new `phoenix_kit.js`).

⚠️ Three changes to check in a host:

- A role can no longer be renamed: `name` is a fixed key that code and settings match
  on. Change what people see with the new label on the Roles page.
- `Scope.held_roles/1` does not say what someone acting for an organization may do. It
  is the organization's roles, past their link. Read `Scope.user_roles/1`.
- "Sign in as this user" now acts as that user everywhere, their companies included, and
  an Admin may sign in as another Admin (never an Owner). Who signed in is recorded as
  `impersonated_by_uuid` on activity logged through `PhoenixKitWeb.Actor.opts/1`. What
  belongs to the person alone still checks `MultiSession.impersonated?/1`.

### Added

- **An organization's people on its page, changed in place.** The header of an
  organization's admin page lists who acts for it, the mirror of a person's
  Organizations row: each person with the link's type and what it gives ("All roles",
  the roles, or "No roles"; "Member" for the older tie), the first five and "+N more"
  opening the People tab. An Owner or Admin in their own account adds a person from a
  search (Enter takes the first match, as a manager or another type), invites an
  address nobody has an account at, and removes someone with × (the last manager stays
  unless they say "Remove anyway"). `PhoenixKit.Users.OrganizationPeople`,
  `PhoenixKitWeb.Live.Components.OrganizationPeople`.
- **A Comments tab on a user's page.** It shows the Comments module's thread on the
  user (`resource_type: "user"`), says the module is turned off with a link to Modules,
  or, when the project lacks it, that the `phoenix_kit_comments` package can be added.
  The older Notes tab shows only while it holds notes, or while Comments is not there to
  write new ones in.
- **An Organizations column in the Users table.** Every company a person belongs to,
  linked (manager, staff…) or by the older single tie, by name, as plain text: a click
  there opens the person, like anywhere on the row (their page links each company). Up
  to three show; past that two and "+N more". Offered, and on by default, only while organization accounts are on;
  an admin with a saved column choice adds it from the column picker.
- **The Telegram client can work in groups, and talk to a self-hosted Bot API
  server** (`PhoenixKit.Integrations.Telegram`): `get_chat/3`, `get_chat_member/4`,
  `leave_chat/3` and `set_my_commands/3`, for a host's bot that is added to groups
  (Fotki's media bot). Every call, `download_file/3` and the connection test included,
  goes to `config :phoenix_kit, :telegram_api_base` when set (`Telegram.api_base/0`),
  else Telegram's cloud; a setting that is not an http(s) URL raises rather than sending
  the token elsewhere. `Linking.linked_users/2` lists every account that linked a
  chat, for a bot that asks such a person which account it acts for (`linked_user/2`
  still names nobody for that chat). No migration.
- **A capture date from Telegram Desktop's chat export.** Its files without a name of their
  own are named for when they were sent, day first after an `@`
  (`photo_12@14-05-2021_18-23-45.jpg`, `video_3@…`, `file_7@…`), in the exporting computer's
  local time; `CaptureDate.from_filename/1` now reads that shape (the `filename` source), so
  an export dropped into a library keeps its dates. A day-first date anywhere else is still
  not read: it cannot be told from a month-first one.
- **The admin's user form has the person's avatar controls.** Pick a picture, frame it
  in the crop editor, adjust or reset the crop later, as on the profile page: both pages
  render `PhoenixKitWeb.Live.Components.AvatarEditor`. A change on the admin form is
  saved at once instead of waiting for "Update User", and the person is told ("Your
  avatar was updated.", for a new crop too).
- **Zoom out to fit.** The crop editor zooms out below the fill, down to where the whole
  picture fits inside the avatar's shape, so a wide logo shows whole, on white, instead
  of its middle. `AvatarCrop.min_zoom/2` and `AvatarCrop.zoomed_out?/1` are new.
- **A shape for the site's avatars.** Settings → Users → Avatars offers eleven: circle
  (the default, drawn as before), squircle, rounded square, square, two hexagons,
  decagon, pentagon, diamond, heart and star. Every `user_avatar` and the crop editor
  follow the site's choice, and the editor's zoom floor fits the shape. The masks are
  daisyUI's; the host's Tailwind build picks them up from the kit's sources.
  `PhoenixKit.Users.AvatarShape` and `user_avatar`'s `shape` attribute are new.
- **A person's organizations, changed from their page.** The header of a person's admin
  page lists their companies as chips (a link's type, or Member for the older tie). An
  Owner or Admin detaches one from its × after a one-click confirm (the last manager only
  with "Remove anyway"), and "+ Add" opens one search: Enter attaches the first match (a
  link of the chosen type, or the older tie for a company with its own login), and a name
  nobody has creates a managed organization with the person as its manager.
  `PhoenixKit.Users.PersonOrganizations` goes through the core functions that check the
  actor.
- **A larger avatar on hover.** In the users table and the sessions list, pointing at a
  small avatar shows it larger beside it, in the site's shape and with its crop; a click
  on it opens the user. `user_avatar` takes `peek` for any list; the preview floats above
  the page (`phoenix_kit.js`), so a scrolling table does not clip it.
- **Different roles per person at each organization.** A person's link to an
  organization now has a type and either all its roles or a list of them, so Anna can be
  a Buyer at a company that also sells, while Peter is only a Supplier there. A link
  narrows: a person gets the roles the organization holds that are also on their link,
  and a role it does not hold has no effect. Every existing grant is a manager with all
  roles and behaves as before.
- **A staff level.** Two relationship types are built in. `manager` is what a grant has
  always been; `staff` can act for an organization but not manage it, so they cannot
  invite, remove people or edit the company's profile, and they do not count for the
  last-manager rule.
- **Relationship types as data** (Users -> Relationship types, `RelationshipTypes`). An
  app or an admin adds its own, in plain language: a name and what people of that type
  can do. `ensure/3` creates one at boot and never overwrites an admin's edits.
- **People on the company page.** A People tab lists each person's type, roles, and who
  added them and when, with one dialog to add or change someone: an admin can find a
  person or invite by email, a manager invites by email. Roles the person may not hand
  out stay visible but locked. A person's page has an Organizations tab showing where
  they can act and as what.
- **Invitations carry the access they offer**, and acceptance creates that link. An
  invitation for staff has its own email (`organization_link_invitation`).
- **Translated role names.** The Roles page edits a label and description per language,
  shown everywhere through `Roles.display_name/2`, the role switcher and account menu
  included.
- For hosts: `OrganizationManagers.host_add/4`, `host_update/4`, `people_of/2` and
  `organizations_of/1`, and `Scope.acting_link/1` and `Scope.can_manage_organization?/1`.
  A scope built from a bare organization, outside any session, holds only the roles every
  link allows: all of them until someone is narrowed.
- **A short column name for a custom field.** Settings -> Users -> Custom fields has an
  optional "Column name" (`column_label`), shown as the field's header in the Users
  table, with the full label on hover, and in the column picker, with the full label
  under it. Blank uses the label; the cards, forms and user pages show the label.
- **Rows per page are remembered.** Pick 10, 25, 50, 100 or Auto on any of the Users,
  Roles, Sessions or Live Sessions lists and every one of them opens at that size from
  then on, for you only, on any device. A link that names a size still wins, and "Clear
  Filters" no longer resets it. Every list now starts at 25 (Users was 10, the session
  lists 20) and offers Auto. For a list of your own: `PhoenixKitWeb.PageSize`, and
  `UrlState.put_url_state_default/3` underneath it.
- **One footer for admin lists** (`<.pagination_bar>`): how many rows are shown, the
  pages and the rows-per-page selector, laid out the same on every list.
- **A second line for a column in the column picker** (`<.column_settings_modal>`): a
  column's optional `hint` shows under its label in both lists. A column without one
  looks as before.
- **Filter the Users table by a yes/no custom field.** Turn on "Filter in the Users
  table" on a boolean field (`filterable`) and the filter bar offers Any, Yes and No for
  it. Yes matches `true` and `"true"`; No matches everything else, a user never marked
  included. The filter is in the URL (`?cf=approved:no`, `?cf=approved:no,vip:yes`), so
  a dashboard card or a bookmark can link to it. `Auth.list_users_paginated/1` takes it
  as `custom_fields: [{"approved", :no}]`.
- **An eye button on password fields** (`<.input type="password" password_toggle>`):
  it shows and hides what was typed. On for the login page, both registration
  pages, password reset, the Add account dialog, and the password fields of
  account settings and the email-change page. It is opt-in, so other password
  fields and host forms stay as they were. The button runs in the browser and a
  re-render keeps its state. `phoenix_kit.js` hides the password again when the
  form is sent; with an older copy of that file the button still works, but the
  field goes out as plain text input. A field with the button has spellcheck and
  capitalization off, and Edge's own eye is hidden.

- **Chinese.** Core ships Simplified Chinese (`zh`) for every string, used for
  `zh-CN` and, until a catalogue of their own exists, other Chinese dialects. The
  translations are machine-made: have someone who reads Chinese check the pages your
  users see.
- `Routes.url/2` takes `path/2`'s options, `locale:` included, for a link in someone
  else's language. Also `Routes.path_locale/1`, `Routes.served_locale?/1`,
  `PhoenixKit.Utils.Date.ago/1`, `Notifications.Types.shown/0`,
  `Auth.remember_page_locale/2`, and `RecipientLocale.for_mail/2`,
  `site_language?/1` and `global_locale/1`.

### Changed

- **A user's page reads like a page about someone.** Basic Information, Custom Fields,
  Account Information and Registration Details are label / value rows, the values at
  16 px (daisyUI's card body had made them 14 px, as small as their labels). Basic
  Information gives the name on one row (an organization's name once; it was shown
  twice), the email as a link with a Confirmed / Unconfirmed badge, the username as
  @username and the country with its flag.
- **A person's page has no Organizations tab any more.** It repeated the Organizations
  row of the top card read-only. That row now says what the person can do in each
  company ("Manager · All roles", or the roles of their link), and lists a change as
  soon as it is made.
- **Bigger avatars in the users list.** A grid card's avatar is 64 px instead of 32 px
  (`user_avatar` size `"card"`), a table row's 48 px instead of 32 px, and the header
  of a user's page 160 px instead of 80 px (96 px on a phone). That header's avatar no
  longer moves down when the card grows (the Organizations search opening).
- **The user form edits a person's companies with the Organizations row of their page**
  (add, create, remove, saved straight away like the avatar), in place of the older
  single Organization selector; that older tie shows in the row as "Member". The
  avatar's "Browse Media" button reads "Browse" (it did not fit).
- **The Users table's Account cell reads name, email, @username.** A person with a
  name is named first, with the email under it; Full Name holds the name alone, no
  longer the person's company.
- **A user's admin page is split into tabs.** Who it is (picture, name, status, roles,
  registration date) sits in a header every tab shares, with Edit at hand. Profile holds
  the basic information and custom fields; the new Account tab holds the account record,
  registration details and the CRM contact; Notes and the rest follow. The tab is in the
  URL (`?tab=account`). Permanently Delete moved from a button beside the "..." menu,
  where people were afraid of hitting it, to the end of that menu.
- Removing a role from a link signs out that link's sessions acting as it, as removing a
  role from an account does. Changing a link refreshes open pages.
- The Managers section is now People, on its own tab of the company page instead of
  below every tab. Removing the last manager explains itself, and only then offers an
  administrator the override.
- The login page's "Create an account" link moved up, right under the Log in
  button, above the magic link, QR code and OAuth buttons.
- **The Users table reads better on a tablet.**
  - The first column is headed Account. A company shows its name there, with its
    email under it, so a managed company with no contact email no longer shows a blank
    line, and the row's link, the card view and the roles dialog name it too.
  - Full Name is for people; a company's cell shows "-".
  - The avatar is its own column, first and on by default. ⚠️ An admin who saved their
    own columns, or a site with a default column set, does not get it until they tick
    it.
  - When the table is too wide it drops columns instead of scrolling sideways:
    Location first, then Last Confirmed, Username, Registered, Avatar, Full Name,
    Roles, Status and custom fields. Dates no longer wrap.
  - Shorter labels: Roles, an "Email ✓" or "Email pending" badge, and "Managed".

- **Account mail is in one language, link included.** The confirmation, password
  reset, email change, magic link, registration link and invitation emails built their
  link in the sender's language: an admin working in English sent a German user German
  text and an English link. Text and link now share one language: the recipient's saved
  one, else the site's. Mail a person asks for themselves (magic link, reset,
  confirmation) uses the page they asked on when they have no saved language. The
  `deliver_*` functions of `Auth` take `locale:` for that page; an admin's send passes
  none.
- **A person's language is saved when they register or sign in** on a page in another
  language than the site's, if they have none saved yet. Their mail follows it.
- **After sign-in you land in your saved language** when the sign-in page's address
  named none (a bookmarked `/users/log-in`). A destination that names a language keeps
  it. The URL still decides the page language: nothing reads the preference on a page.
- The language menus (the account menus and the sign-in pages) name each language in
  that language: "Deutsch", "Français", "简体中文". The account menus share their
  accounts list, "Add account" dialog and language list (`AccountMenu`).
- The notifications bell follows a language switch: its id carries the language, so a
  switch mounts a new one (`pk-notifications-bell-de`; the primary language keeps
  `pk-notifications-bell`). It also renders in the page's language now; its own process
  had none.
- Switching between two accounts signed in in the same browser is logged without a
  target and notifies nobody. The notifications already sent read "You switched to this
  account from another signed-in account."; an account an admin creates reads "An
  administrator created your account."; updated roles are listed by their translated
  names.
- My Settings and the profile's notification list leave out the types of disabled
  modules. Their stored preferences are kept.
- The process-wide Gettext locale on the web is the base language (`de`), as it already
  was in mail, so a module reads the same language in both.
- `<.load_more>`'s default count noun is a translated "results", not "items".

### Fixed

- **Fixes from the review of the week's changes** (`dev_docs/reviews/2026-11-09-since-friday/`):
  removing someone's company link now checks the same things as editing it (only an
  Owner removes their own, and only roles the person may hand out), and the two rows say
  why in words when it is refused; the older single company tie is changed only by a
  live Owner or Admin session, re-read under the links' locks; "sign in as this user"
  records the account that actually authorized it (an Admin added to the switcher, not
  the first account), keeps it through switches, and link changes made in that session
  carry it; a role's description edited without language tabs is saved to its
  translations too; `organization.manager_changed` notifications can be muted with
  account notifications and read as a sentence; header widgets no longer treat an
  account added with its own password as borrowed; a read-only People panel ignores
  stale clicks instead of crashing; a saved language no longer rewrites a host page that
  has no translated route into a 404. A system role saved with its English name or
  description untouched still reads in the page's language.
- **An account added to the switcher with its own password enters its own companies.**
  Entering, leaving and the "Acting as" menu all went by the first account of the
  session, so an Admin who had added the account holding the company links saw its
  companies listed and was refused each one. They now go by the account shown when it is
  the first one or one the person added themselves (`MultiSession.person_token/1`, which
  `ManagedOrganizations.Actor.from_session/1` follows too); the company's session is bound
  to that account's, so signing it out of the switcher ends the company's session as well,
  and leaving comes back to it.
- **"Sign in as this user" gives the full experience.** A borrowed account now enters,
  lists and manages the user's own companies as that user (their link, their roles), where
  it used to go by the staff member's account and was refused ("Could not enter that
  organization."). Who signed in is kept: `organization.entered`, `organization.enter_refused`
  and every activity logged through `PhoenixKitWeb.Actor.opts/1` in that session carry
  `impersonated_by_uuid` (`MultiSession.impersonated_by/1`, the new `Scope` field
  `impersonated_by_uuid`). A company entered that way ends with the borrowed account and is
  never remembered across a browser restart. What belongs to the person alone stays
  refused as before (`impersonated?/1`: personal API keys, standing credentials).
- **An Admin signs in as a user from any account of their own.** Who may sign in as whom
  was judged on the session's first account, so an Admin whose admin account had been
  added to the switcher after another one could not. It is now the account shown when it
  is the person's own (the first one, or added with its password); a borrowed account
  still lends nothing on. An Admin may now also sign in as another Admin; nobody signs in
  as an Owner.
- **Entering an organization says why it was refused**: not linked (an unknown company
  reads the same), deactivated, signs in on its own, organization accounts off, email not
  confirmed, session ended, too many switches. `OrganizationSessions.enter` returns those
  reasons, and `organization.enter_refused` records them.
- **An Owner or Admin in an account added to the switcher with its own password manages
  organizations again.** Only the first account of a session could change who acts for an
  organization (People and Organizations rows, the People tab, the user form), so an Owner
  who had signed in to the switcher after a test account was told to switch back.
  `ManagedOrganizations.Actor.from_session/1` now takes such an account as its own root,
  as a fresh login would; a borrowed account ("sign in as this user") and an organization
  slot are refused as before.
- **The People tab is no longer empty for a session that may not manage.** An Owner who
  had switched to another account of the session saw nothing there. It now lists the
  people read-only and says why nothing can be changed ("Switch back to your own account
  to make changes here.", or that only an Owner or Admin can, or that the session's link
  does not allow it, `PhoenixKitWeb.Users.ManageNotice`). The Organizations and People
  rows on a user's page say the same when they offer no changes.
- **An organization has a name, not a first and a last one.** Its page shows
  Organization Name where First and Last Name were, its own settings form edits the name
  (never blank), a profile save no longer writes first or last names for it, and its page
  title is its name even when old first or last names are stored. A person's profile no
  longer writes an organization name. The admin form turning a company into a person
  still saves the names typed with it.
- **An account added to the switcher with its own password is no longer taken for a
  borrowed one.** `MultiSession.impersonated?/1` was true for every account but the root,
  so a person who added their second account by password could not link Telegram or make
  a personal API key in it ("can't be connected from this session"). The session now lists
  the accounts the user added themselves (`pk_own_tokens`: by password, by OAuth, or
  restored from the remembered-accounts cookie), and only an account off that list (an
  impersonation, an organization's slot) is borrowed. A session from before keeps taking
  its added accounts for borrowed until they are added again, and the Telegram card now
  says so. `pk_own_tokens` is a reserved session key for header widgets.
- **A video shorter than half a second was never processed.** Its duration rounded to 0
  seconds, which a file's changeset refuses, so the whole update failed with it: the file
  stayed without its size, capture date and previews, and was marked failed after the last
  try. A clip of any length is now at least 1 second; a reported length of 0 is left out.
- **Saving the admin's user form no longer clears a company tie set meanwhile.** The
  selector posted its "no organization" value when the person had none, so a company
  attached from the user's page while the form was open was dropped on save. The form
  now leaves the tie alone unless the selector is on it.
- The profile page's "Avatar crop updated!" and "Avatar crop reset." were never shown.
- With only the status or email filter on and no match, the Users table said "No users
  are registered yet." and offered no way back. Every filter now counts, and the empty
  state offers Clear Filters.

### i18n

- **The users admin no longer slips into English** (from a client using it in Russian):
  role names in the users list, its cards, the account menu and the new-user hint go
  through `Roles.display_name/2`; the system roles' seeded descriptions are translated
  until someone rewrites them (`Roles.display_description/2`); permission labels on the
  Permissions page, the sub-permissions included, are marked with `gettext_noop` so
  extraction keeps them, and are translated; `CountryData.country_name/1` names the
  country in the page's language; the browser and system breakdown on Sessions says
  "Unknown" in it. The notifications bell and the header widgets were in English on
  every page that did not hand the layout its `current_locale`: the layout now falls back
  to the language the page renders in.
- About 330 more strings are translated in every language: the account menu and its
  "Add account" dialog, the notifications bell, profile settings (Account, Security,
  Connected Accounts), the time zone list, the form validation messages of accounts
  ("must have the @ sign and no spaces" and the rest), pagination's Prev and Next, the
  language switcher, the sidebars, page titles, and admin pages: the user form, Jobs,
  Authorization, Sitemap, the AWS forms, Languages, Sessions, OAuth and the storage
  forms.
- Dates no longer use English month names: the bell, the inbox, the media browser,
  event timelines, the activity entry, integrations and the time display. "Never" is
  translated.

## 3.4.0 - 2026-11-06

Run `mix phoenix_kit.update` (V228 and the new `phoenix_kit.js`).

### Added

- **`<.audio_recorder>`, a microphone recorder any page can use**
  (`PhoenixKitWeb.Components.Core.AudioRecorder`, with an `AudioRecorder` hook in
  `phoenix_kit.js`). A button, a timer, a level meter, Send and Cancel, with the
  upload inside: the page declares no `allow_upload`, has no hidden form and
  writes no JavaScript, and gets one message,
  `{:audio_recorded, id, %{data:, format:, content_type:, duration:}}`.
  `format={:wav_16k}` makes mono 16 kHz WAV in the browser for speech-to-text;
  `format={:native}` keeps what the browser recorded. The format, and a WAV's
  length, are read from the bytes. It works inside a page's `<form>`, with several
  on one page, and inside a LiveComponent (`target={@myself}`). It stays hidden
  where it cannot record. Hosts need `mix phoenix_kit.update` for the new
  `phoenix_kit.js`. No migration.
- Hetzner Object Storage as a storage service and bucket provider (`hetzner`).
  Its connection form asks for the location (Falkenstein `fsn1`, Nuremberg
  `nbg1`, Helsinki `hel1`) and builds the endpoint
  `<location>.your-objectstorage.com`, with the location as the signing region.
  Buckets are addressed virtual-host style
  (`<bucket>.<location>.your-objectstorage.com`), as Hetzner documents. Users
  may bring their own Hetzner bucket, like any other S3-compatible one. No
  migration.
- A backup bucket of a storage profile can keep **originals only** (the
  profile editor's "Originals only" on a backup row; `stores: "originals"` on
  `Profiles.put_bucket/4`): an off-site copy of what cannot be made again,
  without the sizes, tiles and renders that can. Placement, the reconciler and
  library verification leave such a bucket out for derived objects, so the
  copies wanted of a size are capped at the buckets that take one, and sizes
  already on it are removed by the reconciler. Only a backup may store
  originals alone: any other role stores everything. This reads the
  `phoenix_kit_storage_profile_buckets.stores` column again (V205, unused since
  2.53.0); a leftover `derived` value is treated as `all`. Changing it makes
  the profile's files stale. No migration.
- **Storage quotas** (`Storage.Quotas`). An account is charged for the user
  libraries it owns, whoever uploaded into them: originals plus the sizes and
  tiles made from them, each file once (a profile's extra copies are the
  site's cost), trash included until purged, libraries on the owner's own
  storage excluded. The limit is the new `storage_user_quota_mb` setting
  (Settings → Media → Libraries, "Storage per user (MB)"; `0` is none), or a
  host's own answer per account (`config :phoenix_kit, :storage_quota,
  {Mod, :fun}` returning bytes, `nil` or `:default`), for plans.
  `Storage.store_file_in_buckets/7` refuses a new file that would take the
  library's owner past it with `{:error, :quota_exceeded}`; a duplicate the
  uploader already has is never refused, and nothing stored is removed.
  `Quotas.usage/1` and `Quotas.status/1` are for pages that show it. No
  migration.
- **An upload manager** (`PhoenixKitWeb.Components.Core.UploadManager`, with
  `phoenix_kit_upload_manager.js`, also carried in `phoenix_kit.js`), used by the
  media browser, the selector page and the picker modal. Files wait in the
  browser and go to LiveView a few at a time: one goes first as a speed probe,
  and transfers are added while the total speed keeps rising. A panel shows the
  speed, the time left and a row per file, with pause, skip, upload next, cancel
  and retry. `UploadManager.allow_upload/3` sets an upload up in one call, and DOM
  events (`pk-upload:file-done`, `file-failed`, `batch-complete`) tell a page what
  happened. Guide: `dev_docs/guides/2026-11-02-upload-manager.md`.
- **Resumable uploads** (`PhoenixKitWeb.ResumableUpload`, at
  `/api/resumable-uploads`; setting `storage_resumable_uploads`, on by default). A
  file goes in 2 MiB chunks under a signed token, so a pause, a dropped connection
  or a reload carries on from the server's offset. After a reload the browser
  sends what it still holds by itself, and never a file the server already stored
  (`upload_resume={:auto | :ask}` on the media browser). Consume entries with
  `ResumableUpload.consume/3`. Partial files live in
  `config :phoenix_kit, :resumable_upload_dir`, so behind a load balancer the
  chunks of one file must reach the same node. A host's test that drives the media
  browser with `render_upload` sets `storage_resumable_uploads` to `false`.
- Media settings: **Max files per upload** (`storage_max_upload_files`, default
  100, at most 1000; uploads were silently held to 10), **Max concurrent uploads**
  (`storage_max_concurrent_uploads`, default 5, 1 to 20), and editable trash and
  bucket log retention periods.
- **A linked Telegram chat can act for its user** through the machine API:
  `Executor.visible_for/3`, `execute_as/5` and `redeem_as/6` take
  `{:telegram_link, user_uuid, connection_uuid, chat_id}`, built only by
  `Linking.actor_ref/2`. The link is checked on every call, and the chat has the
  user's rights as they stand, narrowed to their default role. It reads, and with
  `allow: :all` proposes writes, each held in a confirmation row bound to that chat
  and bot: a chat reads, turns down and confirms only its own rows, and the
  person's site session may act on any of them. `Executor.link_writes?/0` tells a
  module the core allows this. The link is dropped on a password change, on
  signing out other sessions and when an organization is converted.
- **A feature module can read the site bot all the time.**
  `Linking.handle_updates/3` takes its batches, `config :phoenix_kit,
  :telegram_updates_reader` keeps `poll/1` out of its way, and `getUpdates` waits
  for the request's own `timeout` plus ten seconds. New in the client:
  `Telegram.answer_callback_query/3`, `edit_message_text/5`, `send_chat_action/4`
  and `set_message_reaction/5`. `SessionRef.scope_for_user/2` is the web account
  gate as a public function.
- **Opt-in module sub-permissions.** A module may declare a sub-permission with
  `opt_in: true`: Admin is then not given it automatically, as with core's opt-in
  keys. An existing grant stays until it is revoked.
- **`host_*` entry points for managed organizations**, for a host with its own
  screens or machine API: `ManagedOrganizations.host_create/3`,
  `host_convert_to_managed/3` and `host_convert_to_independent/3`, and
  `OrganizationManagers.host_add/3`, `host_remove/3` and `host_update_contact/3`.
  The host decides who may act; the core records `created_by`, which must be an
  active person.
- The media browser's picker takes `allow_move` (drag the pick to a folder),
  `subtree_toggle` (an "Include subfolders" switch) and `per_page`.
- `MediaGallery` tiles have a menu with **Move to trash**, through the same
  removal guard and dialog as the media browser. Hosts need no new wiring.
- A guide, "Your App as a Module" (`guides/your-app-as-a-module.md`): a host can
  `use PhoenixKit.Module` itself.

### Changed

- **`Auth.update_user_fields/2` and `ChannelConfig.update/3` merge onto the row
  under a lock**, instead of writing back the map of a struct loaded earlier. A
  stale write could put a dropped Telegram link back.
- The installer and `mix phoenix_kit.update` add `import PhoenixKit.Test.Fixtures`
  to the host's `ConnCase`, unless a test source already defines one of its names.
  A fresh Oban block gets `notifier: Oban.Notifiers.PG` when the repo config looks
  pooled.
- The daisyUI check also reads the git dependency a newer `phx.new` declares
  (`deps/daisyui/packages/bundle/`).
- In the media picker, Cancel and Confirm sit in a footer under the grid and stay
  in view however long the folder is.
- Leaf 0.9 and 0.10 are admitted; the lock has 0.10.1.

### Fixed

- **Choosing the first manager of a new managed organization works the way it
  looks.** The Search button only filled a closed dropdown further down the
  page, so pressing it appeared to do nothing, and a search that found nobody
  said nothing at all. The page now has one "First manager" picker after the
  organization's own fields: clicking it lists people, typing narrows the list,
  and no match says so. The person search also finds a full name ("Mari Tamm")
  and a username, which it never did, and the searches on an organization's page
  say when nobody matches.
- **Backblaze B2 works.** ExAws 2.7 looks a host up from the region before a
  caller's host applies, and raises for a region shaped like AWS's that AWS
  does not have, which is every B2 region (`us-west-002`, `eu-central-003`):
  every request to a B2 bucket failed with "s3 not supported in region … for
  partition aws", and checking a B2 connection said "Could not reach the
  storage endpoint". S3-compatible requests now go through
  `Storage.Providers.S3Request`: with a host named, the config is built with a
  region ExAws knows and then signed for the real one, whether the host and region
  come from the caller or from `config :ex_aws`. The off-host key store
  (`Integrations.KeyStore.S3`) goes through it too. Requests to AWS itself (no host)
  are unchanged. ExAws's composite operations (`ExAws.S3.upload/4`,
  `download_file/3`) build the config again for each of their requests, so the
  S3 provider now does them itself through `S3Request`: a file of 5 MB or more
  goes up in 5 MiB parts, four at a time, and a failed upload is **aborted**
  (its parts are no longer left billed on the bucket); a download reads the
  size, then 8 MiB ranges written in order, and leaves no partial file when it
  fails. Before, every upload of 5 MB or more to B2 and every read from B2
  failed. Verified against real B2 and Hetzner buckets (a 12 MB file there and
  back, checksums equal) and against a local S3 stub.

- **The reconciler's file lock works behind PgBouncer and for large files
  (V228).** It was a session advisory lock taken on a pooled connection.
  Behind PgBouncer in transaction pooling, statements outside a transaction
  may each run on a different server connection, so the unlock could miss the
  one that took the lock: it stayed held there, and the file was `:skipped`
  from then on. And the pool takes back a connection held past its 15 s
  timeout, so copying a large video (90 MB from one cloud to another) failed
  the whole batch with "connection is closed", and a storage move stopped
  partway. A transaction advisory lock fixes both but pins a server
  connection for as long as each copy takes, which starved the app's pool on a
  move. The lock is now a **lease in the file's row**: V228 adds
  `phoenix_kit_files.reconcile_lock_token` and `reconcile_locked_until`.
  `Reconciler.with_file_lock/3` takes it with one conditional `UPDATE`, renews
  it while it works, gives it back when the work returns or raises, and a
  holder that dies leaves it to run out (5 minutes). No connection is held
  meanwhile. A process that holds the lease takes it again (a repair runs the
  reconciler). Additive migration, catalog-only.
- **A dropped connection no longer loses an upload.** A file picked while the
  socket was down was never sent, the manager went dead after a reconnect, and a
  file cut mid-transfer was reported done and never stored. This matters on phones,
  where a camera app sends the tab to the background.
- **A file whose processing job fails for good ends as `failed`**, instead of
  staying `processing` for ever.
- The media selector page and the picker modal follow the site's upload size limit.
  They had LiveView's default of 8 MB.
- **The PDF preview works in Chrome.** Its built-in viewer renders nothing in a
  sandboxed frame, so that one iframe has no sandbox now. A link or form inside the
  PDF is no longer contained by the frame.
- **`repair` no longer duplicates an index or key constraint that exists under
  another name.** One of the same structure that no manifest names counts as
  present and is reported as such. An index left invalid does not count.
- **Logout no longer lands on the kit's mount point.** Under `url_prefix`, a host
  with a catch-all route such as `/:username` answered it, so the visitor reached
  that host's "no such user" page.
- **A remembered session comes back on every page**, through
  `PhoenixKitWeb.Plugs.Integration`, not only on pages that run the kit's fetch
  plugs. `guides/integration.md` says how to give the host's session cookie the
  same lifetime.
- The permissions matrix can be edited on a phone: its pinned first column covered
  the whole scroll area.
- Media tile actions are reachable on touch screens. They only appeared on hover.

### i18n

- Every new string is translated in all eight locales.

## 3.3.0 - 2026-11-03

The first release on Hex since 3.0.0: it also ships everything listed under 3.0.1 to 3.2.6 below,
which were versioned on `main` but never published. Run `mix phoenix_kit.update` (V226 and V227).

### Added

- Internal managed-organization creation and conversion, with a required first
  manager, referral admission, credential revocation, and fresh credentials when
  converting back. An administrator's dedicated creation form requires an
  active first manager; organization details provide conversion controls.
- Manager lifecycle locks and last-active-manager protection cover grant
  removal and person deactivation/deletion; leaving an organization without an
  active manager requires an explicit override from a live own-admin session.
  Manager changes record activities and account notifications.

- Managed-organization foundations (V227): manager grants, contact addresses,
  grant-bound session provenance and invitation kinds. Authentication refuses
  independent managed-account logins; scopes exclude Owner, Admin, wildcard and
  API authority.
- Account mail uses a managed organization's contact address, and the mailer
  removes reserved `.invalid` recipients from To, Cc and Bcc.
- Session revocation collects dependent organization sessions under row locks
  and disconnects their sockets after commit, including credential changes,
  user deletion and calls inside host-owned transactions. Rollbacks and
  savepoint rollbacks preserve restored sessions.
- Managed organizations cannot use credential or session settings in embedded
  profile components, and the manager's browser does not trigger organization
  time-zone detection or mismatch alerts. Host-transaction disconnect observers
  stop after 30 consecutive failed database checks.
- Organization switching: enter/leave routes, dropdowns in both navs, and a
  separate durable cookie slot that works while multi-account switching is off.
  Entry is limited per root user and serializes concurrent requests and
  revocation; switching away deletes and disconnects the organization token.
- Shared manager administration in organization details and a non-hideable
  Managers settings tab while acting. Managers invite by email; administrators
  can search and add active people. Grant removal and person deactivation or
  deletion require an explicit own-admin override to leave no active manager.
- Manager invitations with locked, kind-aware acceptance, scoped cancellation,
  generic invite responses, per-person/organization rate limits and mail for
  both existing and new invitees. Kit pages show invitation banners and refresh
  the organization switcher after acceptance; registration and confirmation
  automatically accept the manager kind without changing employment.
- Acting-person attribution in activity metadata and screens, source-browser
  organization sessions, contact addresses in user/session lists, presence and
  mentions, managed badges, and switcher translations in all nine locales.
- Media browser picker mode supports ordered single or multiple selections,
  selection limits, scoped file checks, and uploads isolated from other browsers.
- Picker viewers preview files and select or deselect them without changing
  file details, annotations, or viewer preferences.
- Optional file removal guards check host references before removal and provide
  server-side confirmation, usage details, and host-controlled release actions.
- `MediaGallery` takes `external_picker={true}`: the Add tile asks the host LiveView
  (`{:open_picker, %{selected:, mode:, max_count:}}`) and the host answers with
  `send_update(…, media_selected: uuids)`.
- `Storage.removal_plan(:selection, %{files:, folders:, kind:})` plans a bulk removal as one unit.

### Changed

- Update Etcher to 0.24.0.

### Fixed

- An open user library (`/admin/libraries/<id>`) follows membership changes:
  a promoted member gets the browser's tools without a reload, a demoted one
  loses them, and a removed one is sent back to the list. The media browser no
  longer keeps `readonly`/`own_files_only` from an earlier role once set.
- The media viewer hides the drawing tools on a file whose annotations would be
  refused (a viewer, or a contributor on someone else's file, in a user
  library; a managed library) instead of dropping the shapes silently.

- Forms loaded before organization conversion cannot restore passwords, login
  addresses, Google addresses or forbidden roles. OAuth linking and API-key
  creation/rotation share conversion's account lock to prevent credentials from
  escaping its drain.

- Settings -> API creates no key, rotates no key and creates no service user in a borrowed
  session (an impersonation, or an account added to the session): the token would act as that
  account after the session ends. `Keys.create_key/4` and `Keys.rotate/4` answer `:impersonated`
  to `impersonated: true` for every key, not only a personal one.
- A bulk delete with the removal guard on asks about every file the selection makes disappear:
  a file one selected folder re-homes into another selected folder (or a selected file re-homed
  into a selected subfolder) is trashed with it, and in the Trash view deleted for good, and was
  never asked about.
- The Trash view deletes for good only folders that are in the trash. Renaming, recolouring or
  describing a folder there refilled the grid with the active folders, each offered "Delete";
  Select all in the all-files view no longer picks the folders it does not show.
- Permanently deleting a file another record still references answers "in use" instead of
  crashing the media page; a folder delete keeps the folders that still hold such a file.
- A box selection ends when the button comes up where no `pointerup` arrives, and a press on the
  column's scrollbar starts none; a file found by a search at the root can be dragged to Home.
- A picker's uploads are acknowledged to its own resume hook, so their browser copies are released
  instead of reappearing as "Upload problems" after a reconnect.
- A scoped media browser refuses the orphan view and "Delete all orphaned" (orphans are the
  library's, never a scope's), and a picker refuses "Delete all orphaned".
- With library access revoked mid-session, the refusal closes an open viewer instead of leaving
  a picker's viewer on screen until a reload.
- A library open to "Signed-in users" admits only accounts the site itself admits: an unconfirmed
  email (while `require_email_confirmation` is on) or an unmet referral gate no longer reads its
  files.
- Rotating an object storage connection's keys samples up to five existing objects, so one object
  removed from the bucket no longer refuses every rotation; a bucket whose connection keys became
  unreadable can be disabled.
- The avatar menu's account rows stay inside the menu with a long email.
- The picker viewer's limit badge says "Maximum 1 file".

### i18n

- Every message is translated again in all nine locales: about 290 strings added since the last
  catalog round trip (library access and membership history, backup storage and verification,
  managed organizations, the picker, the removal guard, personal API keys, Telegram) were shown in
  English, and 88 entries per locale served a translation gettext had copied from a similar but
  different message (in English too: "Manage members" read "Managers").

## 3.2.6 - 2026-11-01

### Added

- Permanent, transactional library membership history for additions, role
  changes, removal and voluntary leaving. Owners and current Managers can read
  paginated history in the member dialog; identities resolve at display time.
  Rejected and unchanged operations create no event, and an audit-write failure
  rolls back the membership change. Non-administrator Activity views respect
  current library membership for these records.

### Fixed

- Successful library membership additions, role changes and removals notify
  library-settings subscribers so open readers can recheck access immediately.
- Only library owners may appoint, change or remove Managers; Managers can
  manage Viewers and Contributors and voluntarily leave their own membership.
  Membership mutations serialize on a freshly read library row, and member
  controls reflect the same policy, including stale dialogs after demotion.
- User-library file access follows current membership: former uploaders lose
  private reads and edits, and Viewers cannot edit their earlier contributions.
  System-library uploader privileges are unchanged.
- Open Media browsers recheck user-library permissions for events and uploads;
  embedded viewers recheck edits and annotation writes after role changes.
- Storage can optionally distinguish newly created rows (including cross-user
  clones) from existing duplicates so callers can compensate refused uploads
  without trashing previously accepted files.

## 3.2.5 - 2026-10-31

### Added

- Personal Media Activity tab for library verification and copying history,
  with owner controls, membership-scoped logs and live file/byte totals.
- Read-only presence and SHA-256 verification of originals and optional previews,
  with resumable batches and durable findings. Admission allows one unfinished
  verification per installation and one new check per library every 30 days.
- Transactional job admission hooks and batch history saved atomically with
  checkpoints; copying jobs report incomplete files in the same history.

### Fixed

- Alias the image processor in focal-point detector tests for strict Credo checks.

## 3.2.4 - 2026-10-31

### Fixed

- Update locked Bandit to 1.14.1, Phoenix HTML to 4.4.0 and ssl_verify_fun to
  1.1.8, aligning the development lock with the host's security updates.

## 3.2.3 - 2026-10-31

### Added

- Optional host focal-point detector for face-first subject crops. Detectors
  receive a bounded, oriented JPEG; missing subjects, invalid coordinates and
  detector errors fall back to libvips visual attention. Stored manual focal
  points retain precedence.

## 3.2.2 - 2026-10-30

### Fixed

- Media settings list every library storage bucket with its integration, provider and small
  role icons, instead of hiding backup bucket names behind a copy count.
- Site storage labels use the configured project title in library lists and storage forms.

## 3.2.1 - 2026-10-29

### Added

- Library storage shows live file progress, pending work, retry and job states, and per-bucket
  stored copies, bytes and verification counts. The Media settings page refreshes automatically,
  and adding backup storage keeps the dialog open to show progress.
- Connected storage cards identify the integration, provider, bucket and primary or backup role.
  Bucket pickers hide destinations already attached to the library and label use by other libraries.

### Fixed

- Library dialogs and their settings tabs restore from the URL after reload, reconnect and browser
  navigation, while ordinary progress refreshes preserve unsaved form values.
- Storage errors appear inside the backup dialog. R2 upload denials explain the required object
  write permissions instead of relying on successful bucket listing as proof of upload access.
- Integration key rotation accepts equivalent endpoint spellings while preserving destination
  immutability. Backup checks include retained site storage and equivalent AWS endpoints.
- Personal-storage operations preserve the session's switched role when refreshing permissions.
  Connection changes during library creation produce an actionable error and roll back creation.

## 3.2.0 - 2026-10-29

### Added

- Personal API keys (V226, run `mix phoenix_kit.update`): a holder of the new opt-in
  `api_personal_keys` permission (never granted to Admin automatically) keeps keys of their own
  on "My API keys" (`/profile/settings/api-keys`), acting as themselves with their own rights.
  A personal key must expire (`api_personal_key_max_days`, default 90), never needs approval,
  stops working when its owner loses the permission, and counts against
  `api_personal_key_max_count` (default 5), both set on Settings -> API. Owners can revoke one or
  remove its scopes; nobody but its owner rotates it, and never in a borrowed session. *(Missing
  from this entry when 3.2.0 was cut.)*
- Media browser: box select over the grid, Shift-click ranges, and drag and drop of a whole
  selection onto a folder or the Trash. *(Missing from this entry when 3.2.0 was cut.)*
- Owners can add backup storage to existing libraries from Storage and backups. New buckets
  are tested before attachment; existing storage stays in place while background reconciliation
  copies and verifies files. The dialog shows pending files and recent failed attempts.
- Personal and system integration lists and edit forms show dependent libraries, buckets and
  roles, including disabled buckets and trashed libraries. Private user-library names stay hidden
  from system integration views.

### Fixed

- Storage dependencies now block integration removal and disconnection. Bucket attachment
  shares a database row lock with integration mutations and rejects missing or disconnected
  credentials, closing concurrent deletion and attachment races.
- Existing storage services cannot be switched. In-use destinations stay fixed, and key rotation
  checks every dependent bucket before saving. Failed or stale validation preserves the saved
  credentials and name; edits commit atomically and network checks run outside transactions.
- Separate integrations pointing at the same physical bucket no longer count as independent
  backup copies.
- `/sitemap.html` redirects to `/sitemap.xml` on a site mounted at the root instead of answering
  500 (the redirect target was `//sitemap.xml`).
- `mix phoenix_kit.repair` no longer reports `wrong_shape` for a CHECK constraint whose `AND`
  chain is only nested differently (as after a `pg_dump` restore); only AND/OR nesting, redundant
  parentheses and spacing are ignored.
- The 3.0 upgrade guide says exactly which lower databases are refused and covers rebuilding an
  empty database from a host's old migration files.

## 3.1.0 - 2026-10-27

### Added

- Library access can switch between invited members, all signed-in accounts, and anonymous
  visitors. Owner/admin updates require explicit confirmation and are recorded in the activity
  history. Access transitions invalidate existing app time-window links; sign-in-only files
  require a session, stay on the same origin and use no-store responses.
- Shared library settings workspace in profile and admin lists: editable names and slugs,
  audience warnings, members, storage/renditions and host-registered module settings sections.
  Previous slugs are kept for hosts that support address redirects.

## 3.0.1 - 2026-10-27

### Changed

- Update WebSock adapter to 0.7.0 after upgrading to core 3.0.

### Fixed

- Preserve the personal-storage variant publication fix on core 3.0: new variants are checked in
  the buckets that accepted the write, including owned buckets outside the shared pool.

## 3.0.0 - 2026-10-27

**Core no longer creates the tables of the optional modules, and the database layer for email templates is gone.** An
existing install must be at **V225** (the last 2.x release, 2.65.0) before it upgrades: below that,
`mix phoenix_kit.update` raises `BelowFloorError` naming 2.65.0. Hosts that edited email templates in the admin UI export them
to files first (`mix phoenix_kit_emails.templates.export`). Modules need their own releases that accept core 3.x (the
pin `>= <floor> and < 4.0.0`); release core's 2.65.0, then 3.0.0, then the modules.

### Breaking (3.0): the deprecated shop names of the machine API are gone

The deprecation window of the module-neutral machine API closes: `PhoenixKit.API.Legacy` and everything that read it are removed.

- **Paths.** `/api/shop/v1` and `/mcp/shop` are no longer served (use `/api/public/v1` and `/mcp/public`). With them go the
  `Deprecation` / `Link: rel="successor-version"` headers and the `:deprecated` option of the API plugs; `Paths.entries/0` is now
  `{segments, audience, cors?}`.
- **Settings.** The old rate-limit keys `api_public_cart_rate_per_min`, `api_public_cart_rows_per_ip_hour` and
  `api_public_cart_rows_global_hour` are no longer read as a fallback; only `api_public_token_rate_per_min`,
  `api_public_new_rows_per_ip_hour` and `api_public_new_rows_global_hour` count. The old rows are left in place, not migrated; the
  first Settings -> API save writes the new keys. `Config.int/3` and `Config.rate_limits_without_fallback/0` are removed.
- **Client token.** A public tool must declare `client_token:`; a `cart_token` input property is no longer read as one.
- **Error codes.** `cart_not_found`, `cart_locked`, `unsupported_source` and `insufficient_stock` are no longer answered by core;
  they exist only where an enabled module declares them in `api_problems/0` (otherwise they are an unknown code: a 500).
- **Credentials.** `claim_url`, `checkout_url` and the `/checkout/claim/` marker are no longer treated as credentials by the
  idempotency store or the approvals; a tool declares its secret outputs with `credentials:` (names ending in `_token` stay core's rule).
- **`PhoenixKit.API.RateLimit.check_cart_rows/1`** is removed; call `check_new_rows/1`.

### Breaking (3.0): email templates no longer come from the database

`PhoenixKit.Email.Content` resolves a message from a host override file, then core's (or a module's) shipped default.
The database layer is gone: the `Email.Provider` callbacks `get_active_template_by_name/1`, `render_template/2,3`,
`track_usage/1` and `get_source_module/1` are removed (so is `Mailer.track_usage_after_delivery/2`), `Content.resolved()`
has no `db_template` key, the `:db` source and the email preview's "database template" notice are removed, and V135 no
longer seeds templates. A host that edited templates in the admin UI must export them to files with
`mix phoenix_kit_emails.templates.export` **before** upgrading; the old `phoenix_kit_email_templates` table is left in
place, untouched.

### Breaking (3.0): core no longer creates any module's table

Core's chain used to create 140 tables that belong to 25 modules (`PhoenixKit.Migrations.ModuleOwnedTables`). It no
longer does: V135 and V136–V225 had that DDL removed, and each module's own migration chain creates its tables (every
module has had that chain since the plan `dev_docs/plans/2026-10-25-module-table-ownership.md`). A fresh install gets
core's tables from `mix phoenix_kit.update`, then each installed module's from the same run, in dependency order
(`Migrations.Modules.order_by_dependencies/1`: staff before projects, billing before ecommerce).

- **An existing install must be at V225 (the last 2.x) before it upgrades.** Below that, `mix phoenix_kit.update` and
  `PhoenixKit.Migrations.up/1` raise `BelowFloorError` naming the last 2.x release as the bridge
  (`Postgres.minimum_version/0`). Fresh installs and installs at V225 are unaffected: no schema change.
- **V163 and V176 touch core's own tables only.** They used to repair every broken `phoenix_kit_*` table and validate a
  shared list of constraints that included module tables, so installing core 3.0 over module tables that already existed
  could rewrite a column, delete duplicate rows (V163) or validate a constraint (V176) in a module's table. Both are
  filtered to `ModuleOwnedTables.owner/1 == :core`; `mix phoenix_kit.repair_uuid` stays the explicit tool for the rest.
  A database at V225 (every real 2.x upgrade) never ran either again.
- New [Upgrading to PhoenixKit 3.0](guides/upgrading-to-3.0.md) guide; the README install and upgrade sections now start at 3.0.
- Legacy tables core created and later dropped (`phoenix_kit_ai_accounts`, `phoenix_kit_newsletters_lists`,
  `phoenix_kit_newsletters_list_members`) are no longer created at all.
- `phoenix_kit_doc_documents.project_uuid` gets its foreign key to `phoenix_kit_projects` only where that table
  existed when the document creator's chain ran (it does not depend on projects).
- Tooling: `ModuleChainCheck.check_all/3` and `build_all/3`, and `dev_docs/squash/rehearse_module_chains.exs`
  (`--record-full` / `--compare-full`), prove that core plus the 25 chains rebuild the same schema.


## 2.65.0 - 2026-10-27

**The last 2.x release.** Core 3.0 stops creating the tables of the optional modules (each module's own migration chain creates
its tables) and strips that DDL from its migration modules, so it can only upgrade a database that is already at **V225**.
Upgrade to 2.65.0, run `mix phoenix_kit.update` until it reports V225, and only then move to 3.0; 3.0 refuses a lower
database with a message that names this release. This release also carries what 3.0 needs from the modules: the
`file_references/0` and `expected_schema/0` callbacks, the per-module manifests, and dependency-ordered module migrations.
Nothing in 2.65.0 changes behaviour for a host that does not use them.


**Migrations V224 and V225** (V224, PR #983: an index on `phoenix_kit_activities (resource_uuid, inserted_at)`; V225: `phoenix_kit_files.short_code`, below). Nothing else here migrates.

### Fixed

- **Objects copied between S3 buckets, or stored without options, are served with the right `Content-Type` (#951).**
  `Providers.S3` set the type only when the caller passed `:content_type`, and `Manager.copy_object/3` (the reconcile after a
  profile change) and `Storage.store_new_file/8` pass none, so S3 served the object as `binary/octet-stream` and a browser
  downloaded it instead of showing it. The provider now falls back to the type of the key's extension. Objects already
  stored without a type keep it until their metadata is rewritten (for example `put_object_copy` with
  `metadata_directive: :REPLACE`).

### Added

- **`mix phoenix_kit.update` runs module migrations in dependency order.** `Migrations.Modules.pending/1` (and the new
  `order_by_dependencies/1`) place a module after every pending module its OTP application depends on, so
  `phoenix_kit_staff` and `phoenix_kit_entities` migrate before `phoenix_kit_projects`, and `phoenix_kit_billing`
  before `phoenix_kit_ecommerce`. Until now the order was the display name, which only worked because core created
  every module's tables first. No module change is needed; a cycle keeps name order instead of failing.
- **A short code on every file (V225).** `phoenix_kit_files.short_code` is a random 8-character base58 code (`k3Fq9xA2`: no
  `0`, `O`, `I` or `l`) that names a file in a URL instead of its UUID, with a unique partial index.
  `Storage.ShortCode` makes and checks them; the `File` changeset gives one to every new file (never cast from attrs, never
  changed), and `Storage.get_file_by_short_code/1` finds the file. The migration gives every existing file a code in SQL
  (duplicates redrawn until none repeat, then the index is built); the backfill is one `UPDATE` of the table and the index
  build takes a SHARE lock on it, so run it in a quiet window on a very large site. A code is not a secret and grants
  nothing: the file's library decides who may read it.
- **`Libraries.ensure_public_library/2` and `backfill_public_libraries/1`: a host may give its accounts a public library.** The
  counterpart of `ensure_personal_library/2`, with the same rules (the host's decision, no permission and no room under the limit,
  never a second one, not even after the user trashed theirs), except that it is public (`visibility: "site"`) and never the
  user's default; make the personal one first. Named "Public" unless `:name` says otherwise. Making one is written to the history
  as `storage.library_published` with `"by" => "system"`.
- **`Libraries.change_library_slug/3`**, for a host that names its pages by a library's slug (the admin libraries page and any
  `/<username>/<slug>` address): unscoped like `rename_library/3`, written to the history, refuses a badly shaped, reserved or
  already used slug.
- **Names a host keeps for its own pages.** `config :phoenix_kit, :reserved_library_slugs` and `:reserved_usernames` (both empty by
  default). A name that slugs to a reserved word is given the next free slug (`photos-2`), `change_library_slug/3` and a username
  that is reserved are refused (`"is reserved"`), and a username generated from an email address that is reserved gets a number
  (`admin_1`). Case does not matter; names already taken are not changed. `Libraries.reserved_slug?/1`, `User.reserved_username?/1`.

- **HDR renditions of HEIC and AVIF photos.** `HdrResize` kept a gain map for a JPEG source only, so an iPhone
  photo (a HEIC) got ordinary thumbnails and previews. `HeifHdr` now makes the same Ultra HDR JPEG from a HEIC or
  AVIF that has a `tmap` item (iPhone, Android): `HeifBoxes` reads the file's boxes and its ISO 21496-1
  parameters, ImageMagick cuts the picture, `ffmpeg` decodes the gain map (a tile grid, or a single picture), and
  `HdrResize`'s writer assembles the picture, the map and the Multi-Picture directory. `VariantGenerator` picks the
  writer by container; a size that cannot be made this way (no `ffmpeg` 7.1+, a map with a value per colour
  channel or running backwards, a map of other proportions, anything unexpected) is made the ordinary way, as
  before. A photo's rotation (`irot`) is applied to both pictures, `strip_metadata` and the focus crop work as for
  JPEG sources. Tested against a real iPhone HEIC (pixel-identical to the prototype that was checked in Safari on an
  iPad) and a synthetic AVIF.
- **`Hdr.read/1` of a HEIC or AVIF reads the file's boxes** instead of matching bytes: `"headroom"` and
  `"gain_map_bytes"` are filled, and a new `"parameters"` map holds the gain map's numbers under the names of
  Ultra HDR's `hdrgm` properties. A HEIC whose `meta` box is larger than 512 KB is now recognised too.
- **`Storage.VariantSets.remake_hdr_renditions/1`** remakes only the HDR-eligible sizes (`keep_hdr`, JPEG, a shape
  the map can follow) of files that have a gain map (HEIC and AVIF by default, `containers:` to choose), without
  the cost of `remake_all/1`. Existing HEIC renditions are not seen as out of date otherwise, since `keep_hdr` is
  not in the spec hash.

- **`PhoenixKit.Module.file_references/0`: a module names the places in its own tables that point at a stored file.**
  It returns `{table, condition}` pairs, the same `NOT EXISTS` shape core's orphan-file check has always used
  for module tables; `PhoenixKit.ModuleRegistry.all_file_references/0` collects them from every module, enabled or
  not. A module that implements it takes over its own tables: core's built-in check for them steps aside, decided
  by `PhoenixKit.Migrations.ModuleOwnedTables`. A module that does not implement it keeps core's built-in check, so
  nothing changes for a module version that predates the callback. A callback that raises or returns a malformed
  entry fails closed: no file is treated as orphaned until it is fixed. No default implementation exists on purpose,
  since an empty default would switch core's protection off for every module.
- **`PhoenixKit.Module.expected_schema/0`: a module supplies the manifest of its own tables.** It returns a module
  implementing `PhoenixKit.Migrations.ExpectedSchema.Behaviour`, generated from the module's own chain by
  `dev_docs/squash/generate_module_manifest.exs` (catalog queries only). `PhoenixKit.ModuleRegistry.all_expected_schemas/0`
  collects them from every module, enabled or not, and `mix phoenix_kit.repair` / `doctor` run one more pass per
  manifest after core's, through the same differ and the same additive-only executor. A module is checked only while
  its recorded version equals its chain head: one that is behind gets an info finding (`:module_behind`), one that
  was never migrated none. Findings carry `module:` (the OTP app) and their message starts with the app. No default
  implementation: a module without a manifest is simply not checked, as since the manifest was narrowed to core's
  tables. `PhoenixKit.TestSupport.ModuleChainCheck.build_alone/4` builds core's chain and then the module's alone in
  a scratch schema, for generating and testing a manifest.

### Changed

- **`mix phoenix_kit.doctor` and `mix phoenix_kit.repair` check core's tables only.** The manifest no longer lists
  the 141 tables that belong to modules (`PhoenixKit.Migrations.ModuleOwnedTables`), their columns, constraints,
  indexes, seed rows and the two email-table data invariants. A damaged module table is no longer reported or
  repaired by core; the module's own chain puts it back on `mix phoenix_kit.update`. Nothing is created, changed or
  dropped in any database, and core's migrations still create the module tables on a fresh install.

## 2.64.2 - 2026-10-27

### Fixed

- **Thumbnails in personal storage buckets.** Variant publication checks the buckets that accepted the
  write before location rows exist, including user-owned buckets outside the site's shared pool.
  Explicit bucket reads resolve enabled buckets by UUID, so newly generated previews are no longer
  rejected as `object_missing`.

## 2.64.1 - 2026-10-24

**No migration** (still V223). Ships PR #982's avatar crop editor fix.

### Fixed

- **The avatar crop editor pans again (#982).** After the first move of a drag the picture froze where it was: the
  drag state lost the frame's size, and every later move computed a `NaN` focal point. One pointer (mouse or a finger)
  now pans the whole way in every direction, clamped at the picture's edge as before.

### Changed

- **Avatar crop zoom follows the cursor and the fingers (#982).** The wheel and a trackpad zoom toward the point under
  the cursor, in proportion to how far they turned (a trackpad pinch, `ctrlKey`, too), instead of fixed 8% steps about
  the focal point; two fingers on a phone pinch about their midpoint and pan as it moves; the slider zooms about the
  frame's centre. The stored crop and its layout are unchanged, so saved avatars render as before.
- The `AvatarCrop` hook's drag, wheel and pinch gestures are covered by JS tests (`test/js/avatar_crop.test.cjs`).

## 2.64.0 - 2026-10-24

**Migrations V221–V223.** Run `mix phoenix_kit.update` after upgrading.

**Upgrade notes**

- **`phoenix_kit_ai` must be upgraded together with core, to 0.26.0 or later.** V223 renames
  `phoenix_kit_ai_requests.cost_cents` to `cost`; an older AI release writes the removed column and every usage insert
  fails. V223 rewrites the request journal under an `ACCESS EXCLUSIVE` lock and drops the unused legacy
  `phoenix_kit_ai_accounts` table (its rows are not restored by a rollback); allow a maintenance window for a large journal.
- **The public machine API moved to `/api/public/v1` and `/mcp/public` (#953).** `/api/shop/v1` and `/mcp/shop` still
  answer, with `Deprecation` and `Link: rel="successor-version"` headers, until 3.0.0. `PhoenixKit.API.Actor.cart_token_hash`
  is renamed to `client_token_hash` (no alias); the `api_public_cart_*` limits become `api_public_token_rate_per_min`,
  `api_public_new_rows_per_ip_hour` and `api_public_new_rows_global_hour`, the old keys read as a fallback.
- **Forwarded headers follow `config :phoenix_kit, :trusted_proxies` (#943, #955).** Unset, any loopback or private peer
  is trusted as before. Set it to your proxy's ranges to stop another container on the network from choosing the client
  IP (API `allowed_ips`, rate limits, audit) or the scheme (`X-Forwarded-Proto` for the API context and the OAuth callback
  — `EnsureOAuthScheme` used to believe it from any peer).
- **A key marked "Needs approval" now holds every write (#961)**, not only dangerous ones; reads and dry runs are unchanged.
- **A query parameter ending in `_token` answers `400 token_in_url`** on the machine API (#953), e.g. `?page_token=`.

### Changed

- **AI request costs are stored as dollars (V223, #981).** `cost_cents` (an `integer` that held millionths of a dollar,
  so a cheap call was stored as `0`) becomes `cost`, `numeric(28,18)` US dollars, with existing costs converted. The
  requests' `model` widens to `varchar(150)` (the endpoints' width; a longer id failed the usage insert). The pre-V34
  `phoenix_kit_ai_accounts` table and `phoenix_kit_ai_requests.account_uuid` are dropped, and the unique `uuid` indexes
  beside the AI tables' primary keys are removed, the foreign keys bound to them re-added on the primary keys. A rollback
  restores the V222 shape with an empty accounts table.
- **The public machine API is module-neutral (#953).** Core no longer names a shop: a tool names the input carrying its
  anonymous caller's token with `Tool.client_token` and its secret output fields with `Tool.credentials` (core's rule:
  a known name or any name ending in `_token`), a module adds error codes with the optional `api_problems/0` callback, and
  `RateLimit.check_new_rows/1` is the shared new-rows quota. Every deprecated name lives in `PhoenixKit.API.Legacy`, deleted
  in 3.0.0. The guide is renamed `dev_docs/guides/2026-10-11-machine-api.md`.
- **Settings → API is built from core's components and split into URL-held tabs (#976, #979):** Access, Keys, Approvals
  and the API guide (`?tab=…`), the guide moving in from its own page. Module rows show each tool's availability to an agent.
- **Template usage counts delivered messages only (#972)**, including a provider's queue handoff; failed, blocked and
  development-suppressed messages no longer increment it.
- **`integration_encryption_warn_on_boot: false` silences only encryption switched off on purpose (#954).** A missing
  key (`:disabled_no_key`) is reported regardless, and `Encryption.encrypt_value/1`'s plaintext warning is logged once per VM
  instead of on every save.
- **MCP echoes of client text are clipped by code points, not graphemes (#963, #980)** — "Method not found", the
  protocol-version echo and approval reasons — so one letter with thousands of combining marks is no longer echoed whole.

- **Dates follow the viewer's country (`PhoenixKit.Users.FormatCountry`).** Where a date is shown in "the user's format"
  (`Utils.Date.format_date_with_user_format/1`, `format_datetime_with_user_format/1`, `format_datetime_full_with_user_format/1`,
  `format_date_with_cached_settings/2`, `format_datetime_with_cached_settings/2`, and the `*_with_user_timezone` /
  `*_with_user_timezone_cached` ones for the user they are given) a country now wins over the site-wide `date_format`:
  `09.11.2026` for a German viewer, `09/11/2026` for a British one, `11/9/2026` for an American. It is written by
  `BeamLabCountries.Formats.format_date/2` (`beamlab_countries` ~> 2.1). Anyone without a country, and no site default country, sees `date_format` exactly
  as before, so nothing changes on upgrade until users get a country. The viewer is set when the scope is mounted (the
  `fetch_phoenix_kit_current_*` plugs and the `mount_phoenix_kit_current_*` hooks) and resolved on first use. The time format
  and the date picker (`<.date_input>`, which parses what is typed) still follow the settings. `Utils.Date.format_date/2`
  also accepts `{:country, "DE"}` as a format.

- **The profile's Media tab is rebuilt on core's own components.** The libraries are a `table_default` (name with its
  Default badge, where it is stored, visibility: Public or Private) with the usual toolbar (count, **Create library**) and a ⋮ row
  menu (Open, Rename, Make default, Members, Renditions, Trash; Leave for a shared one), as the Integrations tab. Rename,
  members, renditions and the new-library form are `<.modal>` dialogs with `<.input>` / `<.select>`; an empty list is an
  `<.empty_state>` with the create button; the trash is a small table with Restore. With own storage the form asks for what
  the integration does not already know: an **integration** (the word is used throughout; the form said "connection") and a
  **bucket**. The provider, region and endpoint fields are gone: the bucket takes them from the integration, and the
  integration's service and endpoint are shown under its select. With one integration it is already chosen; with none the
  form sends the user to add one (new tab) and picks the list up again when the window regains focus.
- **`Libraries.create_user_library/3` / `probe_own_storage/3`:** the `"storage"` map takes `"targets"` (a list, or the
  `targets[0]` map a form posts); a single bucket given flat (`integration_uuid`, `bucket_name`, …) still works, and a
  provider, region or endpoint sent anyway wins over the integration's.
- **`Profiles.user_storage_for/1`** adds `buckets` (every one of the user's buckets, main first) beside `bucket`; `mode` is
  `:only` when one of them is the primary. **`Profiles.create_user_profile/3`** takes a bucket or a list.
- **The admin menu offers Approvals only while the site uses them** (`AdminTabs.approvals_visible?/1`,
  `Approvals.in_use?/0`): a key that is not revoked or expired (a revocation or expiry still in the future does not count as
  one) is marked "requires approval", or an approval of any status is still kept. A site where no key asks for approval no
  longer shows an empty entry; `/admin/approvals` itself and the link on Settings -> API answer as before.

### Added

- **API tools run on behalf of a live session (#948, #974, V222).** `Executor.visible_for/3` / `execute_as/5` take a
  `SessionRef` (`Users.Auth.SessionRef.from_session/1`) and act with that person's current rights (actor kind `:user`).
  Reads run directly; with `allow: :all`, for modules an admin ticks under Settings → API ("Agent may act",
  `api_session_write_modules`), a write is held in a confirmation row bound to the person
  (`phoenix_kit_api_confirmations.actor_user_uuid`, V222) and runs once through `Executor.redeem_as/6`, which repeats the
  whole request path.
- **Public API discovery (#944):** a guide at `GET /mcp` (HTML, or Markdown for `Accept: text/markdown`), an RFC 9727
  catalog at `/.well-known/api-catalog`, `Link` headers and an API section in `/llms.txt`, all shown only while the public
  API is on and has a tool, and none naming the admin API.
- **An admin guide to the machine API (#945)**, generated from this installation's tools and error codes, with
  connection snippets for Claude Code, Claude Desktop, VS Code and a generic client (now a Settings → API tab).
- **An Approvals menu entry and a readable approvals page (#946)** at `/admin/approvals`, for `api` holders, with a
  per-viewer badge and previews rendered as fields instead of JSON; offered only while a key requires approval or an
  approval is kept (#970).
- **Per-module API switches (#940)** on Settings → API (`api_disabled_modules`, empty = all on) and an API badge on the
  Modules page; a switched-off module's tools are withheld everywhere, core's `system.*` tools never.
- **`replay: false` on a `PhoenixKit.API.Tool` (#941)** for a write whose answer always carries a credential: it stops
  advertising `idempotency_key` in MCP and OpenAPI and refuses one with `422`.
- **Per-language public URLs through the canonical host resolver (#939):** new `PhoenixKit.Utils.Routes` helpers, so
  modules stop calling `:canonical_host_resolver` themselves.
- **Header widgets for modules and an optional dock column (#950).** The optional `header_widgets/0` callback returns
  sticky nested LiveViews rendered before the notifications bell; `dock: true` adds a third admin-layout column
  (`--pk-dock-width`). Without a widget the layout is unchanged.
- **Module-supplied connection checks (#962):** a module contributing an integration provider names a
  `PhoenixKit.Integrations.Validator` (`validate_connection/1`, or the owner-aware `/2`), run under a deadline with
  credential-safe crash logging.
- **Anthropic (#958) and Z.ai (#967) integration providers** (`:ai_completions`, site-wide and personal connections, a key
  check).
- **An opt-in address policy for personal SMTP integrations (#956):** `config :phoenix_kit, :personal_smtp_policy,
  :restricted` refuses a user's SMTP host on a non-public address at Test Connection and before every send. Off by default;
  site-wide connections are never checked.
- **`Storage.direct_urls/1` (#964)** resolves many file variants at once to the public bucket's object URL, with a fixed
  number of queries; private and ineligible files keep the app URL.
- **Hidden system libraries (#949):** `Libraries.create_system_library(attrs, hidden: true)` for a module's own files —
  private, time-window URLs only, absent from Media, settings lists and pickers.
- **`dedup: false` on `Storage.store_file_in_buckets/7` (#938)**: each call gets its own file row, for a host storing
  files of independent records under one owner (form attachments). The checksum backfill keeps the opt-out.
- **A gallery mode for the media viewer (#965):** Photos-style swiping between neighbours (Fresco 0.15), steady
  controls and a picture that stays put.
- **`<.date_input>` (#936)**: a date in the site format with a clear button and a calendar in the UI language, submitting
  an ISO date (and working before the socket connects).
- **Boot-time Admin permission grants retry and report failures (#973).** The grants return `{:error, _}` instead of
  `:ok`, a supervised `Permissions.AdminGrants` retries failed keys, and a host can wait with
  `Permissions.await_admin_grants/1`.
- **Docs:** core's admin building blocks in `usage-rules.md` (#947), host application API tools (#952), host-neutral
  examples (#966).

- **Tabs of your own on the profile settings strip (`PhoenixKit.ProfileSettingsTab`).** A host lists them in
  `config :phoenix_kit, :profile_settings_tabs`, a module returns them from the new optional
  `c:PhoenixKit.Module.profile_settings_tabs/0` (offered only while the module is enabled). Each has an `id` (its URL,
  `/profile/settings/<id>`; core's ids are refused), a `label` (a string, or an `{m, f, a}` / function called on render, so it
  can be the host's own `gettext`), an `icon`, `after:` (the tab it follows; the end otherwise), and an optional `permission:`
  and `visible:` check of the scope (a check that raises hides the tab). With `live_view:` core declares the page's route in
  its authenticated `live_session`, in both the locale-prefixed and plain URL shapes, ahead of `/profile/settings/:tab`; the
  router recompiles when the config changes. Without it the host routes the page itself, before `phoenix_kit_routes()`. The
  page renders `<ProfileSettingsTabs.profile_tabs active="<id>">` itself; from there every tab navigates. `tab_ids/1`,
  `tab_label/1` and `tab_icon/1` read the registry; an id that is not routed still lands on the first tab.
- **A country on the user (V221, `phoenix_kit_users.country`).** The ISO 3166-1 alpha-2 code of a person's or a company
  account's country, checked against `BeamLabCountries` and stored upper-case. Editable on the profile page and on the admin
  user form, shown on the user details page. A new account starts with its `registration_country` when that is a known code;
  nothing is backfilled for existing accounts (the resolver falls back to `registration_country` at read time). `country` is
  deliberately **not** in `Auth.updatable_profile_fields/0`, so a host's custom field named `country` stays a custom field.
- **`FormatCountry.resolve/1`:** the country whose formats a user reads: their own `country`, else their company's
  (`organization_uuid`), else `registration_country`, else the site default; a source holding an unknown code is skipped.
  `for_user/1`, `viewer/0` and `put_viewer/1` serve the date helpers; a host rendering for someone other than the process's
  viewer (an email) calls `for_user/1`.
- **Settings -> General -> "Default Country for Formats" (`format_country`).** The country used for visitors and accounts
  with none of their own. Empty by default: they keep the Date Format setting.

- **A library can use several of the user's integrations (V206 storage).** In "only here" the first is the main storage and
  the others hold a copy of every file (never served); in "the site's storage, backed up here" each is a backup. Up to
  `Profiles.max_user_buckets/0` (3), five copies in all. The library row says `Your bucket: a (+1 copy)`; purge and the
  object clean-up already covered every bucket of a library's profile.
- **Public user libraries (phase 1 of `dev_docs/plans/2026-10-18-public-user-libraries.md`).** A user with the new
  `storage.public_library` sub-permission (granted to nobody by default) can create a library as **Public** (a Private or
  Public choice in the create dialog, with a warning; final once made). Anyone, signed in or not, can read what is in it
  (`Libraries.can?/3` with a `nil` scope, `can_read_library?/2`, `public?/1`); editing is unchanged. Its files get ordinary
  links; it never appears in site media (`Libraries.exclude_user_libraries/1` replaces `exclude_private/1`, which still
  works, in the media browser, the pickers, the folder listing and the orphan cleanup). An Owner or Admin can suspend one
  (`suspend_library/3`, `unsuspend_library/2`, a Suspend/Restore button in the admin list): it answers as private until
  restored. Publishing and suspending are in the history. Nothing is public unless a user with the permission makes it so.
- **`Libraries.ensure_personal_library/2` and `backfill_personal_libraries/1`** — for a host that wants every account to
  have a private library of its own. The system makes it (no permission, no room under the per-user limit), marked so a
  user who trashed theirs is not given another. **Nothing in PhoenixKit calls them**, they make nothing while "Allow user libraries" is off
  (`{:error, :user_libraries_off}`), and registration is unchanged; the host decides whether, when and what to call it.
- **A "List buckets" button** on the create form: `Libraries.list_own_buckets/3` asks the integration's key for its buckets
  (S3 `ListBuckets`, under the integration check's deadline, via `S3.list_remote_buckets/1`) and the bucket field becomes a
  dropdown. A key limited to one bucket is usually refused; the text field stays and the message says to type the name.
- `Libraries.integration_summary/2`: what a user's integration says about itself (service, bucket provider, region,
  endpoint), never a secret.
- **A module can keep its own settings for a library (`Libraries.module_setting/3`, `put_module_setting/5`).** A package that
  is not core has settings of its own for a library (the photos package's choice of viewer, say), and core should not have to
  name them. `put_module_setting(library, "photos", "viewer", "classic")` keeps the value under the module's namespace in the
  library's `settings` (`settings["modules"]["photos"]["viewer"]`), nil removes it (and the namespace when it was the last
  key). Core keeps the namespacing, the update of only that key, the lock and the history (`photos.viewer`, from and to); it
  knows no key and checks no value beyond a boolean, a number or a string of at most 255 bytes. The namespace and key are
  lowercase words (`{:error, :invalid_namespace | :invalid_key | :invalid_value}` otherwise). Needs no migration.
- **The poster of an HDR video is an HDR photo.** For an HLG video (every iPhone recording) whose `video_thumbnail` size keeps
  HDR, the poster is a JPEG with a gain map (Ultra HDR, ISO 21496-1): an HDR screen shows the highlights above white, any other
  shows the ordinary picture. `VideoHdrPoster` makes it with libvips' `uhdrsave` (in the library `vix` ships; nothing to
  install): ffmpeg writes the frame as linear-light floats, scaled so SDR white (203 nits) is 1.0, and libvips computes the map.
  The switches are the photos' own: the size's `keep_hdr` option (now **on by default** for `video_thumbnail`, and offered in the
  size form for a video JPEG size) and `config :phoenix_kit, hdr_renditions`. Without `vix`, with a libvips older than 8.17, or
  if anything fails, the ordinary tone-mapped poster is made and a warning logged. PQ sources and Dolby Vision profile 5 keep the
  ordinary poster. Existing sites keep what their size says until `keep_hdr` is turned on; videos already made are remade by
  regenerating them.

### Fixed

- **Integration secrets stay out of logs, and key rotation re-encrypts bucket secrets (#942).** Settings and bucket
  writes run with `log: false`, `Setting.value`/`value_json` are `redact: true`, and a failed save logs the changeset's
  errors only. `KeyRotation.rotate/2` now re-encrypts buckets' own `secret_access_key` in the same transaction — before, every
  such bucket failed to decrypt its secret after a rotation and a restart.
- **An object storage key limited to buckets passes Test Connection (#977)** with the note "not allowed to list
  buckets — bucket access was not verified"; invalid keys still fail.
- **Storage endpoint checks refuse IPv6 forms that reach non-public addresses (#957)**: IPv4-compatible `::a.b.c.d`,
  6to4, the local-use NAT64 prefix, site-local, Teredo and documentation ranges passed a personal endpoint's check.
- **A base language's own dialect URL redirects to the base code (#968):** with `en-US` the only English, `/en-US/…`
  goes to `/en/…` instead of serving a duplicate page (`Languages.url_locale_segment/1`).
- **`EnsureOAuthScheme` no longer forces `https` on port 443 when `oauth_base_url` is unset (#971)**: the endpoint's
  `url:` config applies again, its port read whether it is an integer, a string or an environment tuple.
- **The integration picker lit every card's check (#975)**: glued CSS classes are separated. **Dashboard overview grids
  size by their container (#978)**, not the window.
- **`Storage.direct_urls/1` skips a malformed uuid or variant** instead of failing the whole batch.
- **Switching back to a remembered account works again**, and the country select's type-ahead matches names (the flag
  now follows the name).

- **Country format preferences stay current.** Viewers without a personal country follow changes to the site default in
  an open LiveView; embedded identity mounts and scope refreshes also set the viewer's country. The default-country
  setting trims and uppercases its saved code, and a successful profile save redraws the country select from the saved
  values. V221's regression test now applies the migration to an existing account to verify that GeoIP data is not backfilled.

- **An HDR video no longer makes renditions a browser cannot play, nor a washed-out poster.** A phone records HDR as 10-bit HEVC
  (HLG or PQ, BT.2020). Its renditions were encoded as 10-bit H.264 ("High 10"), which most browsers refuse, and its poster was
  a raw frame grab with the HDR signal squeezed into an SDR picture (flat colours, blown highlights). `VideoSource.probe/1`
  reads the source once with `ffprobe`; an HDR source is **tone-mapped to SDR** (`zscale`/`tonemap`, Hable, 203 nit reference
  white, BT.709, 8-bit) after the resize, for every rendition and the poster. Every H.264 and VP9 rendition is now `yuv420p`
  whatever the source (a 10-bit video that is not HDR no longer comes out as High 10). If the tone-mapping fails the ordinary
  rendition is made and a warning logged. The original is stored untouched. SDR sources are unchanged apart from `yuv420p`.
  Keeping the HDR in a rendition (10-bit HEVC) is not done.
- **A video thumbnail of a clip about a second long is made.** The poster was always taken at 1.000 s; a clip of exactly one
  second (a Live Photo's) has no frame there, and FFmpeg answered success without writing a file, so the variant failed later
  as a bare `:enoent`. It is taken one second in, or halfway for a clip under two seconds, and an FFmpeg run that wrote no file
  is now an error that says so.
- **Large files are no longer read into memory to be hashed.** Every checksum of a file on disk (the original's SHA-256 and MD5
  at upload, each rendition's, a URL import, the dedup backfill, `POST /api/upload`) read the whole file with `File.read!/1`
  and held it, twice over, while it hashed; a video of a few gigabytes cost a few gigabytes. They go through the new
  `PhoenixKit.Utils.FileHash` (1 MiB chunks, several digests in one pass), so what a hash costs in memory is the chunk. A test
  stores a 160 MiB file and fails if binary memory rises by more than 64 MiB (the old code rose by 293 MiB).
- **An iPhone's HEIC (and HEIF, AVIF) zooms to the last pixel.** libvips as shipped with `vix` reads a HEIC's size but has no HEVC
  decoder, so no deep-zoom tile could be cut from one and the viewer stopped at the 1920 px rendition. The first tile request
  now makes one full-resolution JPEG of the original with ImageMagick (`ImageProcessor.full_jpeg/3`), keeps it beside the tiles
  (`TileSource`), and cuts every tile from it.
- **`POST /api/upload` takes HEIC, HEIF, AVIF, TIFF and BMP** (it turned them away as "not allowed"), and its size cap follows the
  `storage_max_upload_size_mb` setting (default 500) instead of a fixed 100 MB.
- **`<.time_ago>` reads in the user's language (#969).** Its `TimeAgo` client hook rewrote the text in English once the page was
  live; the component now has no hook and is rendered by the server alone, with `ngettext` plural forms ("1 день назад",
  "2 дня назад", "5 дней назад"; "1 päev tagasi", "3 päeva tagasi"). The tooltip is the moment in the site time zone as
  `YYYY-MM-DD HH:MM` instead of an English date in UTC. A moment ahead of the clock reads "0s ago". The text no longer
  ticks in the browser; it is what it was at the last render. The hook stays in `phoenix_kit.js` for host markup that uses
  `phx-hook="TimeAgo"` directly. i18n: `"%{count}s ago"` is a plural entry in every catalogue; the day forms in et, ru, uk
  and pl are full words with their plural forms.

## 2.63.0 - 2026-10-17

**Migrations V218, V219 and V220** (run `mix phoenix_kit.update`). Ships PR #932 (profile-form hardening), #933 (chart and
picker options), #934 (the machine API: REST, MCP, keys, confirmations, approvals), #935 (real-pixel zoom and burned copies
that keep what the picture is) and #937 (held approval answers), plus the fixes from the reviews of all five.

### Added

- **A machine API for modules to plug tools into (#934).** A closed admin API at `/api/admin/v1` (bearer keys owned by a
  user or a service user, scoped per tool) and an open public API at `/api/shop/v1` (no key, rate-limited per cart token and
  client network), the same tools over MCP at `/mcp/admin` and `/mcp/shop` (Streamable HTTP, tools only, stateless), and
  OpenAPI 3.1 documents generated from the tool registry. Dangerous operations go through dry runs, confirmation codes, an
  approval queue and `Idempotency-Key`, shared by REST and MCP. **Both sides are off by default** (`api_admin_enabled`,
  `api_public_enabled`; an off side answers `404`). Core ships `system.get_identity` and `system.get_approval`; the real
  tools come from modules. Guide: `dev_docs/guides/2026-10-11-shop-api.md`.
  - **Module callbacks:** `PhoenixKit.Module.api_tools/0` and `oban_crons/0`, both optional (default `[]`); install and
    update write module cron entries into the host's Oban crontab, never overwriting host edits.
  - **`api` permission** (Settings → API): opt-in for Admin, so an upgrade does not let every Admin mint bearer keys. Owner
    has it by construction. Service users (`users.api_only`) get no web session on any door.
  - **Settings → API** and an approvals page; strings in the template and the nine locales.
  - **`Activity.log_many/2`** for batch audit writes.
  - **V219** adds `users.api_only` and `phoenix_kit_api_keys`; **V220** adds `phoenix_kit_api_confirmations` and
    `phoenix_kit_api_idempotency` (with a partial index for the stuck-operation sweep). No row is created.
  - **`mix phoenix_kit.update`** inserts `plug PhoenixKit.API.BodyGuard` before `Plug.Parsers` in the host endpoint (2 MB
    body limit, JSON errors; the body is always read as JSON, whatever its `Content-Type` says) and adds the
    `Idempotency.PruneWorker`, `Confirm.ExpiryWorker` and `Confirm.PruneWorker` cron entries. `mcp` is now a reserved path
    segment.
- **Real-pixel zoom in the media viewer (#935).** 100% is one image pixel per screen pixel; a picture opens at fit or 100%,
  whichever is smaller, with a fit/actual toggle and a zoom control.
- **Stacked bars, a week-stepping `date_nav`, a chosen state for `search_picker` (#933).** `bar_chart` takes
  `parts: [%{value, class, label}]` per datum and `y_max`; `date_nav` takes `step`, `label`, `today_label` and
  `event` + `target` for a nested LiveView; `search_picker` takes `chosen` / `clear_event` / `clear_label`. All additive.
- **Viewer libraries are minified in production (#935).** `ViewerLibraries.vendor!/1` runs Etcher, Fresco, Tessera and Leaf
  through the host's esbuild (Etcher 1.3 MB → about 450 KB); without esbuild the readable copy is served.
  `config :phoenix_kit, minify_libraries:` overrides either way.

### Changed

- **V218: the sync per-minute rate-limit default goes from 60 to 600** for `phoenix_kit_sync`; rows still at exactly 60 are
  raised.
- **Burned copies keep what the picture is (#935).** A see-through picture burns as a PNG with its transparency; a photo as
  WebP with see-through margins; an animated GIF stays animated (`ImageProcessor.composite_animation/5`, a still PNG past
  the budget); the server-baked `thumbnail_annotated` no longer flattens onto white; a burn is never composed bigger than
  the picture.
- **The media viewer's arrow tool snaps to shapes (#935).** `connectors={:off}` is gone.
- **The media browser is split into modules (#935)**, taking a full compile from about 18.5 s to 13.3 s; rendered HTML is
  unchanged.
- **Dependencies:** `:fresco ~> 0.14.0`, `:tessera ~> 0.3.9`, `:etcher ~> 0.22.0` (floors, reasons in `mix.exs`) and
  `:beamlab_countries ~> 2.0`.
- **Behaviour change:** a host that calls `update_user_profile(user, %{custom_fields: …})` from server code to write
  arbitrary keys now has them dropped; use `Auth.merge_user_custom_fields/3`.

### Fixed

- **The profile form no longer lets a user forge system `custom_fields` or change their email (#932).**
  `CustomFields.cast_user_input/2` keeps only keys with an enabled, user-accessible definition (never an internal key),
  scalar values of at most 10,000 characters that pass the definition's rules; the profile events drop `"email"`. Forged
  keys had admitted an account past invite-only, minted avatar URLs, planted an `<img src>` beacon and redirected the
  user's own notifications.
- **A stale profile save no longer overwrites newer system fields.** `update_user_profile/2` re-reads the row under
  `FOR NO KEY UPDATE` and validates the custom-field changes against it.
- **An approval no longer runs after the admin API is switched off**, a re-request after the values changed supersedes the
  stale pending approval, `Approvals.finish/3` no longer raises after the write, `Keys.create_key/3` only accepts a service
  user the creator made, and the validator does the cheap bounds checks first (#934 review).
- **Machine API gates and credentials:** admin calls refused before the rate limiter cost one unit over REST as over MCP,
  the limiter's own refusal is not charged twice, CIDR parsing refuses a signed prefix length, `/mcp` reserves a whole path
  segment, and a public tool with a danger must require `cart_token` (`ToolLint`).
- **A repeat of an operation that already waits for approval carries `Idempotent-Replayed: true` (#937)** and returns the
  same `approval_id`; if the values it touches changed meanwhile, the waiting approval is closed and a new one is queued.
  The OpenAPI description, MCP instructions and the guide say so.
- **JSON-decoded stacked bar data renders**: string-keyed `"parts"` no longer draws a blank chart.
- **Rubbing out the last shape restores the clean burned copy**, a selected text's selection box no longer lands in the
  burned copy, burns of transparent pictures keep their transparency, and the viewer's Edit image button works after the
  media browser split.
- **`date_nav`'s day picker honours `phx-target`.**

## 2.62.2 - 2026-10-13

**No migration** (still V217). Ships PR #931 (avatar-menu module tabs, no more dead dashboard links), plus one crash fix from Claude's review of it.

### Added

- **`user_menu:` Tab option.** A user-level tab flagged `user_menu: true` (or `fn scope -> boolean`, evaluated at render
  time) is also listed in the avatar dropdown — the user one and the admin top bar's — after Settings, so a signed-in
  visitor reaches "My Orders" or "My Cart" from every page. `Registry.get_user_menu_tabs/1`, `Tab.user_menu?/2`,
  `UserDashboardNav.user_menu_tab_links/1`; a host opts out of the user dropdown with `authenticated_links` minus
  `:user_menu_tabs`.

### Fixed

- **The default "Dashboard" and "Settings" user tabs are registered only while `user_dashboard_enabled: true`.** Their
  routes are compiled out otherwise, so a module's own user tab (billing's "My Orders") rendered a sidebar with two links
  into a `NoRouteError` (#914).
- **A user-menu tab with a relative path no longer crashes the avatar dropdown.** `Routes.path/2` raises on a path that
  does not start with `/`, so one badly registered tab took down every page carrying the dropdown; such tabs are now left
  out of it.

## 2.62.1 - 2026-10-13

**No migration** (still V217). Ships PR #930's website Telegram bot, plus two crash fixes from Claude's review of it.

### Added

- **A website Telegram bot for user notifications.** An admin ticks **Deliver user notifications through this bot** on a
  website Telegram connection (`Telegram.SiteBot`, setting `telegram_notifications_connection`; one bot at a time, the
  form warns when the bot has a webhook). Each user then links their own chat from Profile → Notifications with one tap:
  a one-time `t.me/<bot>?start=<token>` link (`Telegram.Linking`, 15 minutes, hashed, single-use, private chats only)
  that the card completes by reading the bot's updates while a link is pending. A user's own bot still wins; a site-bot
  failure that is not about the chat (revoked token, deleted connection) is transient and switches nobody off.
- `Telegram.get_me/2`, `Telegram.get_webhook_info/2`, and a `:limit` option on `Telegram.get_updates/2`.

### Fixed

- **Disconnecting Telegram no longer crashes the settings page** when the write fails (`:ok = Linking.unlink/1` is now a
  `case` with an error message).
- **`Linking.create_token/2` returns `{:error, _}`** on a failed insert instead of raising from inside its transaction.

## 2.62.0 - 2026-10-13

**No migration** (still V217). Ships a primary language that outlives the multi-language switch (a single-language site
emits no locale segment), an admin-layout `on_mount` hook, an Edit link in the admin account menu, animated GIF/WebP
renditions, HDR gain maps on cropped renditions, a modal unsaved-input guard, and a Telegram linking fix, plus the
post-merge fixes from Claude's and Codex's checks of them.

### Added

- **A primary language that outlives the multi-language switch** (`Languages.primary_language_code/0`,
  `configured_primary_language_code/0`, `set_primary_language/1`, `single_language?/0`). A "Primary language & URLs" card
  on Settings → Languages stays visible with the switch off. The first switch-on starts from the site's own language and
  turns `default_language_no_prefix` on, so a site that served clean URLs keeps them. See `guides/locale-routing.md`.
- **Single-language sites emit no locale segment** for any locale. A request carrying one is redirected to the clean path
  (302; 307 for anything but GET/HEAD so a POST keeps its body); an admin URL renders as typed under the primary language.
  Sitemap sources, `Multilang` and the content language use the primary language where they hardcoded `"en"`.
- **`:phoenix_kit_admin_layout` on_mount hook:** puts any view in the admin layout and authorizes nothing (fail-open by
  design; pair it with `{:phoenix_kit_require, {:module, key}}`). See `guides/custom-admin-pages.md`.
- **The page's Edit link in the admin account menu:** `admin_edit_url` / `admin_edit_label` from
  `AdminEditHelper.assign_admin_edit/3` are threaded by the admin layout into the menu, first entry, and handed to a host
  layout as assigns.
- **Animated GIF and WebP renditions.** A rendition that keeps the picture's proportions stays animated; crops stay
  stills. Per-size "Keep the animation" option (default on, in the existing options JSON) and the `animated_renditions`
  config switch; animations over 300 frames or 150 million frame-pixels fall back to a still. The file records its frame
  count and duration (shown on the storage details page); an animated file is no longer offered to the image editor.
- **HDR gain maps on cropped renditions:** picture and map are cut to the same part of the photo, a turned photo is cut
  where it is shown, and a box larger than the photo shrinks to fit.
- **A View button beside Download** on a file's storage page, opening a rendition in a new tab.
- **Media grids add columns as the window widens** from the `xl` breakpoint up.
- **Modals guard unsaved input.** `<.modal>`'s `close_guard` defaults to `:confirm`: the first Esc/backdrop attempt on a
  typed-into form is refused with a nudge, a second within a few seconds closes. It also covers daisyUI class-driven
  modals. A modal that saves and stays open clears the guard with `push_event(socket, "pk:dialog-saved", %{id: id})`.
- **`Providers.instructions_for/2` and per-section `:scopes`** for provider setup instructions, so the website Telegram
  form no longer promises chat linking it cannot do.

### Changed

- **Boot reads every module beam once, not three times.** `ModuleDiscovery.current_external_modules/0` answers from the
  last scan while a `stat` fingerprint of the code path is unchanged; `ModuleRegistry.rescan/1` takes a timeout (default
  one minute).
- **The Deep zoom switch on the library page is locked** while the feature is reworked (serving and stored settings are
  unchanged).
- **`Telegram.get_updates/2` no longer defaults to `offset: -1` or `allowed_updates: ["message"]`:** a negative offset
  discards older updates in Telegram, and `allowed_updates` overrode the bot's own subscription. Pass either explicitly.

### Fixed

- **Telegram "Only me" linked whoever messaged the bot last.** It now links a private chat only when it is the only one in
  the peek and says so otherwise, without naming any chat.
- **Dialogs closing on a drag released over the backdrop** (in either direction), **textareas losing a dragged size**,
  and **fold-out sections folding on a patch** (`<details>` keep the reader's `open`).
- **Escape on stacked class modals** is answered by the topmost modal only, and by an open native dialog first.
- **Locale redirects and renamed admin paths:** the single-language redirect runs before the dialect redirects (a POST
  keeps its body), and the admin-request test follows the configured admin segment instead of matching `admin` anywhere.
- **The content language of an unconfigured site named itself `"en"`** in `Settings.get_content_language_details/0`
  instead of English.
- **An empty "Setup instructions" card** no longer renders when all of a provider's sections belong to the other surface.
- **HDR crops and resizes of turned photos:** a quarter-turned crop recorded reversed dimensions, and a proportional resize
  fixed the stored width instead of the displayed one.
- **Animated GIF sizes and focus crops:** the size read from an optimised GIF was its first frame's crop rather than the
  canvas, and a focus crop of an orientation-7 photo returned the whole picture.

## 2.61.0 - 2026-10-11

**Migration V217.** Ships HDR renditions, a per-rendition "remove the camera's metadata" option, HDR gain-map
detection in Media details, and the post-merge fixes from Codex's check of them. Existing renditions are not remade;
regenerate them to apply the metadata fixes.

### Added

- **HDR gain-map detection.** A JPEG that carries an HDR gain map (an iPhone or Pixel photo) is recognised on upload
  and shown in Media details (`Storage.Hdr`, recorded in `files.metadata["hdr"]`).
- **HDR renditions.** A rendition of such a photo can keep its gain map, so it still glows on an HDR screen.
  `Storage.HdrResize` splits the photo into the picture and its map, resizes both with ImageMagick, carries the colour
  profile, EXIF, ISO 21496-1 and gain-map parameters over, and rewrites only what depends on size: the Multi-Picture
  directory and the map's byte length in the picture's XMP. If it cannot be made, the ordinary rendition is.
  `config :phoenix_kit, hdr_renditions: false` turns it off. The standard `medium` and `large` keep HDR.
- **A "Remove the camera's metadata" option per rendition** (`strip_metadata`, on unless a size says otherwise):
  EXIF with the device, time and GPS position, XMP, maker notes and comments are dropped, the colour profile stays,
  and the orientation is applied to the pixels. A phone photo's 150 px thumbnail drops from 113 KB to 8 KB. An HDR
  rendition keeps the gain map and one orientation-only EXIF segment. It applies to sizes made from now on.
- **Rendition options are one JSON column** (`phoenix_kit_storage_dimensions.options`, V217, loaded as
  `Storage.DimensionOptions`: `crop_mode`, `fit_by`, `shape`, `keep_hdr`, `strip_metadata`), so a new option needs no
  migration. V217 copies the three former option columns (V210, V211, V214) into it and empties them; they stay,
  nullable, until a later migration drops them.

### Fixed

- **Stripped HDR renditions no longer leak metadata:** the XMP of both pictures is parsed (`Storage.HdrXmp`) and only
  gain-map properties are kept; the gain map's own segments are filtered too, and an unreadable packet falls back to
  the ordinary rendition instead of being copied.
- **The gain map's byte length in the XMP is corrected whatever the spelling** (prefixes, attribute order, element or
  attribute form), and a rewritten packet over the JPEG segment limit is refused rather than truncated.
- **A second picture whose directory entry does not start at a JPEG marker is ignored** by gain-map detection.
- **HDR state follows edits and restores:** editing an image clears `metadata["hdr"]`, the unedited backup keeps it,
  and reverting restores it; the edited file's own HDR is re-read after processing.
- **Image probes ignore recoverable ImageMagick warnings** (`-quiet`), so a malformed-XMP warning can no longer end up
  in the parsed dimensions, frame count or format.
- **The DataForSEO balance note formats under Decimal 3.2** (its `quantize` now checks the context precision);
  `decimal` moves to 3.2.0, which also clears the `hex.audit` advisory on 3.1.1.
- **EXIF and HDR are recorded only against the bytes they were read from:** the recording transaction now also
  checks that `source_uuid` is still the file's original, so an edit swapping it mid-run cannot be overwritten.

### i18n

- Translations in the eight locales for the new rendition options.

## 2.60.3 - 2026-10-10

No migration. Ships PR #923 (opt-in permanent default-locale redirect); the review found nothing to fix.

### Added

- **`config :phoenix_kit, :default_locale_redirect, status: 301, max_age: 86_400`** makes the `/<default>/...` to
  prefixless redirect permanent for GET and HEAD (`301`/`308`, or `:moved_permanently`/`:permanent_redirect`), sent
  with `cache-control: private, max-age=<max_age>` so only the browser stores it and forgets it after `max_age`
  (one day when missing or invalid). Other methods, hosts without the option and a misconfigured option keep the 302;
  a misconfiguration is logged once per node.

### Fixed

- **`mix precommit` was red on main:** dialyzer flagged `Storage.Hdr.mp_images/2` (from the HDR gain-map detection
  commit) because `int/4` always returns an integer, so its `is_integer` guards could never fail. The dead checks are
  gone; behaviour is unchanged.

## 2.60.2 - 2026-10-10

No migration. Ships PR #922 (media viewer on a small screen, swipe between files, "Invert two-finger pan") and a
follow-up translation fix from its review.

### Added

- **A per-user "Invert two-finger pan" switch** on the profile settings page (Annotation tools). The browser reports
  trackpad fingers after the OS's scroll direction is applied, so no default suits every machine; every viewer
  canvas (plain, burned, live layer, board) now carries the flag.
- **Swipe between files** on a fully zoomed-out picture (`ViewerSwipe`, listening for Fresco's `fresco:swipe`); off
  while the annotation tools are up.

### Changed

- **The viewer's controls fit a small screen.** Fresco's nav is a short row (zoom, clockwise turn, eye, pencil) with
  the rest behind its ⋯ button; the style-panel switch joins that row; previous/next are edge tabs.
- **Requires Fresco `~> 0.13.3` and Etcher `~> 0.21.0`.**

### i18n

- **Ukrainian:** the two "Invert two-finger pan" strings were untranslated; now filled in.

## 2.60.1 - 2026-10-09

No migration. Follow-up to 2.60.0's "Fix all issues" (a change that was not in the release).

### Fixed

- **"Fix all issues" no longer reports a file as intact when it is not.** "Problems left" counted only copies that
  failed verification, so a file with no original record at all, or one that lacked a size, read as fine. It now
  counts failing renditions together with those the file lacks or has made from another spec (`FileReport.problem_count/3`),
  and a reconciliation that could not finish. An original with no record is reported as unrecoverable and nothing is
  made from it.
- **What the reconciler alone did is in the trail.** A size it made, a copy it placed or took away was dropped from the
  report and from the `storage.file.repaired` entry; each is now an action of its own (`made`, `copied`, `removed`).
  A run that changes nothing still writes no entry.

## 2.60.0 - 2026-10-09

Migration **V216** (run `mix phoenix_kit.update`). It adds one column, `key_levels smallint NOT NULL DEFAULT 1`,
to `phoenix_kit_storage_profiles`; no existing file or key changes.

### Added

- **A file has a storage page** at `/admin/media/:uuid/storage` (`media.manage`): the checksum of the original,
  a table of renditions (wanted against stored, state, checksum, buckets, when each was made), **Verify
  renditions** (grouped by bucket), **Make what is missing**, **Regenerate all**, and the unedited original
  (download, restore, delete). A "Library and profiles" card names the file's library, storage profile and
  rendition profile, and whether the file was last placed by the profile's current version.
- **Fix all issues** on that page (`Storage.FileRepair`): every copy is read back, a missing or damaged copy is
  replaced from another bucket's good one (the original too), buckets that hold an object no row names are
  recorded, a size is made again from the original when no good copy is left, and an original with none is
  reported as unrecoverable. It does not reconcile after a copy it could not put right.
- **A repair trail.** Each damaged copy found by Verify or the fixer is a permanent `storage.copy.damaged`
  Activity entry against its bucket, each repair a `storage.file.repaired` one. Settings → Media → History has a
  "Damage and repairs" view (filter by kind, library, bucket), a file's storage page a Storage log, and a
  bucket's page warns about the damaged copies of the last 30 days. Files in a user's private library are not
  written to the site's log.
- **A folder layout choice for storage profiles** (V216, `Storage.KeyLayout`): 0 to 3 two-character hash folders
  between a library's prefix and the file's MD5. New uploads follow their library's profile; a file keeps the
  folder stored on its row. The profiles tab shows how many file folders the busiest folder holds from 10
  thousand to 100 million files.
- **Ukrainian (uk) translations** (#919).

### Changed

- **A file's page is the media view.** `/admin/media/:uuid` redirects to `/admin/media?file=<uuid>` (or the page
  of the library the file is in), keeping `?annotation=`. The viewer sidebar is "Media details": status,
  uploader, update time, file uuid, PDF pages, tags (saved with the title), and Move to trash / Restore / Delete
  forever. The "Storage" link, the uploader and the file uuid are shown to holders of `media.manage` only.
- The header over a file's page names its library: `Media / [library] / <file>`.

### Fixed

- **Sitemap: Publishing posts are listed under each language's own `url_slug`** (#920, #921), the address the page
  itself canonicalises to, instead of the primary language's slug; a post with neither slug nor path is skipped.
- **"Delete forever" in the viewer deleted nothing** when the file was opened from outside the trash view (a
  link, the storage page); it only said "File moved to trash". A trashed file in scope is now deleted.
- **A repair could leave the only good copy to a reconciler's mercy.** When a copy could not be put right it was
  still counted healthy, so the reconciler ran and could unlink a good copy in a bucket the profile no longer
  names. It now reports the failure and does not reconcile.
- **A duplicate upload that heals a file's missing instance row crashed** (`MatchError`) under a profile with 0
  hash folders, and wrote the original under a wrong key with 2 or 3. The MD5 is the last segment of the folder,
  whatever the layout.
- **Repair and regeneration preserve keys shared with another file.** A rebuilt rendition gets its own key
  when another file still references the usual one. Repairs share the reconciler's per-file lock, reload the
  edit state, survive leaving the page, verify unrecorded objects before adopting them, and skip writes to
  disabled buckets. Unresolved copies prevent reconciliation; an unsuccessful attempt creates no repair entry.
- **The viewer honours shared-library contributor restrictions** when saving title, tags, EXIF or rotation,
  and refuses writes after a file moves to another library. Storage-page writes also require library edit access.
- **Per-size downloads remain available in the media viewer**, including custom and annotated renditions,
  without requiring `media.manage`.
- **The old address of a file no longer names a private library** (its uuid) to someone who cannot read it.
- The bucket page's "damaged copies" counts copies, not log entries: verifying the same copy twice counts it once.
- **The EXIF panel no longer shows two buttons and nothing else.** A photo whose EXIF holds tags the panel does
  not print (an orientation, a lens maker) showed "All EXIF" and "Read again" under an empty heading. It now
  says "Nothing here about the camera, exposure, dates or location" and offers the whole dump.
- **A photo with tags but nothing the summary keeps** (a screenshot with only `ColorSpace` and `ExifVersion`) is
  recorded as `{"tags": N}` rather than as having no EXIF, so "All EXIF" is offered; offsets to other data
  (`ExifOffset`, `GPSInfo`) are not counted and are left out of the dump. A photo with no EXIF at all stays `{}`.
- **"This photo carries no EXIF" has a "Read again" button** where the host lets the reader write.

## 2.59.0 - 2026-10-09

Migration **V215** (run `mix phoenix_kit.update`). It adds two nullable columns and a partial GiST index on
`phoenix_kit_files`; no existing file changes, and no extension is needed.

### Added

- **A photo's EXIF is kept, and its GPS position is searchable on a map** (V215). The upload job records the
  camera, exposure, dates and GPS position in `metadata["exif"]` (`Storage.Exif.summary/1`; the camera's
  serial number and the maker note are not kept) and the position in `phoenix_kit_files.latitude` /
  `longitude`, indexed by a partial GiST index on `point(longitude, latitude)` (built-in Postgres, no
  PostGIS). `Storage.list_files_in_scope/2` takes `bounds: {south, west, north, east}`, a box that crosses
  the antimeridian is searched as two (`Storage.Geo`), and `Geo.parse_bounds/1` reads one from a URL or form.
  A photo uploaded before this is read on request: `Storage.read_exif/1` (recorded only while the bytes read
  are still the file's original) and `Storage.exif_tags/1` (the whole dump, read from the original, never
  stored). An edited image is read from its unedited backup.
- **A "Camera & location" panel** on the admin media detail page and in the viewer's sidebar
  (`Core.FileExifPanel`): camera, exposure, dates and position, a "Show on a map" link, **All EXIF** and
  **Read EXIF / Read again**. The viewer offers it only where it offers the title editor, and the buttons that
  record also need a file the host may write.
- **Title, alt text and description in every language from one form** (`Core.FileDetailsFields`): a tab per
  language, one Save, in the viewer's sidebar and on the detail page. The tabs switch in the browser, so what
  was typed in another language is kept; a tab with no text yet carries a dot. `Storage.update_file_details_languages/3`
  writes all languages and the tags in one held write and leaves a language that did not change as it is, so
  another editor's later save of it survives. `FileDetails.by_language/3` reads what a form posted.
- **A file's size in megapixels** (`Shape.megapixels/2`) on the detail page.

### Fixed

- **A tag a camera writes badly can no longer stop an upload or break the viewer.** A number of hundreds of
  digits, a GPS date or time that is not a date or a time, and text in a legacy encoding (not UTF-8, which
  JSON cannot store) were read as-is; oversized numbers raised in the upload job and in "All EXIF", invalid
  timestamps were stored, and invalid text made the summary unwritable. Numbers, including exposure-time
  fractions, are bounded, a GPS timestamp must be a real calendar date and time, and bytes
  that are not valid UTF-8 are dropped where the tags are read (`CaptureDate.parse_exif_properties/1`).
- **`Geo.parse_bounds/1` no longer raises on a coordinate of hundreds of digits** (it reaches a URL).
- **Map bounds wrap correctly after panning several worlds west**, including boxes crossing the antimeridian.
- **Saving a language form preserves newer edits to untouched fields.** Both editors compare with the text
  the form initially showed; correcting a validation error also keeps the other changes awaiting save.
- **`FileDetails.by_language/3` drops a value that is not text** (a client can post a nested map), instead of
  putting it in the form to render.

### i18n

- New strings (language tabs, EXIF panel, dimensions) in all seven locales.

## 2.58.0 - 2026-10-08

Migrations **V212, V213 and V214** (run `mix phoenix_kit.update`). The viewer's JavaScript libraries now come from
the host's own origin: run `mix phoenix_kit.update` (or `mix compile` with the `:phoenix_kit_js_sources` compiler)
so they are copied into `priv/static/assets/vendor/lib/`. Etcher's floor is now `~> 0.20.0`.

### Added

- **The viewer libraries are served from the host's own origin** (PR #915). Fresco, Tessera, Etcher, Leaf,
  SortableJS, Panzoom and wavesurfer are copied into the host's `priv/static/assets/vendor/lib/` as
  `<name>-<version>-<hash>.js` by the compiler (and by `phoenix_kit.update` / `install`), so a host with
  `script-src 'self'` keeps zoom, the editor, annotations, sortable lists and the waveform, and no viewer open
  makes a third-party request. `phoenix_kit.js` names no library URL: the file names come from install facts
  (`window.PHOENIX_KIT_LIBS`, written into `phoenix_kit_modules.js`). A CDN is tried only on the host's opt-in
  (`config :phoenix_kit, library_cdn_fallback: true`, read at compile time). Library URLs carry `?vsn=` so
  Plug.Static caches them for good.
- **One library loader and an admin notice when a viewer library fails to load.** Failures are classified from
  evidence (CSP violation with its directive, or a plain load failure) and shown to Owners and Admins, with
  the console line and a `pk:library-failed` event. `mix phoenix_kit.doctor` checks the compiler, the bundle
  and the install facts.
- **A file's aspect ratio and a Shape filter** (V212). `phoenix_kit_files.aspect_ratio` is a generated column
  (`width / height`, Postgres 12+); `Storage.Shape` reads it (wide from 2:1, tall from 1:2) and
  `list_files_in_scope/2` takes `shape: :wide | :tall` (pictures only). Media's Filter menu gets a Shape
  section, and the grid marks a panorama with a badge. Type, sort and shape live in the URL.
- **New sizes in the Default set** (V213, V214). `thumbnail_square` and `small_square` (cropped around the
  subject), `mini_square` (64 px) and the panorama sizes `thumbnail_wide`, `small_wide` and `medium_wide`,
  made only for wide pictures. A size has a `shape` (any, wide or tall; the standard sizes stay for every
  picture) and the rendition form a "Made for" select. The migrations add them to installs with no files yet;
  a site with files is left alone, and "Reset to defaults" brings them. Grid cards use `small_square` and
  list rows `thumbnail_square` when a file has them.
- **The date formatters show the site time zone** (PR #916). `format_datetime_full_with_user_format/1`,
  `format_datetime_with_user_format/1`, `format_date_with_user_format/1`, `format_time_with_user_format/1`,
  `format_short_datetime/1` and the `*_with_cached_settings` variants move a `DateTime` (or a `NaiveDateTime`
  read as UTC) into the site's time zone, where they printed the stored UTC clock. A `DateTime` in another
  zone is brought to UTC first, so no unset zone ("0", "", nil) needs a time zone database.

### Fixed

- **An upload into a second library no longer clones files from another library.** The duplicate lookup
  matched any library placed alike; a donor must now be in the same library.
- **The Media toolbar menus show the chosen row** (daisyUI 5 renamed `active` to `menu-active`; also on
  Activity and Users), and the Filter button names the type and shape in use.
- **A keyword CSP violation (`inline`, `eval`, empty) no longer reads as the cause of a library failure.**
  Only a violation for an absolute URL is matched against a library.
- **The library notice no longer logs a missing-Gettext-bindings error on every admin render.**
- **A cut-short library write is repaired.** A vendored library is written to a temporary file and renamed,
  and rewritten when its size is wrong.
- **The wide/tall filter lists pictures only**, as the panorama badge does; a wide video is not a panorama.
- **`VariantSets.variant_for/2` and `stand_in/3` skip a size made for another shape.**
- **A URL with `?type[a]=b` no longer crashes the Media page on the next navigation.**
- **The date formatters read the time zone through the settings cache** (one extra uncached read per formatted
  value in a list otherwise).
- **Stacks follow the Media toolbar's type, shape and sort.** Folder preview counts, expanded stacks and
  their additional pages use the same options as the main listing.
- **An explicit null rendition shape returns a validation error**, instead of raising on the database's
  NOT NULL constraint. A shape-only change is recorded in the storage history with its actor.
- **Relative `PHOENIX_KIT_LIB_BASE` values resolve against the page for every library**, including
  wavesurfer's ES module, whose `import()` otherwise resolves against the bundle or rejects a bare path.

### Changed

- **Etcher's floor is `~> 0.20.0`** (it honours `sortableUrl` / `loadSortableFromCdn = false`); the lock moves
  to 0.20.0, `phoenix_pubsub` 2.4.1 and `swoosh` 1.29.0.
- The CDN-pin tests (`leaf_bundle_pin_test.exs`, most of `vendored_cdn_pins_test.exs`) are gone with the CDN
  pins; the dependency ceilings in `mix.exs` are now a manual rule, and the comments say so.

### Known limits

- A 90°/270° rotation made in the viewer is stored in `metadata["rotation"]` only, so such a file keeps the
  shape of its unrotated size (EXIF orientation is handled).
- Renditions of a size whose shape stopped fitting a file (after an edit or a shape change) are kept, not
  removed; the reconciler does not add the new ones until the set's revision moves.
- `phoenix_kit_sortable.js` (the host-importable legacy loader) still loads SortableJS from jsDelivr.

### i18n

- New strings (library notice, Shape filter, panorama badge, "Made for") in all seven locales; the `en`
  catalog's two fuzzy flags are cleared.

## 2.57.1 - 2026-10-08

### Fixed

- **Retrying a kept upload puts it where it was dropped.** A failed upload from a private library could be
  retried from Media and landed there, losing the library's privacy (its files need a time-window URL). A
  kept upload now remembers its library and folder; the problems panel of a library lists only that
  library's uploads, and Retry stores at the recorded folder.
- **A failure to record a received upload no longer loses it.** The bytes are put back where they came from
  before the inbox's copy is dropped, so the browser is only told to let go of its own copy once a server
  copy survives.
- **A refresh now brings the leftovers back.** A record of the previous page load is looked at again once
  it has gone stale (before, the one scan 1.5 s after load saw it as fresh and nothing looked again), and
  the problems panel re-reads the inbox while an upload is in somebody's hands. An upload whose page has
  gone reads as interrupted at once instead of after two minutes.
- **Retry and Discard no longer touch an upload another tab is storing.** Items are claimed by the page
  working on them; a stale panel's Retry or Discard is refused for an item a live page holds, whatever its age.
- **The browser's saved copies follow the library you picked them in**, including after switching libraries
  or folders without a reload (the acknowledgement names the scope the file was picked under).
- **A refusal of a kept upload (another file type only) shows up in the panel at once.**
- **Each browser on a page has an inbox item of its own** for a received upload, so a failure in the second
  one stays findable after a refresh; a readonly browser lets go of its own item. Bytes with no record are
  swept after a week.
- **The HEIC subject finder's preview is removed even when the converter outlives the timeout.**

### Changed

- **The upload inbox directories are private (`0700`)** and every user's inbox is swept at most once an hour
  when an upload arrives, not only when its owner opens the panel.

## 2.57.0 - 2026-10-08

### Added

- **A module's section on the Emails Transactional page can put a button beside "Preview emails".** An entry
  of `email_settings_sections/0` may carry `link: %{label: "..."}`, and the Branding tab then shows a button
  that opens the section's tab (`?tab=module_<id>`); `link: %{label: "...", path: "/admin/..."}` leads to
  that path instead. The button is shown only to users who can see the section (the same permission).
- **The Media and Libraries page headers have a library switcher.** The library name in the header is a
  breadcrumb switcher listing the viewer's own and shared libraries (and the site's), replacing the old
  `<select>`. Every row is a plain link to the library's address, so the page's own access check decides
  what opens. The switcher closes once the library has switched.
- **`config :phoenix_kit, :upload_inbox_dir, "/path"` moves the upload inbox** (default: a directory under
  the system temp dir). See Fixed.
- **The media viewer shows a "Loading full quality…" pill** while a sharper version of the picture is still
  on its way, including on the instant stand-in a step paints first.

### Changed

- **The media viewer's neighbour warming is gentler, and no longer fetches originals.** It used to download the
  small and large variants of both the previous and the next photo the moment the viewer opened, and, on a wide
  screen, both neighbours' multi-MB originals too, racing the sharper version of the photo being looked at. Now it
  waits until the current picture has settled, runs at low fetch priority, and does nothing on data-saver or a
  2G/3G line. It warms the tiny small variant of both neighbours (so a step paints at once) but the large one
  only of the side being stepped towards (the next photo until you step back). Originals are no longer warmed by
  core at all: whether one is worth fetching is high-end viewing, which belongs to a module. Core announces the
  neighbours once settled (`pk:viewer-neighbours`: `prev` / `next` as `{original, aspect}`, `direction`, and the
  viewer `box` as `{width, height, dpr}`), and `phoenix_kit_photos` listens. The modal's `data-neighbor-prefetch`
  and `data-neighbor-prefetch-hi` attributes are replaced by one `data-neighbors` (JSON, per side: `open`,
  `large`, `original`, `aspect`). Without that module, stepping onto a large image on a big screen waits for its
  original instead of finding it cached.

### Fixed

- **An iPhone's HEIC photo now gets its subject-aware crop and every rendition.** Two things failed on a real
  `.HEIC`: a rendition with no format set ("Preserve original") tried to write HEIC, which ImageMagick can read
  but not encode, so it failed (`no encode delegate for HEIC`); and libvips as bundled by `vix` has no HEVC
  decoder, so the subject finder found nothing. A rendition that keeps the original format is now a JPEG (or
  the see-through format for a photo with transparency) when the original is HEIC, HEIF or AVIF. When libvips
  cannot decode a photo, the subject finder looks at a 512 px JPEG preview ImageMagick makes of it
  (`ImageProcessor.preview_jpeg/3`; it applies the EXIF orientation and keeps the usual limits). On a HEIC and
  its JPEG export of the same photo the stored point is the same. Photos already uploaded are fixed by
  **Check every file** on their rendition profile.
- **The External libraries tab checks that ImageMagick can read HEIC**, with why it matters (iPhone and many
  Android photos), what happens without it (the photo is stored but no rendition can be made, every attempt
  fails) and how to enable it. It reads ImageMagick's format list, so it works on ImageMagick 6 and 7; only
  *reading* is needed, since a rendition of a HEIC photo is a JPEG. The "not found" notice names it only
  once a HEIC or HEIF photo has been uploaded.
- **An upload that did not land is no longer lost without a word.** A file over the size limit sat as a
  progress bar stuck at 0% (and held one of the ten slots, so the next drop silently lost a file too), a
  failed store showed one anonymous count and deleted the bytes, a raise in the store took the page down with
  every queued file, and a refresh dropped the transfer. Now each such file is a named row in a problems panel
  with why ("Larger than the 500 MB upload limit", "Up to 10 files upload at once…") and Retry / Discard.
  Received bytes wait in a per-user inbox until they are stored and a failure keeps them; the browser stashes
  picked files (up to 250 MB each, per signed-in user) until the server confirms receipt, so a refresh or
  closed tab offers Resume. A Retry clicked in a browser that takes only another kind of file keeps the bytes
  instead of discarding them.
- **An email section's link path now goes through the shared redirect guard** (`Routes.local_path?/1`), so a
  path with a control character (`"/<tab>/host"`, which browsers read as `//host`) is refused too.
- **The subject finder no longer leaves a preview file behind when it times out** on a large HEIC.
- **A kept upload's record is written atomically**, so a list made while it is being updated can no longer
  take it for broken and drop it.
- **`/admin/libraries` switches to your own library when a shared one has the same slug.**
- **HEIC detection ignores the extension's case** (`IMG_1.HEIC`).
- **Stepping with the viewer's on-screen arrows warms the side being stepped towards**, as the arrow keys do.
- **A malformed resume/retry/discard message from the browser no longer crashes the media browser.**

## 2.56.1 - 2026-10-07

### Fixed

- **Subject crops stay tied to the photo they were made from.** Detection cannot record a point after
  an edit replaces the original, and a rendition cannot publish after its point changes. Editing clears
  the old point; reverting restores the unedited photo's point. Changing or clearing a point marks its
  generated subject crops for regeneration. Different focal points use different stored object keys,
  so copies of a photo with different manual points cannot overwrite each other's crops.
- **A failed subject detector falls back to the middle.** Decoder exceptions are caught inside the
  linked task, and hosts without the optional Vix dependency compile without undefined-module warnings.
- **Video renditions preserve the supported settings.** Height-fixed renditions and posters follow
  their height. Preserving the original container still applies quality, and a rendition shared by
  images and videos converts its 1–100 quality to CRF instead of passing invalid values such as 85.
  MP4 and MOV renditions explicitly select the H.264 encoder when setting CRF.
- **The new image regression fixtures work with ImageMagick 6 and 7**, using the same `convert`
  command as the image processor. Added real FFmpeg output checks for video sizing and quality.

### Upgrading

- If you used subject crops in 2.56.0, run **Check files** on their rendition profile after upgrading.
  Their spec hash now changes, so the reconciler remakes them with separate keys for each point.
  Center crops and renditions that keep proportions retain their hashes.

## 2.56.0 - 2026-10-07

### Added

- **A fixed image rendition can crop around the subject of the photo, not just its middle.** The rendition
  form has a Crop choice for a fixed box ("Around the middle" as before, or "Around the subject"). The
  subject is found with libvips' attention model on a 512 px copy (the optional `vix` package, which bundles
  libvips: add `{:vix, "~> 0.42"}` to the host), stored with the photo (`Storage.FocalPoint`, in
  `metadata["focal"]`, a person's choice never replaced by detection), and every cropped rendition of the
  photo uses the same point. Without `vix`, or for a photo with nothing that draws the eye, the crop stays at
  the middle. Orientation is respected. New column `crop_mode` (V210); no existing rendition is remade.
- **A rendition that keeps proportions can fix its height instead of its width**, for horizontal
  panoramas and rows of photos: "Fixed side" in the rendition form, "240 px tall · width follows the image" in
  the table. A vertical panorama already worked with a fixed width. New column `fit_by` (V211); no existing
  rendition is remade, and the standard sizes keep fixing their width.

- **The External libraries tab lists libvips**, with why it is there (finding the subject of a photo), how it is
  used (only for renditions cropped around the subject, once per photo), what happens without it (the crop
  stays at the middle) and, when it is missing, how to enable it (add `vix` to the app). It is found through
  the `vix` package, not the `PATH`, and the page's "not found" notice mentions it only once a rendition
  actually crops around the subject.

### Fixed

- **A see-through image was not recognised on ImageMagick 7.1.1.** `identify` now prints a channel count after
  the colour model (`graya 3.0`), which the transparency check read as "no alpha", so a PNG with transparency
  got a flat-background JPEG rendition. Only the model is read now.

### Changed

- **A rendition set is now a "rendition profile", like a storage profile.** Both are a named bundle a library
  picks once, when it is created, so both now say "profile": the tab is **Rendition profiles** (beside Storage
  profiles), the button is "New rendition profile", and the library form and page say "Rendition profile".
  Where a sentence said just "the profile", it now says "storage profile" or "rendition profile". The Renditions
  tab also opens its name form only after "New rendition profile" is pressed, like the Libraries and Storage
  profiles tabs, instead of showing it all the time. Code names (`VariantSet`, `variant_set_uuid`), URLs and
  stored data are unchanged; history entries written before this say "rendition set" for deep zoom's default.

- **The Renditions tab says what an image rendition's size means.** The Dimensions column read just "300px";
  it now says "300 px wide" with "height follows the image" under it, or "150 × 150 px" with "cropped to fit",
  the Mode badges read "Keeps proportions" and "Fixed size", and a legend under the image table adds that a
  rendition never enlarges an image. A video rendition shows its configured numbers without a claim about how
  they are applied.

### Fixed

- **A video rendition now follows its own row.** The generator ignored the configured size and quality of
  `360p`, `720p`, `1080p` and `video_thumbnail` (they were fixed at 640x360, 1280x720, 1920x1080 and 640x360,
  at CRF 28, 25 and 23), and scaled any other video rendition to exactly its width and height, stretching a
  video of another shape, at a CRF wrongly mapped from the 1-100 image scale. Now a rendition that keeps
  proportions sets the width and the height follows the video, a fixed one is a box the video is scaled to fit
  inside (never cropped or stretched), neither enlarges a video, and the quality is the CRF you set (VP9 `webm`
  gets `-b:v 0` beside it). A still-frame rendition (the video thumbnail) uses the 1-100 scale whatever it is
  called. The Renditions tab says what each mode does for video, with a legend.

- **Behind a proxy that writes the port, the visitor's address is now read.** Caddy's `{remote}` (and any
  proxy like it) sends `X-Forwarded-For: 203.0.113.7:28858` and `[2001:db8::7]:28858`; `IpAddress` could not
  parse that and fell back to the proxy's own address — one address for every visitor in rate limits, login
  attempts, the website-access lockout, sessions and the "new device" check. `client_address/1`,
  `client_address_from_socket/1` and everything built on them now drop the port from `a.b.c.d:port` and
  `[v6]:port` (a bare IPv6 address is never cut: `2001:db8::1:443` is an address), and they and
  `extract_ip_address/1` report an IPv4-mapped `::ffff:a.b.c.d` as `a.b.c.d`. Which header is trusted is
  unchanged.
- **A session stored with the proxy's address moves to the visitor's once, quietly.** Without this, every
  session signed in before the fix would read as "changed IP" on every request, and strict fingerprinting
  would sign them all out. A token whose stored address is loopback/private, used by the same browser from a
  public address through the proxy (the request's peer is loopback/private), is rebound to that address on
  its next request — no warning, no refusal — and checked as usual from then on. A user agent is easy to
  copy, so this is a one-off loosening of strict mode, not a check: what bounds it is that a session stored
  with a private/loopback address, used again through a private peer (a proxy) from a public address, moves
  once — a LAN client that signed in through the same proxy included. A request straight from a public peer,
  or from another browser, is not rebound.

### Upgrading

- ⚠️ **Behind a proxy that writes the port, addresses change from the proxy's to the visitors'.**
  `WebsiteAccess.AllowedAddresses` compares exactly: an allowed address written as the proxy's (`172.18.0.8`)
  stops matching — list the visitors' public addresses instead, before deploying. Existing sessions move to
  the visitor's address by themselves (above). The first sign-in of each user after the upgrade is a known
  browser on a new address, so it records a device and a `user.new_login_detected` activity entry, but sends
  no "new login" email or notification (that needs a browser the account has not used before). Failed
  website-access attempts counted against the proxy's address no longer count towards anyone's lockout.
- ⚠️ **On a dual-stack listener, IPv4 visitors change from `::ffff:a.b.c.d` to `a.b.c.d`** — with or without
  a proxy. An allowed address written as `::ffff:a.b.c.d` must be written as `a.b.c.d`; each user's first
  sign-in records a new device row (no email, as above); and the website-access lockout counts exact
  addresses, so failed attempts recorded as `::ffff:a.b.c.d` before the upgrade stop counting.

- **The standard video renditions' quality now applies.** The seeded rows all say CRF 28, so on an existing
  install `720p` and `1080p` will be encoded at 28 from now on, where they had been at 25 and 23. To keep
  that quality, set them to 25 and 23 on the Renditions tab (new installs and "Reset to Defaults" are seeded
  that way). Videos already made are not remade by this change.

### i18n

- Translations for the video rendition wording, in all shipped locales.
- Translations for the rendition profile wording, in all shipped locales.

## 2.55.1 - 2026-10-06

### Fixed

- **Machine stamps no longer write permanent settings history** (PR #908). A value a machine rewrites on a
  schedule — the jobs sweeper's `job_runs_last_sweep_at` (every five minutes), the sitemap's generation stats,
  its cached XML/HTML documents and its per-module stats — recorded a permanent `setting.changed` entry on every
  write, burying the Activity feed under rows the pruner never takes. These writers now pass `history: false`
  (cache invalidation and the settings change broadcast are unchanged). The option is refused with
  `ArgumentError`, before the write's transaction, together with `actor_uuid:` or `source: "settings"`: what a
  person changes is always recorded. Entries written by earlier versions stay until removed.
- **Boot no longer re-runs one-shot steps under `update_mode`** (PR #909). `mix phoenix_kit.update` and
  `mix phoenix_kit.doctor` start the host with `update_mode` on, where `Settings.get_setting/1` answers nil, so
  "already done" flags read through it were ignored: the Admin auto-grant handed a custom permission key back
  after an Owner had revoked it, and the media sub-permission backfill re-ran. Both flags are now read from
  their row, and a flag that cannot be read grants nothing (fails closed, including a dead pool). Module
  `migrate_legacy/0` callbacks no longer run in `update_mode`; the host's next ordinary start runs them.

### Changed

- **Test:** the sweep-stamp history test compares entry counts instead of asserting an empty history, so it
  passes on a database that already holds entries from before the fix.

## 2.55.0 - 2026-10-06

### Added

- **The media viewer's eye is back, as a visibility toggle** (PR #907). It only chooses which picture is on
  screen: from the burned view it swaps to the clean original, from the editor it ends the session onto the
  clean original (the burn is composed first), and un-hiding lands on the burned copy. Right-click → Copy image
  works on both finished pictures. Session-only: every open starts with the markup showing. Read-only live
  layers keep Etcher's own `:visibility` eye.
- **Open media ready to annotate** — a per-user switch (profile settings → Media → Annotation tools) that opens
  the viewer with Etcher armed and the toolbar up, for images with annotation rights. Stored in the user's
  `custom_fields` (`media_viewer_open_annotating`), not cleared by "Reset annotation settings".
- **The text box tool** in the viewer's toolbars (Etcher 0.19): a fixed box the text wraps and sizes inside,
  stored as a plain `text` shape with `style.box: "fixed"`.

### Changed

- **Etcher 0.19.0** (`mix.exs` pin and the CDN bundle). Same-tool editing: the shapes a tool draws stay
  grabbable while it is armed. The pin is a floor for the `:textbox` key.
- **Annotation tools moved from the profile's Account tab to its Media tab.** The tab is offered to everyone;
  the libraries card inside keeps its storage gate.

- **Deleting a bucket asks `Delete bucket "<name>"?`** instead of a long warning about when the delete would be
  refused; the refusal itself (in a storage profile, still holds files) is still explained after confirming.
- **The Buckets tab's stats count what they say.** "Active Buckets / Currently in use" counted enabled buckets;
  it is now "Enabled" (with how many are disabled) and "In a storage profile" (with how many are in none and so
  store and serve nothing).

- **The Buckets list shows what each bucket holds.** The Files column no longer repeats the word "files" in every
  row, and Objects and Size columns sit beside it, with the same numbers as the bucket page. They come from one
  batched query (`Storage.bucket_totals/1`) instead of one per bucket.

- **Priority is a storage-profile setting, not a bucket one.** The Priority column is gone from the Buckets
  list, the bucket page and the bucket form. Where new files go is the profile's per-bucket **upload order**
  (Settings → Media → Storage profiles), which is now shown only for a kind of bucket with more writable buckets
  than copies to make; elsewhere the row says the order does not matter. A bucket no longer copies its `priority`
  into the Default profile when it is created or edited, so a new bucket joins with no fixed upload order (the
  shuffled pool). The `priority` column stays for the pre-profile selection and the read fallback order. The
  Buckets list is sorted by name. Docs no longer claim a bucket's priority prefers "the emptiest drive": the
  pool is shuffled, free space is not considered.

- **Each library has a page, and the Libraries list fits.** A library's name opens
  `/admin/settings/media/libraries/:id`: overview and address, what it holds (files, folders, size, and per
  bucket where its objects are, with each bucket's type, service and location), its storage profile and
  variant set, the sync state with Check now / Pause / Resume, its annotated-thumbnail choice, its history, and
  Rename and Delete. The list is down to name, files, size, storage (as text) and sync; the three dropdowns,
  Address, Folders, Rename and Delete are gone from it.
- **A library's storage profile and variant set are chosen when it is created and no longer changed from the
  admin.** The New library form offers them when there is more than the Default of each; the library page shows
  them read-only. Re-pointing a library was a bulk move of its files behind a dropdown. To move where files
  live, change the profile's buckets (Storage profiles tab), which moves every library on it. The context
  functions `Profiles.set_library_profile/3` and `VariantSets.set_library_variant_set/3` still work from code.
  `Libraries.create_system_library/2` takes `storage_profile_uuid` and `variant_set_uuid`; an unknown profile
  or a user's own is refused. Deleting a profile a library is on now says the library keeps its profile.
- **A library's annotated-thumbnail choice moved to its page**, with a note that existing thumbnails are not
  regenerated when it changes.

- **Dimensions are now "Renditions", a tab of Settings → Media.** The sidebar's Media › Dimensions and
  Media › Health items are gone: Renditions (after Storage profiles) and Health (after Libraries) are tabs,
  like Buckets and Libraries. A rendition is a smaller or re-encoded copy of an upload (a thumbnail, a 720p
  video); the old words "variant set", "dimension", "size" and "preset" in the admin are now "rendition set"
  and "rendition", and the add and edit pages for one are `/admin/settings/media/renditions/…`. The old
  `/admin/settings/media/dimensions` and `/health` addresses redirect to their tabs. The Health report is
  read when its tab opens, not when the page loads.
- **Deep zoom (zoomable tiles) moved from the rendition set to the library.** A library's page has a Viewing
  card with a Deep zoom switch beside Annotated thumbnails. A library that has not chosen keeps following its
  set's old flag, so nothing turns on or off; the checkbox is gone from the set. Turning it off only stops
  serving tiles, the ones made stay stored. The ImageMagick notice now asks whether any library has it on.
- **The library page links its rendition set to its tab**, and `PhoenixKitWeb.Live.Modules.Storage.LibraryPage`
  is now in the permission map (`media.manage`) with the other storage pages.

### Fixed

- **Reset annotation settings drew retired pastels.** The viewer's copy of Etcher's old palette is gone; with
  nothing saved the viewer hands Etcher no colours and Etcher seeds its own current presets.
- **A burn taken mid-edit rendered the label editor's input box into the stored copy** (`.etcher-text-editor`
  is now burn chrome).

- **Library creation picks up storage profiles and rendition sets made in another tab.** Opening the Libraries
  tab and its New library form refreshes the choices; the library list uses the loaded names instead of
  reading each profile and set again while rendering.
- **The Renditions tab refreshes when reopened and survives stale row actions.** Deleted or malformed rendition
  ids, and ids from another set, are refused without crashing the page. A set deleted elsewhere falls back
  to the Default when the tab is reopened or its old form is submitted.
- **Library-setting history names the inherited default.** Annotated thumbnails retain "site default";
  deep zoom says "rendition set" when the library has no override.
- **The Health report keeps personal-library filenames private.** Their files still contribute to the totals
  and reconciliation work, but only site-library files appear in the detailed list. A report waiting only
  on personal files no longer says "All Healthy".

### i18n

- Translations for the open-annotating switch, in all seven non-English catalogs.
- Translations for the renditions wording, the Viewing card and the two tabs.
- Translations for the new bucket delete confirmation and stats captions, in all shipped locales.
- Translations for the library page, the creation-time storage choice and the reworded profile refusal.

## 2.54.2 - 2026-10-05

### Fixed

- **An open row menu in a popup no longer goes dark when the popup is patched.** A LiveView patch covering the
  dialog moved the open menu back into its row, hidden, while the hook still counted it open, so the next click
  on the ⋮ did nothing. The hook now notices and puts the menu back in the dialog, and a modal dialog whose
  `open` attribute a patch has momentarily stripped still counts as the portal.

## 2.54.1 - 2026-10-05

### Fixed

- **A row menu could stop opening after its row was patched.** `RowMenu` (2.54.0) set `popover="manual"` on the
  menu once at mount; a LiveView patch of the row while the menu was closed stripped it, and the next open threw
  from `showPopover()` and left the menu unpositioned on screen. The attribute is now applied on every open.

## 2.54.0 - 2026-10-05

### Upgrading

- **`mix phoenix_kit.update` now schedules three workers that older hosts never ran, and the first run of
  `Activity.PruneWorker` deletes activity entries older than `activity_retention_days` (default 90)** from
  every host that had never pruned. Raise the setting before updating to keep more history, or comment the
  entry out of the crontab to decline it (the updater leaves a commented-out entry alone).

### Added

- **`<.table_default fit>` drops the least important columns instead of scrolling sideways.** Header cells
  declare `priority` (the highest number goes first, equal priorities from the right; none never goes), `lead`
  (the one column that stays left and takes the slack) and `width`; the new `TableFit` hook measures the real
  table against its wrapper on mount, on resize and after every patch, and hides whole columns through one
  stylesheet, so stream inserts need nothing. The last visible header cell shows `+N` while columns are dropped, the
  remembered result is put back before first paint on a hard load, and printing shows every column. `fit_pack={false}`
  keeps the dropping and leaves the sizing to a table that sets its own column widths. The Integrations table
  uses it (Account goes first, then Name, then Status). Guide: `dev_docs/guides/2026-09-11-core-components.md`.
- **Every email handed to an adapter leaves a log line**: the subject, the adapter (or the integration) and
  the recipient with the local part masked (`m***@don.ee`), at info when it was sent and at error, with the
  reason, when it was not. Addresses echoed in adapter errors are masked before truncation, including nested
  responses, SMTP charlists, exception structs and improper lists, and building the line can never change what
  `deliver` returns. Never the body, which carries single-use tokens. Without the optional emails
  package a send used to leave no trace at all, and a failed one returned an error to callers that show the
  same page either way.

### Fixed

- **Cron backfills resolve worker aliases and inspect actual scheduled entries.** An aliased digest worker
  (for example `alias PhoenixKit.Notifications.DigestWorker, as: D`) no longer makes the duplicate guard
  refuse every missing cadence. A worker mentioned in another job's arguments, or a longer module name that
  begins with the worker's name, no longer suppresses its own cron entry.
- **The table-fit `+N` indicator remains visible when the final columns are dropped.** It is attached to the
  last surviving header instead of a hidden one.
- **Two crontab entries were never backfilled to existing hosts, and a third was in no crontab at all.**
  `Modules.Storage.Workers.PruneTrashJob` and `Notifications.PruneWorker` were in the generated crontab but
  not in the update's backfill list, so a host that installed before them never ran them. `PruneTrashJob` is
  more than the trash purge: it is what queues the storage backfills and the reconciler, so such a host never
  reconciled its storage profiles. `Activity.PruneWorker` was documented as running daily but was in no
  crontab (not the generated one, not the backfill), so no host ever pruned its activity feed. All three are
  now in the generated crontab, the manual-instructions text (which also lacked the job-run sweeper and prune
  and the bucket-log prune) and the backfill. A test now fails when a worker is in the generated crontab but
  not in the backfill, when the two crontab texts disagree, or when a worker's docs say it runs on a schedule
  and no crontab has it.
- **`mix phoenix_kit.update` no longer skips cron entries when the host's crontab ends in a comment.** The
  Oban config backfill glued `,` onto the tail of the source text, so a comment after the last tuple took the
  comma, the edit stopped parsing and was rolled back, and the host was left without
  `Jobs.SweepWorker` (stuck job runs never recovered), `Jobs.PruneWorker`, `BucketLogPruneWorker` and
  `LoginAttemptsPruneWorker`. Every list splice (worker, digest and scheduled-job entries, the Cron plugin,
  Lifeline, queues) now goes through the new `PhoenixKit.Install.ConfigSplice`, which finds the end of the list
  with comments and string bodies masked and appends after the last real element. A splice that would change
  anything else the host wrote, or add a duplicate plugin, crontab entry or queue (Oban 2.24 names and `alias`
  resolved), is refused and leaves the file untouched.
- **The update ends with one "Manual steps needed" block** listing every config edit it could not make (also
  when the run ends in a failed migration), and the success line says `N manual step(s) below` instead of
  claiming a clean update.
- **A second log-out no longer answers 403.** The log-out button submits the CSRF token of the session it was
  rendered in; once that session is gone (a double click, a second tab) the host's `protect_from_forgery`
  refused an action that had in fact succeeded. `PhoenixKitWeb.Plugs.AlreadyLoggedOut`, ahead of `:browser` on
  the log-out scopes, exempts such a request from the CSRF check only when there is no session token, no
  account stack and no remember-me cookie, so it takes the ordinary path: the same flash and the same
  locale-aware redirect as a first log-out. Wired by `PhoenixKitWeb.Integration`; a host adds nothing.
- **The redirect from a disabled module's page lands on the Disabled tab** (`/admin/modules?tab=disabled`),
  where the module's card and its switch are. It went to the Active tab, which does not list the module at
  all, so the page read like a missing route. The Modules page honours `?tab=active|disabled|not_installed`.
- **Setting labels on the Settings tabs no longer overlap.** A long (translated) description widened the first
  column over the second; labels now wrap and every fieldset track is `minmax(0, 1fr)`. The mention checkboxes
  use the checkbox's own description slot.

### Changed

- **Declining a cron entry means commenting it out inside the Cron plugin's `crontab:`.** The updater skips it,
  says so, and lists it in the closing summary. Before, a comment naming the worker anywhere in the file also
  suppressed the entry; a host that declined an entry that way must move the comment into its crontab list.
- **Provider icons sit in a tile of fixed size** on the Integrations page, so glyphs that fill their box
  differently (an envelope against a sparkle) line up.

## 2.53.0 - 2026-10-04

### Upgrading

- **Run `mix phoenix_kit.update`: it applies V209** (`copies_local` / `copies_cloud` on
  `phoenix_kit_storage_profiles`). Existing profiles keep their total and are split by the buckets they
  have, local first, so no file is placed again. If the local buckets cover the old total, the backfill
  sets **Cloud copies** to zero, even when a cloud bucket is listed. Set it above zero to write to the
  cloud; otherwise the backfill assigns the copies the local buckets cannot take to available cloud
  buckets.

### Added

- **A storage profile counts its copies per kind of bucket: local and cloud** (V209). "Copies of each
  file" is now **Local copies** (on the server's own disks) and **Cloud copies** (S3, B2, R2, Tigris), so a
  profile can keep two copies on disk and one in the cloud, which survives the server. Cloud copies can be
  set only for a profile that has a cloud bucket; a kind the profile wants no copy of is not written,
  whatever buckets it has. If a bucket is taken out of a profile, the reconciler finds the files that fall
  below the count and copies them to another bucket of the same kind (the Health page shows what is left).
  V209 adds `copies_local` and `copies_cloud` to `phoenix_kit_storage_profiles` and splits every existing
  profile's count by the buckets it has, local first; no file is placed again. `copies_originals` stays as
  the total (a CHECK keeps it equal to `copies_local + copies_cloud`) and `copies_variants` is no longer used
  (both follow the counts). A personal backup library's profile gets one cloud copy for the backup and one
  copy on each site bucket, so its thumbnails and tiles now follow the originals onto every site bucket
  and the user's backup instead of one site bucket.

### Changed

- **A bucket in a storage profile holds everything the profile sends it.** The choice of storing only
  originals or only sizes and tiles (the Stores column) is gone, and so is its effect: placement, the
  reconciler and the copy advice no longer read `phoenix_kit_storage_profile_buckets.stores`, so a row that
  had it set is treated as storing everything. The column stays in the table, unused.
- **The copy hints speak of "files" and of local and cloud buckets**, and the "Keep every original on N
  buckets" button is gone: set Local copies or Cloud copies. A new bucket's confirmation says when its
  profile keeps no copy of its kind yet.
- **The storage profiles bucket table's headings are in sentence case**, like the Libraries and Buckets
  tables (Bucket, Role, Upload order, Serve order, Status). 2.52.2 had made them capitals; the rest of
  Storage settings does not use them.

### Fixed

- **The reconciler checks local and cloud counts separately** and verifies the copies it keeps before
  deleting another copy, including a real serving copy. Extra local copies can no longer hide a failed
  or missing cloud copy and mark a file as fully placed. A kind set to zero is no longer written for a
  serving fallback; its old copies are removed only after the wanted kinds have enough copies.
- **Cloud copies can be lowered after the last writable cloud bucket is removed**, and the upload
  minimum can be increased in the same save as the copy counts. The form no longer blocks these edits.

## 2.52.2 - 2026-10-04

### Added

- **The local bucket form shows where the storage path lands on disk.** Under the Storage Path input a
  line shows the absolute path the files go to as you type, and says when the folder does not exist yet
  (you are asked to create it on save), is a file, or cannot be written to. The hint no longer asks for an
  absolute path: a relative one (`priv/media`, the seeded default) is accepted and resolved from the
  directory the application started in.
- **A bucket that several storage profiles list says so** (Settings → Media → Storage profiles). A badge
  under the bucket's name in each profile names the other profiles that use it, the Add bucket picker marks
  such buckets "also in …" (free ones first) with a note, and adding one confirms that it is now shared:
  its on/off switch, size limit and keys belong to the bucket, so they apply to every profile that lists it.

### Changed

- **The storage profiles bucket table fits a normal screen.** The columns are narrower (about 60rem instead
  of 70), and Save and remove share one column that stays in view when the table still scrolls, so the
  remove button is never scrolled out of sight. The headings that carry a tooltip keep the header's
  capitals like the rest.

### Fixed

- **Every form on the Storage profiles and Libraries tabs showed "Unsaved changes" after a reconnect.**
  LiveView replays each form's values to its `phx-change` event when the socket reconnects (a tablet that
  slept, a dropped network), which marked every row dirty. Those forms now recover through an event that
  does nothing (`phx-auto-recover`); `SaveButton`'s docs say a form using it must do the same.
- **Saving a local bucket whose path is a file, or a folder the application cannot write to, crashed the
  form** on an unmatched `case` clause; it now shows an error and stays on the form.
- **The local path's existence check and the "Create path" prompt expanded a relative path from the
  working directory, while files are written under the directory the application started in** (they differ
  in development, where the code reloader changes the working directory). Both now go through
  `Local.resolve_path/1`, as `Local.root/1` does. `Storage.local_path_status/1` is new.
- **The doctor no longer tells a host to delete a duplicate sitemap route that leads to the same controller
  and action** (#904). Such a repeat is usually deliberate (a `/sitemap.xml` declared ahead of
  `scope "/:locale"` so the locale segment cannot capture it) and removing it breaks the route. A repeat
  that leads elsewhere is still reported, now naming the action when both sides share a controller.

### i18n

- Twelve new strings in ru, de, fr, es, it, pl and et; the local path hint was reworded. 0 fuzzy entries.

## 2.52.1 - 2026-10-04

### Fixed

- **`mix phoenix_kit.update` no longer reports success when its Oban schema migration did not take
  effect.** After the staged `phoenix_kit_update_oban_vNN_to_vMM` migration ran, a schema that was still
  behind, unversioned or missing only printed an error and the update carried on; it now raises, stops the
  module migrations that follow, and names the target and the migration path to check.
- **A comment in `PhoenixKit.ObanSchema` named the wrong Oban version**: the Postgres engine's
  `current_version/0` already exists in Oban 2.20, not 2.21.

### Known limitations

- The welcome email is enqueued inside the confirmation's transaction only when Oban runs on the same
  repo as PhoenixKit. With Oban on a separate repo, a confirmation that rolls back leaves its welcome job
  committed, and the email can still be sent.

## 2.52.0 - 2026-10-04

### Added

- **Core's emails are written in Markdown, with a button** (#899). The eight auth emails (confirmation,
  password reset, magic link, login alert and the rest) have Markdown defaults with a call-to-action
  button and the address written out under it, translated into all eight core languages. Markdown email
  bodies gained optional paragraphs (a top-level paragraph whose placeholders all fill in blank is left out
  of both bodies), raw-HTML blocks written as a lone triple-brace placeholder, and links whose label is
  their own address (printed once in the text body).
- **A welcome email**, off by default (`email_welcome_enabled`, Settings → Emails → Sending). It is sent
  at most once, after an address is confirmed — by the confirmation link, a magic link, OAuth or
  magic-link registration. The confirmation only enqueues `WelcomeEmailWorker` inside its own
  transaction, so a rollback takes the job with it; a refused or locked insert is logged and never fails
  the confirmation.
- **The notification email goes through the shared layout** — the email notification channel sends core's
  `notification` email, so it carries the header, footer and a host's overrides like every other email.
- **A core-owned sidebar order for module tabs, and `config :phoenix_kit, :admin_tab_order`** (#901). Core
  now places each module's tab itself instead of leaving the order to load order, with id tie-breaks. A
  host moves tabs, or whole groups, between groups and positions with `:admin_tab_order` (see
  `lib/phoenix_kit/dashboard/ADMIN_README.md`); unknown groups are ignored with a warning.
- **`mix phoenix_kit.update` steps Oban's schema up to the Oban library** (#902). Oban's schema is
  versioned apart from core's chain, and core's open `~> 2.20` pin lets a host move to a newer Oban that
  expects a newer schema — under Oban 2.24 (schema v14) every unique insert, cron's included, failed with
  `invalid input value for enum oban_job_state: "suspended"`. The update checks the schema at core's
  prefix and at the host Oban config's prefix and writes a host migration
  (`phoenix_kit_update_oban_vNN_to_vMM`) that runs `Oban.Migration.up/1`; `mix phoenix_kit.doctor` and
  `status` report the version, and the application logs one warning at boot when it is behind.

### Changed

- **The HTML body of an email is built from the highest-priority host part first.** A host that
  overrides only `text.txt` of an email now gets its own words in the HTML version too, instead of an
  HTML version built from the caller's `html` or `markdown` default. The text body order is unchanged.
- **The email-confirmation waiting screen is shorter** (#900): one line with the address and when it was
  sent. With no confirmation on record it says so instead of claiming an email went out.

### Fixed

- **The admin Modules page no longer rescans every beam file on each mount** (#895).
  `ModuleDiscovery.cached_external_modules/0` keeps the scan until `ModuleRegistry` rescans or a module is
  registered/unregistered; concurrent cold readers share one scan (node-local lock). Compile-time callers
  still read the disk.
- **The dev server no longer rescans beam files on every request** (#898). The router's
  `__mix_recompile__?/0` uses `ModuleDiscovery.module_hash_fast/0`, which fingerprints the code path with
  `stat` only and runs the full scan when the fingerprint changed. A merge dropped the module attributes
  behind its memo, which made every call fall back to a full scan; they are restored, and a fall-back is
  now logged.
- **The schema manifest no longer carries the newsletters template foreign key** (#896); the newsletters
  module owns that table's shape.
- **The Oban schema check works on Oban 2.20–2.21**, where `Oban.Migration.current_version/1` is not
  public yet, and follows the `{repo, opts}` form of the Oban `:repo` option.
- **The welcome email enqueue catches an exit** as well as a raise, so a dead pool on a magic-link
  registration cannot fail the response.

## 2.51.0 - 2026-10-04

### Added

- **A page per bucket** (Settings → Media → Buckets → the bucket's name, `/admin/settings/media/buckets/:id`).
  Edit stays the form; the page links to it and offers Enable/Disable, Delete and Add to profile, all through
  the guarded context calls (a bucket in use is refused with the usual message). Five sections:
  - **Overview** — location, service, the Integrations connection (linked for a holder of
    `integrations_system`), the "Keys on bucket" badge, access type, priority, maximum size, CDN, created and
    updated. The type/service/location wording now lives in `Storage.BucketInfo`, shared with the list.
  - **Used by** — each site profile with role, status and the libraries behind it; a user's profile and
    libraries are counted, never named.
  - **Contents** — files, objects, bytes, originals apart from derived, a capacity bar against `max_size_mb`
    (the disk's free space for a local bucket) and a per-library breakdown (user libraries aggregated).
    New `Storage.bucket_contents/1`; loaded with `start_async`, never in `mount/3`.
  - **Health** — a **Test connection** button (never run on open: it writes, reads and deletes a real object)
    over the new `Storage.probe_bucket/1`, which probes the saved bucket without passing a key through the
    assigns; location rows by status (`Storage.bucket_location_health/1`); the files still on a draining bucket.
  - **History** — every change to the bucket and to its rows in profiles, kept permanently, following live.
  A user's own bucket (V206) does not open here. The Buckets list links each name to its page. Gated by
  `media.manage` like the other storage screens.

- **V208: the bucket log, and a Log section on the bucket page.** `phoenix_kit_bucket_log` (no foreign key,
  so it never blocks deleting a bucket; `Storage.delete_bucket/2` removes the bucket's rows) records, for a
  **site** bucket only (a user's own bucket and an unsaved form test are never logged):
  - every write, read or delete that **failed** (`Manager` reports it in the background through
    a dedicated supervisor capped at four tasks, skipping diagnostics when unavailable or full), with a
    controlled diagnostic that excludes response bodies, headers, URLs and credentials;
    a missing object on read or delete is how a failover starts and is not logged (failed writes are),
    and a success is not logged either — a row per request would swamp a busy site;
  - every **probe** of a saved bucket (`Storage.probe_bucket/1`) with its result and how long it took, so
    latency over time comes from the probes;
  - the same failure within a minute of its first occurrence is **one row** with a count, so a bucket
    that is down does not write a row per request.
  The page shows the failures of the last day, the last failure, a chart of the latest probe times, and the
  entries (all, or failures only). The last probe's result now outlives a reload. A host that has not run the
  update yet gets a notice instead of an error. Entries are pruned daily to `bucket_log_retention_days`
  (default 30) by `Storage.Workers.BucketLogPruneWorker`; `mix phoenix_kit.update` adds its cron entry
  (`20 4 * * *`) to existing hosts. The manifest declares the table, its columns, constraints and indexes.

### Fixed

- **Bucket page review findings.** Shared keys count once in bucket object/byte totals while every logical
  file and library remains counted. Failure logging has no synchronous fallback into file transactions,
  and log messages and displayed probe errors contain only controlled diagnostics. Continuous failures
  start a new row after a minute; probes sharing a timestamp have a deterministic order. Navigating to
  another bucket resets its probe and contents, and legacy credentials stay out of page assigns while
  bucket actions reload the stored row before changing it.

### i18n

- New strings translated in all seven locales, 0 fuzzy.

## 2.50.0 - 2026-10-03

### Changed

- **Languages is core and always on; the Modules page toggle becomes a switch on its own settings page.**
  Languages was a feature module with an Enabled/Disabled card on Modules, but it is bundled, nothing
  installs or removes it, and what the toggle really controlled was whether the *site* is multi-language.
  It now follows Jobs: `languages` is a core permission key (`Permissions.core_section_keys/0`, so
  `feature_enabled?("languages")` is always true), its Settings → Languages tab is a core admin tab, and
  `PhoenixKit.Modules.Languages` is no longer a `PhoenixKit.Module` or in `ModuleRegistry`. The first card
  of Settings → Languages is **Multiple languages**, the same `languages_enabled` setting
  (`Languages.enabled?/0`, `enable_system/0`, `disable_system/0`), so an existing install keeps its state,
  its role grants (the key is unchanged) and its configured languages. Off, the site serves its
  configured fallback locale only and the page shows just the switch; on, the configuration, URL behaviour and switcher preview
  appear. The page used to be refused by `Auth` while the module was off, so the switch could only be
  reached from Modules; the core key is what lets it live on the page.
  - Language configuration APIs keep their behavior; the former `PhoenixKit.Module` callbacks are removed.
    `get_languages/0` now backs the settings page (empty while off)
    instead of the preview list, which no admin screen shows any more.
  - Full operator-access checks now require `languages` even while the site's multi-language switch
    is off. Custom roles keep their existing grants; no additional authority is backfilled.
  - `migrate_legacy/0` (the one-time copy of `publishing_default_language_no_prefix`) was run by the registry's
    boot sweep; `PhoenixKit.Supervisor` now calls it next to `normalize_language_settings/0`.
  - Packages that call `Languages.enabled?/0` or `get_enabled_languages/0` are unaffected. Anything that
    looked the module up as `ModuleRegistry.get_by_key("languages")` now gets `nil`.

- **The new-bucket form asks which storage profile the bucket joins, and offers "None" first.**
  Before, every bucket created in Settings → Media silently joined the Default profile, so it
  was written to by every library that names no profile of its own. With none chosen the bucket is
  only added to the system: it receives and serves nothing until a profile lists it (Storage
  profiles tab). A chosen profile takes it as a primary and the profile's files are placed again.
  `Storage.create_bucket/2` takes `profile:` (`nil`, a site profile's uuid, or `:default`, which is
  what it did and still does when no option is given, so existing callers are unchanged);
  `Profiles.add_bucket/3` is the general form of `add_to_default/1`.

### Fixed

- **Language settings and navigation review fixes.** Locale switching preserves an unrelated host
  segment such as `/nl/products` when Dutch is not enabled; an explicit current locale still strips
  a language that has since been disabled. An empty frontend dropdown no longer renders a globe menu.
  The Languages page's preview controls now update both its generated code and live preview, restoring
  saved languages no longer claims English is the default, and configuration events from an already-open
  page are refused after another admin turns multiple languages off.

- **A language menu offered languages the site does not serve when the Languages module was off.**
  The admin user menu and the frontend `Core.LanguageSwitcher` read `Languages.get_display_languages/0`,
  which returns a dozen hardcoded defaults while the module is off (it feeds the admin Languages page's
  preview), so a host with the module disabled showed ja, es, fr and the rest, each linking to a
  locale route that does not exist. Both now read `Languages.get_enabled_languages/0`, which is empty
  while the module is off, and the continent grouping (`get_enabled_languages_by_continent/0`)
  follows. Two lesser corrections ride along: a language switched off inside an enabled module is no
  longer offered by the frontend switcher, and the admin user menu hides its language section when
  there is only one language, as the dashboard menu already did.
  `get_display_languages/0` keeps its behaviour and now says it is not a list to offer a visitor.

### i18n

- The Multiple languages card and its flash messages in all seven locales; the three Modules-card strings
  that nothing uses any more are gone.
- The new-bucket form's storage profile strings in all seven locales.

## 2.49.1 - 2026-10-03

### Added

- **The Buckets list shows which storage profiles use each bucket.** A "Used by" column names the
  profiles (with the bucket's role and status there, and how many libraries stand behind each) or
  says "Not used"; a user's personal profile is counted, never named. The bucket's edit page
  carries the same notice. (`Profiles.bucket_usage/1`, `Profiles.library_names_using/1`.)

### Changed

- **A bucket a storage profile lists cannot be deleted or disabled.** `Storage.delete_bucket/2`
  and `Storage.update_bucket/3` (turning `enabled` off) return `{:error, {:in_use, usage}}` while
  any profile has a row for the bucket, whatever the row's role or status (a user's own profile
  counts too), and the settings page and the bucket form say which profiles. Free the bucket
  first on the Storage profiles tab, then delete or disable it. Enabling is always allowed, and a
  user's own bucket is unchanged. Deleting an empty bucket no longer takes it out of every profile
  on the way — that could leave a library with nowhere to write. The delete confirmation no
  longer says it removes location records (it has refused a bucket holding files since V204).
- The refusal to delete a storage profile that libraries use names the site libraries in the way
  (a user's library is only counted), and tells the Default apart from a profile in use.

### Removed

- `Profiles.remove_bucket_everywhere/1` (only the bucket delete called it).

### i18n

- The new strings in all seven locales.

## 2.49.0 - 2026-10-03

### Added

- **Each library's storage has a state, and can be checked and paused.** Settings → Media →
  Libraries has a Sync column: **Up to date**, **Syncing** ("N files left"), **Paused**,
  **Waiting** (files are out of date and no run is working on them — the case the Health page's
  global count hid) or **Needs attention** (the last run failed with files left, or the reconciler
  keeps failing on some). **Check now**, **Pause** and **Resume** are offered to those who hold
  `jobs.manage` and `media.manage`, and the column follows the library's run live. "Up to date"
  means the files carry their library's current profile and variant-set revisions; it does not
  prove every object is still on its bucket. The Health page links to the storage runs.
  (`Storage.LibraryState`; `Reconciler.out_of_date_query/1` and `counts_by_library/0` count what is
  out of date apart from what the reconciler may take now.)
- **Settings → Media has a History tab, and every change to the site's storage settings is
  recorded.** Who created, renamed or deleted a bucket, a storage profile, a library, a variant set
  or a size; who added a bucket to a profile, changed its role, order or status, or took it out;
  who moved a library to another profile or variant set or changed its annotated-thumbnail choice;
  who reset the sizes or remade them all — each with the person, the time and what changed from →
  to (`Storage.Audit`, `storage.profile.updated`, `storage.library.profile_changed`, …). The
  entries are permanent (not pruned by the activity retention), name only fields that are not
  secret — never a key — and leave out a user's own library, profile and bucket, which are
  private. The tab lists them with the storage job runs' entries, filters between the two, pages,
  and follows the log live; each row opens its full entry on the Activity page. The context
  functions take `actor_uuid:` in their options (`create_profile/2`, `put_bucket/4`,
  `set_library_profile/3`, `Storage.update_bucket/3`, …); without one an entry says the system did
  it.
- **Each History row can be opened in place** ("Show every field"), so a media manager who may not
  open the Activity page (`media.manage` does not imply `dashboard`) still reads every field that
  changed, not only the first three. Run titles never contain a user's library name: a user's
  library is "a user's library" on the Jobs page, the Libraries tab and in the History.
- `PhoenixKitWeb.Components.Core.ActivityList`: a list of activity entries for any screen that
  shows a slice of the log; the Activity page shares its `summarize_details/1`.
- **The Runs tab warns when a queue is not working**: a run's batch has been available for ten
  minutes and nothing in that queue has run since — observed from Oban's own table, so a web node
  with `queues: false` does not cry wolf for a worker node.
- `Jobs.can_start?/2`, for a screen that offers a button that starts a run.

### Changed

- **The storage reconciler is a job run per library** (`storage.reconcile`) instead of one walk
  over every file. A change to a profile, a variant set or a library's choice still queues
  `Workers.ReconcileJob`, which now starts the runs for the libraries that have files to bring up
  to date (a pass already running begins again at its next batch). Each run shows on Admin → Jobs
  with its progress, can be paused between batches, and keeps a history.
- **The location backfill, the checksum backfill and the library purge are job runs too**
  (`storage.location_backfill`, `storage.checksum_backfill`, `storage.purge_library`). The purge is
  visible but cannot be paused or cancelled: it walks the whole library and cannot be undone. The
  old Oban jobs remain as shims that start the runs, so jobs queued by 2.48.0 or earlier still work.

### Fixed

- Storage configuration changes and their audit entries commit together; failed audit inserts
  roll back the change, and rolled-back changes produce no storage audit announcement. Diffs use
  locked, current rows, so stale forms cannot record incorrect old values or duplicate no-ops.
- Storage audit redacts credentials and query tokens in endpoint/CDN URLs and includes bucket
  access, capacity and CDN changes, alternative size formats, and checks requested for one set.
- Media History identifies the affected resource, includes global storage settings with the
  signed-in actor, refreshes after missed announcements, and handles invalid or removed pages.
  Historical users retain their UUID label; Activity links require dashboard access.
- Object Storage service labels load their setup module before checking its optional label
  callback, so the Integrations list shows the service on its first visit after boot.
- Storage reconcile triggers preserve restart requests for active libraries even when their
  files are temporarily ineligible, and return start failures so the trigger job can retry.
- The stalled-queue warning ignores paused runs and superseded dispatches, and matches the
  current dispatch using each table's configured schema.
- The Libraries tab refreshes derived sync state every 30 seconds while visible, including
  changes that produce no run event. Its counts query reads only the displayed libraries.

### i18n

- The new strings in all seven locales.

## 2.48.0 - 2026-10-03

### Added

- **`PhoenixKit.Email.Layout.render_parts/2`**: the site's email header and footer on their own, for
  a module that builds its own document (#893). Chosen by the same code as the layout (group, then
  shared, then core; the reader's language; a blank file counts as missing), and without `:paths`
  it reads the host's template directories like every email. See the email templates guide.
- **Job runs: long background work an admin can watch and control** (V207, `PhoenixKit.Jobs`). A run
  is a durable record of one piece of work — its state, progress, who started, paused or cancelled
  it, and its history — that Oban executes batch by batch. `Jobs.start/pause/resume/cancel/retry`
  take the signed-in `Scope` and check `jobs.manage` and the kind's own permission against the
  active role; boot, cron and scripts use `Jobs.System.start/3`, and `Jobs.run_inline/3` runs the
  same kind in a script without Oban. A module adds a kind with `use PhoenixKit.Jobs.Kind` and
  `job_kinds/0` (or `config :phoenix_kit, job_kinds: [...]`); the engine owns the rest.
  - Every transition is one transaction: the row is locked, the change written, the next batch's Oban
    job inserted and the Activity entry made together, so a crash cannot leave a run with no job or
    a change with no history. A batch holds a claim on the run; an Oban job carries the generation it
    was made for and an older one does nothing. Pause and cancel while a batch executes are requests
    (`pausing`, `cancelling`) the batch settles at its checkpoint; resume is refused while one drains;
    a trigger that arrives during the last batch starts a fresh pass instead of being lost.
  - A sweeper (`Jobs.SweepWorker`, every five minutes) releases a dead batch's claim, fails a run
    whose Oban job was discarded or cancelled, and rescues a lost dispatch up to three times;
    `Jobs.PruneWorker` deletes finished runs after `job_runs_retention_days` (default 90).
    `mix phoenix_kit.update` adds both to the host's crontab.
- **The Jobs page has a Runs tab** (the default), with state and module filters, progress bars, the
  controls each viewer may use, a drawer of one run with its history, and live updates; Oban's own
  table is the Queue tab. It warns when runs are waiting and the sweeper has not been seen for
  15 minutes. The tab, filters and opened run are in the URL.
- **The capture-date backfill is the first kind** (`storage.capture_date_backfill`, `media.manage`):
  it shows on the Runs tab with its progress and can be paused, resumed and cancelled. The mix task
  runs the same kind inline.

### Fixed

- **A feature module's email text came out in the sender's language, not the recipient's** (#892).
  `RecipientLocale.in_locale/2` now also installs the recipient's base language as the process
  locale for the duration, which is what a module's own Gettext backend reads.
- **Recovery of job runs is decided under the run's row lock.** The sweeper lists candidates; the
  engine (`Engine.recover/4`) reloads each and decides from the run as it is then, so a slow sweep
  can no longer undo a newer dispatch, steal a live claim or charge the rescue budget twice. A
  rescue or an outside failure of a run a batch holds is refused by the state machine.
- **A script's claim (`Jobs.run_inline/3`) is a lease the sweeper respects** (new column
  `claim_owner`, an hour, renewed by `Jobs.heartbeat/1`); a dead script's run is taken back when the
  lease runs out. Inline execution now waits out `{:snooze, s}` and `schedule_in:`.
- **An obsolete Oban delivery stays inert even when its kind has gone**: the worker claims first and
  only then looks the kind up.
- **Job runs work on a named Oban schema**: recovery, `Jobs.get_job_stats/0` and the Jobs page read
  Oban's table through its configured prefix, and check a job is the run's own.
- **The engine refuses to run inside a caller's transaction** (`{:error, :in_transaction}`), so no
  event or `on_finish/2` escapes a rollback; `Jobs.start/4` documents `{:error, :raced}` as "not
  recorded".
- **A script that asks its next batch to wait keeps its run through the wait** (`wake_at`, and the
  script stays the run's owner between batches): the sweeper no longer reads the wait as a lost
  dispatch, and a rescue carries what is left of a delay into its dispatch.
- **A script's wait belongs to the script that asked for it**: `Jobs.run_inline/3` carries an owner
  identity (`owner_token`) between its batches, another invocation is refused while it stands, and
  a rescue keeps a delayed run's due time.
- **Without an Oban instance the sweeper, the stats and the Jobs page no longer guess**: a run that
  never had a dispatch keeps its rescue budget, nothing falls back to the default schema's table, and
  the Queue tab says Oban is not running on that node.
- **The "counts may be approximate" notice follows `interruptions`**, a new counter of batches cut off
  and run again (an Oban retry, a sweeper release, a dead script's takeover); the Mix task prints it.
- The Jobs page's sweeper warning and Runs badge cover all runs, not the filtered page; the open run
  refreshes with the table; the filters use the core select.

### Changed

- **Jobs is no longer a module you switch on: it is always on.** It leaves the Modules page; `jobs` is
  a core section key and `jobs.manage` a sub-permission that is granted to Admin at boot and *not*
  backfilled to existing holders of `jobs`, who keep viewing. `Jobs.enabled?/0`, `enable_system/0`
  and `disable_system/0` remain, deprecated, as `true` and no-ops.
- **The capture-date backfill's worker** starts a run instead of walking the library itself; its old
  job shape still arrives and does the same.

### i18n

- The Jobs page's new strings (the Runs tab, its controls, history and notices) in all seven locales.

## 2.47.0 - 2026-10-03

### Changed

- **The bucket rows of a storage profile, and a library's storage, are saved with a Save button.**
  Changing a row of the Storage profiles tab (role, stores, upload order, serve order, status) saved
  the instant a control changed or a number stopped moving, with no sign that anything had; the
  profile's own name and copy counts saved only on their button or on Enter. Libraries → a
  library's profile, variant set and annotated thumbnails saved on every dropdown change, and a
  different profile or variant set moves and resizes the library's files. Each of these is a form with
  one Save button now: disabled until something changes, then "Unsaved changes", then "Saved" (and the
  usual confirmation at the top). `Core.SaveButton` is the component, opt-in like `date_nav`.
- **Removing a bucket from a profile says what it does.** The "x" is "Remove from profile", and the
  confirmation says the files are copied to the profile's other buckets and then deleted from this
  bucket, that the bucket itself stays, and that the profile stops sending it files.

### Added

- **The Storage profiles tab says when a bucket is idle and offers the count that uses it.** With
  one Primary and a Replica or Backup at one copy, the other bucket holds nothing, so a line under the
  copy counts names it ("Not used at this copy count: …") and a button — "Keep every original on 2
  buckets" — sets the count after a confirmation that says existing files are copied in the
  background. The count is offered only where it is unambiguous (one primary, one copy, a bucket
  waiting); with several primaries a higher count would also put every file on every primary, so the
  line only names the idle buckets. The server applies only the count it would itself recommend.
  `Profiles.copies_advice/1` is the one reading of what a count means for a profile's buckets.
- **Creating a bucket says when the Default now spreads files.** A new bucket joins the Default as a
  primary; when that leaves it keeping fewer copies than it has primaries, the confirmation adds
  "Each original is stored on 1 of the 2 primary buckets, so files are spread across them, not
  mirrored", with where to change it.

### Fixed

- **The line under a profile's copy counts treated every bucket as equal.** With one Primary and one
  Replica at one copy it said files were spread at random across both; in fact the copy goes to the
  primary and the replica holds nothing unless a write to the primary fails. It now says so and, with
  several primaries, counts only them.

### i18n

- The strings the Save buttons, the idle-bucket line and the copy-count button added (9 in all) are
  extracted and translated in de, es, et, fr, it, pl and ru; no entry is fuzzy.


## 2.46.0 - 2026-10-02

### Added

- **A library can choose annotated thumbnails for itself.** Libraries → each library has an
  "Annotated thumbnails" select: site setting, on or off. Baking the annotation shapes into the grid
  thumbnail, regenerating it when annotations change, and showing it in the grid all follow the
  file's library, falling back to the site setting (Media Configuration) when the library has made no
  choice, so nothing changes until one does. Turning it on or off for a library does not bake or drop
  existing thumbnails: a file picks the change up the next time its annotations change, as with the
  site setting. It lives in the library's JSON `settings`, so there is no migration:
  `Libraries.setting/2`, `setting_among/2` and `put_setting/3` read and write a per-library setting
  (the keys are listed in `Libraries` and refused otherwise, a value of the wrong type is refused, and
  only the key changes), and `AnnotationThumbnail.enabled_for?/1`, `enabled_for_file?/1` and
  `enabled_among/1` apply the rule; `AnnotationThumbnail.enabled?/0` is still the site default.

### Changed

- **The Integrations lists say which service an Object Storage connection is.** Every Object
  Storage connection read "Object Storage (S3-compatible)", so a Tigris connection could not be told
  from an Amazon or a Backblaze one. The table (Settings → Integrations and My Integrations) now
  shows the service — Tigris, Cloudflare R2, Backblaze B2, … — as a badge next to the provider, and
  as a "Service" row in the card view. A provider with a `:setup_module` can add its own with an
  optional `label/1` (`Providers.setup_label/2`).
- **The Media Buckets list shows a Type and reads cleanly.** The Provider column is a Type column:
  Local or Cloud, with the service a cloud bucket is on (the one its integration is for — Tigris,
  Cloudflare R2, …) as a badge beside it. Under the bucket's name, the location is in words —
  `fotki-dev-test1 · t3.storage.dev` for a cloud bucket, the path for a local one — instead of
  `tigris:fotki-dev-test1https://t3.storage.dev`.
- **The Storage profiles tab is clearer and lines up.** The bucket rows sit on one grid, so each
  control is under its own heading and the dropdowns have fixed widths. "Pool" is "Upload order"
  (empty reads "Any"), with a tooltip on it and on Role and Serve order; the statuses read "Active",
  "Read-only (no new files)" and "Draining (moving files out)". The copy counts are "Copies of each
  original", "Copies of each size and tile" and "Copies needed to accept an upload", and a line under
  them says what they mean with the buckets the profile has now — two buckets at one copy spread
  files across them rather than mirror them, and a count above the number of buckets is flagged. The
  description no longer promises that every change moves files: renaming a profile or changing the
  copies an upload needs does not.
- **Media Configuration no longer has a second editor for redundancy, sizes and tiles.** "Redundancy
  Copies", "Auto-Generate Variants" and "Deep Zoom Tile Generation" were leftovers from before
  profiles and variant sets: they edited the Default storage profile's copy count and the Default
  variant set's flags, which every library on another profile or set ignored, under names and with
  limits that disagreed with the real editors. Copies are set on the Storage profiles tab, and
  sizes and tiles on the variant set; the tab now says so, with links, and keeps what is genuinely
  site-wide: annotated thumbnails, image editing and the upload size limit. Nothing stored changes,
  and `Storage.set_redundancy_copies/1`, `Storage.set_auto_generate_variants/1` and
  `Storage.set_tile_generation/1` are as they were.

### Fixed

- **A profile's "Used by" count left out the libraries that use it without naming it.** The Default
  said "Used by 0 libraries" while the Media library, which names no profile and so uses the
  Default, said it was on it. The Default's count now includes the libraries with no profile of their own.

### i18n

- The strings the Media Buckets list, the Storage profiles tab, the Configuration tab and the
  per-library annotated thumbnails added (31 in all, one with plural forms) are extracted and
  translated in de, es, et, fr, it, pl and ru; no entry is fuzzy.


## 2.45.0 - 2026-10-02

### Added

- **The Object Storage integration opens on a choice of service and asks only what that service
  needs.** "S3-compatible" is a protocol, not a place: the form (site-wide and personal alike)
  now starts with a Service select — Amazon S3, Cloudflare R2, Backblaze B2, Tigris, Wasabi,
  DigitalOcean Spaces, or Other S3-compatible — and shows that service's own fields:
  a grouped region list for Amazon (from `aws_regions`), a region with suggestions for
  Backblaze, Wasabi and Spaces, the account id and optional jurisdiction for R2 (a pasted
  `<id>.r2.cloudflarestorage.com` is read for you), nothing but the keys for Tigris, and an
  endpoint for anything else. Field labels and help follow the service ("Application Key ID" for
  Backblaze, where in the console to find each key). The endpoint is built for you
  (`s3.<region>.backblazeb2.com`, `<account>.r2.cloudflarestorage.com`, `t3.storage.dev`, …);
  what is stored is still `access_key`, `secret_key`, `region` and `endpoint`, plus `service`,
  `account_id` and `jurisdiction` so an edit shows the choice again. A connection saved before this
  opens on the service its endpoint names, so nothing needs migrating. The logic is
  `PhoenixKit.Integrations.ObjectStorageServices`, reached through the new
  `Providers.setup_fields/2`, `setup_attrs/2`, `setup_changed/3` and `setup_saved/3` and a
  provider's optional `:setup_module`, so any provider can shape its form the same way.
  `setup_field/1` gains `:combo` (free text with suggestions), grouped selects, a `prompt` and a
  field-level `on_change`.
- **The storage bucket form starts with a type, and cloud buckets start from an integration.**
  Settings → Media → Add Storage Bucket asks for a Name (the PhoenixKit bucket's own label — it
  used to read "Bucket Name" and was mistaken for the bucket on the storage service) and a Type:
  Local Filesystem, which asks for the storage path, or Cloud storage, which lists the Object Storage
  integrations by name and service with an "Add a connection" link. Picking one sets the bucket's
  provider (R2, B2, Tigris, otherwise S3), fills the endpoint and region and then asks for the
  bucket's name on that service, labelled for it ("Bucket name on Backblaze B2"). Only Amazon has a
  region to choose; only "Other" has an endpoint to type; the rest come from the integration.
  Moving a bucket to another integration replaces what the first one filled in. The old Storage
  Provider select is gone from new buckets; existing buckets show their service and keep working.

### Changed

- **A new Tigris bucket no longer asks for a region.** The list of Tigris cities was only ever the
  request's signing region — Tigris is one global endpoint (`t3.storage.dev`) and places data by a
  setting of the bucket in its own console — so it read as a placement choice and was not one. New
  Tigris buckets sign with `auto`; existing ones keep the region they have.
- **Settings → Integrations is split into tabs.** "Connections" and "Personal integrations" (which
  services users may connect on their own) are tabs of the page; the encryption key warning stays
  above them, so it is seen whichever one is open.
- **The tab of a settings page is in the URL.** General (`/admin/settings`), Users, Authorization,
  Organization, Website access, Emails Transactional, Integrations, Crawlers, Media and Sitemap kept the
  active tab only in the page's state, so a refresh went back to the first tab and a tab could not be
  linked to or reached with the browser's Back button. Each tab now has its own URL
  (`/admin/settings/users?tab=sessions`); the first tab's URL carries no query and an unknown `?tab=`
  opens it. The tabs patch, so the page is not reloaded and unsaved edits in a hidden tab are kept.
  `PhoenixKitWeb.Live.Settings.UrlTabs` (`active/2`, `patch_links/2`) is the shared helper. The
  `switch_settings_tab` event is gone from these pages; the Media page's "Details" link on the
  missing-tools warning is a link to `?tab=external_libraries` now.

### i18n

- The strings the Object Storage service form and the storage bucket form added (37 in all) are
  extracted and translated in de, es, et, fr, it, pl and ru; no entry is fuzzy.


## 2.44.0 - 2026-10-01

### Added

- **Email files can be written in Markdown, with a shared header, footer and layout groups
  (#887).** A `markdown.md` part feeds both bodies: the HTML (links and a lone-link paragraph
  as accent-coloured buttons, tables, lists) and the text (`label: url`). `{{variable}}` /
  `{{{variable}}}` work as in an `html` part and a link target is checked after substitution —
  only `http(s)` and `mailto:` become links. The layout gains `_header` / `_footer` parts, and a
  group (`layout: "billing"` or the email's `layout.txt`) brings `_layout-billing`,
  `_header-billing`, `_footer-billing`, each falling back to the shared one.
  `Content.resolve_with_sources/5` says where every part came from. Raises the
  `phoenix_kit_templates` floor to 0.2.2.
- **Email branding (#887, #890).** Every part of a file email sees `{{logo_url}}` (the site logo
  as an absolute, permanently signed URL; empty for a private library's logo) and
  `{{accent_color}}`. Settings → Emails Transactional has a Branding tab with the accent colour
  (`email_accent_color`, `#rrggbb`, blank = neutral) and the logo emails carry; core's layout
  draws an accent bar only once a colour is set.
- **Admin email preview (#890).** `/admin/settings/email-sending/preview` lists every email the
  site sends — core's eight and those enabled modules declare through the new
  `c:PhoenixKit.Module.email_templates/0` callback (default `[]`; collected by
  `ModuleRegistry.all_email_templates/0`, `PhoenixKit.Email.Catalog`) — renders the chosen one
  in a chosen language with sample values through the same resolution a send uses (HTML in a
  sandboxed iframe, text, subject), and says for each part whether it came from a database
  template, a host file or the built-in default, and which file overrides it. Gated by
  `settings`.

### Changed

- Core's default email copy lives in `PhoenixKit.Email.CoreTemplates` (one function per email),
  shared by the send and the preview; the text is unchanged.

### Fixed

- **A dialect language preference rendered core's default copy in English (#889).** A recipient
  or web visitor on `es-ES` matched no Gettext catalogue and read English; the locale is now
  chosen by `RecipientLocale.gettext_locale/1` (the locale, its `pt_BR` spelling, then its base
  language), shared by the web and by emails and notifications rendered for a recipient.
- **A bare `{{url}}` on a line of a Markdown email** is documented as text, not a link (write
  `[label]({{url}})`).

### i18n

- The strings the three PRs added (the Email preview page, the Branding tab, the core email
  labels — 69 per locale) were never extracted, so every locale showed them in English. They
  are extracted and translated in de, es, et, fr, it, pl and ru, and the fuzzy carry-overs the
  merge produced were rewritten by hand.

## 2.43.1 - 2026-10-01

### Fixed

- **Uploaded and generated media no longer ship in the Hex package.** `priv/media` is
  excluded even when its files are ignored by Git. The release gate inspects the built
  package and refuses media or generated sitemaps before publication.
- **Restricted Media viewers cannot change another person's visible folder.** Folder
  colour, header and cover events use `folder-uuid`; the ownership guard now checks that
  parameter as well as the other folder identifiers.
- **Wall-clock cache deadlines survive slow loads and a busy cache process.**
  `Cache.remember/4` subtracts loading time from a boundary-based lifetime and skips
  caching a value loaded after its deadline. An explicit `Cache.put/4` expiry is measured
  when called, so waiting in the cache's mailbox cannot extend it.
- **Admin-page generator tests no longer overwrite a concurrently running test's repo
  configuration.** The generator tests run synchronously.

## 2.43.0 - 2026-10-01

### Added

- **Media shows each viewer only what is theirs.** A holder of `media` without the new
  `media.view_all` sees, in a site library, the files they uploaded, the folders they
  created or that hold their files, and those folders' ancestors: in the grid, folders,
  tree, search, counts, trash and orphans, and on the file's own page. An Owner/Admin or a
  holder of `media.view_all` sees everything, as before. Every event that names someone
  else's file or a folder the viewer cannot see is refused, so is changing a folder they did
  not create, and a hand-edited `?file=` link opens only a file of the library shown that the
  viewer may see (it opened any file, of any library, before). A trashed file's URL answers its
  uploader, an Owner/Admin or a `media.view_all` holder; changing another person's file needs
  `media.view_all`. Emptying the trash and clearing orphans work for a restricted viewer on
  their own files only.
- **User libraries join Media's switcher**, grouped "Site" and "Mine" (`/admin/media/my/<id>`).
  A holder of `media` who is not an Owner/Admin is sent there from `/admin/libraries`; that page
  remains for people who hold `storage` without `media` and for the admin's audited list of other
  users' libraries. The profile's Media tab has an "Open" link on every library.
- **Two sub-permissions of `media`:** `media.view_all` (see everyone's files in the site's
  libraries) and `media.manage` (Settings → Media: buckets, sizes, health). They appear under
  Media in the permissions matrix.
- **Which services users may connect on their own is a site setting.** Settings →
  Integrations has a "Personal integrations" card: a checkbox per provider that supports
  personal use, and the personal "add integration" page offers exactly the ticked ones. The
  list used to be fixed in code (Telegram and OpenRouter); until an admin saves a choice those
  two are still what users are offered, so nothing changes on upgrade. A provider opts in with
  `personal_default: true` (offered until the admin chooses), and Object Storage is also
  offered while users may keep a library on their own bucket (`personal_also_while`). The
  page refuses a provider it did not offer, even to a hand-made event.
- **A shared HTML layout for emails built from files and defaults** (`PhoenixKit.Email.Layout`).
  Core's auth emails and the defaults a module passes to `Mailer.send_from_template/4` ship no
  `html` part, so they went out as plain text; they now arrive as HTML — the site's name above
  the body, the name and a link to the site below it, inline styles, no brand colours, no external
  resources, and no words of its own to translate. A text-only message is escaped, split into
  paragraphs and its `http(s)://` addresses linked (a link ends at invisible and bidirectional
  format characters, so it cannot display one address and open another). A host overrides the
  layout with `_layout/html.html` under its `phoenix_kit_templates` root (needs
  `phoenix_kit_templates` 0.2.1; older releases skip the name and core's layout is used). A layout
  without `{{{content}}}` is refused with one warning. `layout: false` opts out; an `html` part
  that is already a whole document, and any database template, are never wrapped. A blank `html`
  or `text` part (an empty override file) is now treated as missing. See `guides/email-templates.md`.

- **Module UI standardisation, core side.**
  - `<.date_nav>` — previous / today / next over a date held in the URL (stateless patch links, optional
    native picker, `DateNav.parse_param/2` clamps to min/max). Not in the global import list; import it.
  - `line_chart hover={:crosshair}` — a snapping crosshair with a server-computed readout (x, value, optional
    `point_note`, the rows active at that x), keyboard (arrows, Home/End, Escape), touch (tap to pin) and a
    polite live region; the native tooltips stay as the no-JS readout.
  - `SearchPicker` draws its list in the top layer (a modal body or overflow ancestor no longer cuts it off),
    closes on blur, picks on touch-up, and takes `close_on_pick`, `row_layout="stacked"` and the input's
    `form`/`maxlength`/`required`/`inputmode`.
  - `table_default` gets a `toolbar_primary` slot, `bulk_actions_toolbar` a `primary` slot, `form_actions`
    `submit_disabled`, `form_section` an `:actions` slot, an optional title, and `page_action` `show_label`.
    `Utils.Reorder` and `sortable_row` take non-UUID keys; modals take heights in `dvh` as well as `vh`.
  - `Utils.Date.short/1` and `short_with_year/1` — localized day-month dates.
- **Settings → Users → Profile Page:** an admin chooses which sections the user settings page shows (custom
  fields, email, start page, annotation reset, password, connected accounts, sessions, notifications, and the
  Google address inside the identity form). What is stored is the list of *hidden* sections, so a section added
  later shows up; a tab whose sections are all hidden is not offered; name and avatar cannot be hidden. The
  toggle is attributed to the admin. It hides the section on the page — it is not an access control.
- **`Storage.store_from_url/2`** — a fetch that cannot reach the server's own network: public addresses only
  (`Utils.PublicAddress`, IPv4 and IPv6, with `config :phoenix_kit, :blocked_ip_ranges` for ranges only your
  network knows), every redirect re-checked, https never downgraded to http, ports 80/443, size and time capped,
  bytes sniffed for the type. `URLSigner.verify_url/2` is the file route's own check for a file URL.
- **`Cache.remember/4`** — get-or-compute with a wall-clock expiry (`until: {:end_of_day, "Europe/Tallinn"}`,
  `:end_of_hour`, `:end_of_minute`); errors are returned, never stored. `Cache.put/4` takes `expires_in:`.
- **`PhoenixKitWeb.Plugs.ProbeBlock`** — answers scanner probes (`/.env`, `wp-login.php`, `*.php`) with a bare
  404; `/.well-known/` always passes; `extra:` / `except:` adjust it.
- **Sitemap:** `config :phoenix_kit, sitemap: [extra_sources: [...]]` adds sources without restating the
  defaults; a route with `metadata: %{sitemap: false}` stays out of the sitemap. The doctor warns when robots.txt
  (a static file or a routed one) has no `Sitemap:` line, and counts image sizes made by an older pipeline.
- **Host hooks:** `config :phoenix_kit, host_live_view_locale: :leave` keeps a host LiveView's own locale;
  `host_anonymous_scope: {Mod, :fun, args}` gives the host layout its own scope when nobody is signed in
  (display only). `hidden_admin_tabs` now also covers host, legacy and runtime-registered admin tabs.

### Fixed

- **`PhoenixKit.System.Dependencies` compiles on OTP 28.** The external-tools list held compiled
  `~r` sigils in a module attribute, which OTP 28 cannot escape into a function body; it is built
  in a function now.
- **A file that merely starts with the letters `BM` is no longer an image.** A CSV or note beginning
  "BMI,weight…" was sniffed as a BMP and stored as `image/bmp`; a BMP must also carry a valid file header.
- **A grayscale image is no longer treated as see-through.** `gray` contains the letter the alpha check
  looked for, so black-and-white photos were written as PNG instead of JPEG.
- **An animated GIF or WebP resized to a still format makes its file.** ImageMagick wrote one file per
  frame and never the one asked for, so the size failed on every retry; frame 0 is used unless the target is
  itself a GIF or WebP.
- **A download whose response ends with trailers is kept.** The trailers re-opened the temporary file and
  orphaned the downloaded one (`Storage.store_from_url/2`).
- **`Cache.remember/4` measures its boundary from before the load.** A load straddling midnight kept
  yesterday's value for a day more; `end_of_minute`/`end_of_hour` are also right across the hour the clocks go back.
- **`host_anonymous_scope` no longer takes the login pages down.** The host's function runs only when the
  layout has no scope yet, and one that raises leaves the scope absent and logs.
- **The hidden-profile-sections read fails open on a dead pool too** (it caught raises, not exits).
- **The profile's tabs stay on the personal integration "add" and edit pages.** They
  disappeared after "Add integration", so the page no longer said where you were.
- **The Multiple Sessions setting reads "Enable multiple sessions"** (it said "multi-account
  switcher in the header"; the switcher is in the user menu).

- **Image sizes keep transparency and are never enlarged.** A see-through image gets a PNG (or
  `variant_alpha_format`) size instead of a black-backed JPEG, and a size larger than its original is the
  original's size. Sizes made earlier keep working; `VariantSets.remake_all/0` remakes them (manual — it
  queues every size of every file — and every spec hash changed, so an ordinary revision bump of a size set
  also makes that set's files stale).
- **ImageMagick is pinned to the sniffed format and limited on every call.** A file is decoded only by the
  coder its bytes name, never one chosen from its file name; bytes nothing recognises under an `image/*` claim
  are stored as `application/octet-stream`.
- **The doctor no longer leaves a pooled connection with an empty `search_path`.** Behind PgBouncer in
  transaction mode its session-level `SET`/`RESET` landed on different backends, and a host's pages then failed
  with "relation does not exist" until the pool was reset; the setting is now transaction-local.
  `PostgresPreflight` no longer calls a PgBouncer login rejection "unreachable".
- **`table_default` keeps its toolbar on an empty plain table**, `gen.admin.page` stops rewriting the host's tab
  list and pointing gettext at the kit, `PublicAddress` no longer treats reserved IPv6 space as public, the
  `SearchPicker` list no longer sticks on "Searching…" when focus is elsewhere, and phone form fields no longer
  zoom iOS (including kit pages inside a host layout).
- **Core compiles on Elixir 1.18 with OTP 28.**

### Changed

- **`phoenix_kit_templates` floor is `~> 0.2.1`.** Core's email layout looks up the host's `_layout`
  override, which 0.2.0 skips.
- **The storage administration screens (Settings → Media: buckets, sizes, profiles, health) need
  `media.manage`, no longer just `media`.** So giving an end user Media does not hand them the
  bucket form.

### Upgrading

- Every role that holds `media` when this boots is granted `media.view_all` and `media.manage`
  once (and Admin gets them with the other new keys), so **nothing changes for existing roles**.
  A role created afterwards gets neither by default: a holder of `media` alone sees only their own
  files. Revoke `media.view_all` from a role to make it so; it is not given back.
- The media pickers (`MediaSelectorModal` and the featured-image picker) are not filtered by viewer.

---

Older releases are archived by quarter in
[`dev_docs/changelogs/`](https://github.com/BeamLabEU/phoenix_kit/tree/main/dev_docs/changelogs):
[2026 Q3](https://github.com/BeamLabEU/phoenix_kit/blob/main/dev_docs/changelogs/2026-Q3.md) ·
[2026 Q2](https://github.com/BeamLabEU/phoenix_kit/blob/main/dev_docs/changelogs/2026-Q2.md) ·
[2026 Q1](https://github.com/BeamLabEU/phoenix_kit/blob/main/dev_docs/changelogs/2026-Q1.md) ·
[2025](https://github.com/BeamLabEU/phoenix_kit/blob/main/dev_docs/changelogs/2025.md)
