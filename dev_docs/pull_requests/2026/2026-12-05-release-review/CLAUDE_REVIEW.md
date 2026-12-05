# Release review for 3.11.0 (Claude review)

**Range:** `v3.10.0..d02811cb3` (3.10.0 was published 2026-11-28) · **Reviewed:** 2026-12-05

## What the range holds

Merged PRs #1072, #1073, #1075–#1091, all with a Claude review in their own directory and the
follow-ups on `main`. Three first-parent commits had no review:

| Commit | What |
|---|---|
| `76dd86733` | Per-locale cache of `Integrations.Providers`; live refresh of the bucket totals (Media settings, Buckets tab) and of a bucket's page |
| `9391d85d8` | Settings overview (`/admin/settings`) with search, the ▾ section switcher in the header, General moved to `/admin/settings/general` |
| `d02811cb3` | `mix.lock`: vix 0.44.0 → 0.44.1 |

## Verdict

Sound, with one bug, brought in by the lock upgrades rather than by code, and fixed here (Ecto
3.15 and the OAuth key name, below). No bug in the two unreviewed code commits; one nitpick left
on record. The release needed its CHANGELOG (the `Unreleased` section held only the Settings
overview) and has one release-order step for `phoenix_kit_emails`, both below.

## BUG - MEDIUM — Ecto 3.15 refused an OAuth connection whose client name has combining marks (fixed)

- **Cause.** The "Lib upgrades" commits moved Ecto 3.14.3 → 3.15.0, whose `validate_length/3`
  counts code points by default instead of graphemes. `Keys.key_changeset/2` validates the name at
  100 with no `count:`; `Clients.cut_name/2` cuts an OAuth client's name to 100 graphemes and 160
  code points (the column), by design.
- **Scenario.** An OAuth client named in a script with combining marks (80 graphemes, 160 code
  points): `Grants.create/4` answered `{:error, changeset}` at the code exchange instead of making
  the grant's key. Two tests caught it (`keys_oauth_test.exs:78`, `grants_test.exs:140`).
- **Fix.** `validate_length(:name, max: 100, count: :graphemes)`, the same on Ecto 3.14 and 3.15,
  since a host may resolve either under `~> 3.10`.
- **The other 62 `validate_length` calls** pass no `count:` and now count code points under Ecto
  3.15: stricter for text with combining marks, and the same count Postgres applies to
  `varchar(n)`. None of them is documented or tested as counting graphemes, so they are left.

## `76dd86733` — Providers cache and bucket refresh

- **Providers per locale.** The cache key is `{kit locale, global locale}`, because a provider a
  module contributes is translated by that module's backend. The map grows by one entry per
  language pair; `clear_cache/0` erases both keys, as before.
- **Bucket page.** One read of the contents at a time: `:idle → :scheduled → :loading`, progress
  during a load sets `refresh_dirty?` and is read once the load returns, so the page ends on the
  final numbers. `start_async(:contents)` from the Refresh button while a read is in flight
  replaces it (the later task wins), so `finish_refresh/1` still runs once. `handle_params`
  cancels the timer and starts in `:loading` only when connected, which matches `start_async`
  starting only on a connected socket. A deleted bucket stops the loop
  (`handle_info(:refresh_contents, %{assigns: %{bucket: nil}})`).
- **Buckets tab.** Totals are re-read at most once per 5 s while storage jobs report, every 30 s
  on the existing library-sync tick, and at once on coming back to the tab; `reload_settings_data`
  cancels a pending timer.

### NITPICK — a `clear_cache/0` racing a first build can bring back the old lists

`cached/2` reads the map again after building, then writes it back with its own entry. A
`clear_cache/0` (module registered or unregistered) that lands between that read and the write
restores the other languages' pre-clear lists until the next clear. The window is a few
microseconds on a module change, which happens at boot and on a rescan. Left: closing it needs a
lock or a generation counter for an event this rare.

## `9391d85d8` — Settings overview

- **Gate.** `Live.Settings.Overview` is named in `Auth` (both the mount check and
  `admin_view_permission_check`) and passes on `AdminTabs.settings_visible?/1`, the rule that shows
  the menu entry; each section keeps its own key. Removing `settings_landing_redirect` is safe:
  a visitor refused General now lands on `deny_admin_access`, whose fallback list sends them to
  `/admin/settings` only when they hold `settings`.
- **Old links.** `/admin/settings?tab=<id>` is sent to `/admin/settings/general?tab=<id>` when
  `<id>` matches `[a-z_]{1,40}` (all five General tab ids do), else to General's first tab.
  `SecurityGate` and `NotificationMessages` still redirect a refused visitor to
  `/admin/settings`, which is now the overview: right for them, since they hold some settings key.
- **What a module writes is read defensively.** `Sections` skips a malformed group or item, a
  non-map `metadata`, an external tab; `module_descriptions/0` takes only binary keys and
  descriptions. The search folds case, accents and punctuation, needs every word, and needs one
  word in the candidate itself, so a section's name does not list its whole page.
- **Cost of the header ▾.** `with_switcher/1` checks `page_section_path` first, so only settings
  pages pay for `Registry.get_admin_tabs/1` and the module-registry reads, which are
  `persistent_term` reads plus plain function calls.
- **Translations.** The module tabs' metadata strings (Crawlers, Sitemap) are existing msgids of
  `PhoenixKitWeb.Gettext`; `settings_catalog_test.exs` guards the core catalog.

## Verification

- `mix precommit`: exit 0.
- Full `mix test` on a scratch database built from the chain: 18,688 tests, 1 excluded
  (`:requires_createrole`), 5 failures: the two above, plus three load timeouts
  (`oban_config_test.exs:270` waiting on the code server, and two `query_canceled` setups in
  integration-form tests). After the fix the five files pass: 124 tests, 0 failures.

## Release preparation (this commit)

- `@version` 3.11.0, CHANGELOG entry written against it from the PR descriptions and review
  follow-ups. No migration (V238 is still the latest), same quarter, no archive move.
- **Removed public component.** `<.aws_region_select>` went with #1089. Nothing in the workspace
  uses it outside vendored copies of core; listed under "Removed".
- **Release order (from the #1088 review, finding 5).** BeamLabEU/phoenix_kit_emails#64 is merged
  but unpublished (Hex has 0.10.1). It reaches core's `AWS.Request` by feature detection, so it can
  ship first. Publish it before, or together with, this release: core now lets an SES connection
  be saved in regions where ExAws has no SQS endpoint, and the released poller raises there.

  **Done:** `phoenix_kit_emails` 0.10.2 was published on 2026-12-05 with #64. It requires core
  `>= 3.10.0 and < 4.0.0` and reaches `PhoenixKit.AWS.Request` by feature detection
  (`Code.ensure_loaded?` + `function_exported?(…, :config, 2)`), falling back to
  `ExAws.request/2` on 3.10.0. The core functions it calls (`config/2`, `configured_region/2`,
  `PhoenixKit.AWS.Region.valid?/1`) are public in 3.11.0, and all five call sites are SQS
  operations, a service `config/2` accepts. The CHANGELOG's upgrade note names 0.10.2.
