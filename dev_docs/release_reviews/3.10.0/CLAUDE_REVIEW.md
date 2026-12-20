# Review of everything since 3.7.0 (3.8.0, 3.9.0 and unreleased main)

Range: `v3.7.0..71960d336`, 278 commits (259 non-merge), ~74k lines added. That covers the 3.8.0
and 3.9.0 Hex releases (published on 2026-11-24 by an agent, without the maintainer's go-ahead)
and the unreleased work on main: PRs #1062–#1069 and the direct commits (first Owner, CSP, file
access guards, watermarks V237, per-key API limits V238, patch ledger, I18n/HostLocale,
photo gallery, upload editor, form drafts, Activity diffs, streaming sitemaps).

Reviewed in six areas: handoff and language menus; install/update tooling; CSP and the JS
bundles; storage and media; users, API limits, mentions and person cards; I18n, sitemap, crawlers
and the module registry. Each finding was checked against the current code before it was fixed.
Earlier per-PR reviews (`1054-*` … `1069-*`, `2026-11-23-recent-merges`,
`2026-11-25-csp-inline-code`) were read first; their claimed fixes were re-verified and hold.

Baseline before the fixes: `mix precommit` green; `mix test` on a scratch database:
99 doctests, 17591 tests, 0 failures, 34 skipped.

## The 3.8.0 and 3.9.0 releases

No finding warrants retiring either version: nothing found is an account takeover or a data
leak reachable without a stolen session. Shipped in them and fixed here:

- **BUG - MEDIUM (3.8.0, #1060).** Choosing a language with a domain of its own on a kit page
  (admin, sign-in, dashboard) handed the visitor to that domain with no locale segment, and the
  kit takes the language from the URL only: the page opened in the primary language. Kit pages now
  keep the target language's segment (`Routes.kit_path?/1` decides); host pages still go without
  one, and are no longer moved under the kit's prefix. `account_menu.ex` `handoff_destination/4`.
- **BUG - MEDIUM (pre-3.7.0, kept by #1060).** `Routes.locale_switch_path/3` returned
  `//evil.com` for `/de//evil.com` on a root-mounted kit with a prefixless primary; the account
  menu rendered it as a link (off-site in one click). The remainder's leading `[/\\]+` collapses to
  one `/` (`single_root/1`, also `domain_page_path/2`), and `language_url/3` keeps only a
  `Routes.local_path?/1` result.
- **BUG - MEDIUM (3.8.0, #1058, narrow race).** The redeem read the source session before
  `log_in_user/4` wrote the new token, unserialized with `Sessions.Revocation`: a revocation
  committing in between left the new session alive for the rest of the 60 days. New
  `Handoff.keep_handed_session/2` re-reads the source (`FOR KEY SHARE`) after the insert and
  deletes the new token through `Revocation`; the controller then fails from the conn before the
  sign-in. The guide now names the window that remains (a revocation whose scan began before the
  insert and has not yet locked the source row).
- **IMPROVEMENT - MEDIUM (3.8.0, docs).** A handed-over session is independent of its source; the
  guide now says so (log out or revoke on one domain leaves the other signed in).
- The 3.9.0 CHANGELOG does not mention the `ex_aws` 2.8.1 bump the v3.9.0 tag points at
  (`a60cb6428`, after the release commit). A library's lock file does not ship, so it changed
  nothing for hosts; left as is.

Still open, for a decision: entries built from a page's own `language_urls` still drop the locale
segment under the kit's prefix (`Routes.domain_page_path/2`), and
`test/integration/languages/menu_language_urls_test.exs` pins that on purpose (#1061). It is the
same symptom as the first bug for a kit-prefixed page that takes its language from the URL; a
one-line change in `account_menu.ex` `destination/3` if wanted.

## Unreleased work

### Users, first Owner, person cards

- **BUG - MEDIUM.** The first-Owner "laptop" proof could be forged: with `trusted_proxies` unset
  every private peer is a proxy, so a dev server in Docker or on a LAN given
  `X-Forwarded-For: 127.0.0.1` plus `Host: localhost` made its first registrant the Owner
  without the setup token (OAuth always, LiveView doors when `:x_headers` is passed). Now the TCP
  peer and every forwarded address must be loopback (`Setup.local_peer/2`).
- **BUG - MEDIUM.** The same proof no longer worked at all on the LiveView doors after
  `cf4ab7957`: a direct loopback socket reads as an unknown address. Fixed by the same reading of
  `:peer_data`; documented that the laptop case needs `:peer_data` in the endpoint's
  `connect_info` (the setup link works without it). `claim_from_socket/3` and `claim_from_conn/3`
  take `opts` (tests).
- **BUG - MEDIUM.** `create_owner --password` on an existing account changed the password with
  a bare `repo.update`, past `password_update_multi/2`: sessions, Telegram links and (with
  `api_pw_change_revokes`) personal keys and OAuth grants survived, now on an Owner. The password
  is validated in the grant transaction and set through `Auth.reset_user_password/2` after it.
- **NITPICK.** `create_owner` promoted a service user or a managed organization (neither can sign
  in, yet it silenced the setup announcement): refused with `:service_user` /
  `:managed_organization`.
- **BUG - MEDIUM.** The person card showed a Gravatar (an MD5 of the email) to viewers it hides
  the email from. `<.user_avatar gravatar={false}>` is new and the card passes it.
- NITPICKS: `Roles` doc still said `:deny` yields to `:open`; the boot message now says the setup
  link needs registration switched on.
- **Not changed, for a decision:** the person card answers for any active, non-service account by
  uuid (name, username, picture) to anyone in the admin area, not only for the people a mention
  can name. Restricting it to `Mentions.Users`' pingable rule would make chips in other lists open
  a 404. Also pre-existing: `Mentions.Users.search/2` does not check who is searching.

### Install and update tooling

- **BUG - MEDIUM.** Re-running `mix phoenix_kit.install` on an existing install wrote the
  new-install defaults (`trusted_proxies: []` on Enter — every visitor in one rate-limit bucket
  behind nginx — `project_title`, `hide_disabled_routes: true`). New
  `PhoenixKit.Install.FreshInstall` decides once (migration files in every migrations dir, then
  the database's own answer); the steps run on a new install only, an explicit
  `--trusted-proxy` still applies.
- **IMPROVEMENT - MEDIUM.** `EncryptionKeyConfig` decided "new" from one directory's file names;
  a squashed host would get a fresh key that orphans stored credentials. Uses `FreshInstall`.
- **BUG - MEDIUM.** `--migrate-only` / `--no-start` wrote the core step-up to a hardcoded
  `priv/repo/migrations` while migrating the repo's own priv dir, and printed success without
  re-reading the version. Files go to `module_migrations_dir()`, `verify_core_migrated/2` raises
  on a database still behind.
- **IMPROVEMENT - MEDIUM.** `mix phoenix_kit.create_owner` ran `app.start` (the host's queues and
  pollers beside a live node); it uses `Console.Boot.start!/0`.
- NITPICKS: the proxy question ignored `--yes`; a regenerated Oban block ignored the inline
  `phoenix_kit:skip oban_queues:<q>` marker.
- Left: `phoenix_kit.gen.migration` and `MigrationStrategy` still look only at
  `priv/repo/migrations`; the full update path does not re-read the version after migrating.

### Storage and media

- **IMPROVEMENT - HIGH (docs).** The file access guard contract told authors to answer `:allow`
  to staff for a file denied to others; `:allow` carries public (even `immutable`) cache headers,
  so a CDN would serve the staff response to everyone. Rewritten in `AccessGuard`, the
  `file_access_guard/2` callback doc and the README: a file denied to anyone is `:private` to
  everyone let through. Tests pin `private, no-store` on `/file` and tiles.
- **IMPROVEMENT - MEDIUM.** `/file/...` asked the guard before checking the URL token (free guard
  calls for strangers; 404 vs 401 revealed guarded uuids). Token first now, as tiles did.
- **IMPROVEMENT - MEDIUM.** The kit's image components handed out the clean original of a
  watermarked file (srcset, the gallery's `src`/download). New `Watermark.public_renditions/2`
  and `VariantSets.watermarks_for_files/1` (one batch query) filter
  `list_image_set_variants_for_files/1`; the gallery prefers the widest watermarked size. URLs to
  the original built elsewhere still give the clean picture (documented).
- Tests added for the manifest/tile/unedited/info paths under `:deny`/`:private`, wrong tokens and
  a guard that exits.

### CSP and JavaScript

- **BUG - MEDIUM.** `FormDraft` wrote a password revealed through `password_toggle`
  (`type="text"` until submit) to `localStorage` for seven days. Every password `<.input>`
  carries `data-draft-skip`, and the hook also skips `autocomplete` password/OTP fields and a
  field a `[data-pk-password-toggle]` controls.
- The CSP work itself holds: nonces per connection and dropped at `before_send`, nested views,
  no inline handlers left, every top-level bundle section guarded against a double load.

### I18n, sitemap, crawlers

- **BUG - MEDIUM.** A sitemap group's cleanup deleted a sibling group's file of its numbered
  shape (`news` / `news-2`), which the index then listed as a 404 on every run. The sibling
  groups' files are protected.
- **IMPROVEMENT - HIGH.** `PhoenixKit.I18n` read `site_url` from the database once per link
  (N+1 per page through `<.hreflang_tags>`). It reads `Routes.cached_base_url/0`, now public.
- **IMPROVEMENT - MEDIUM.** The `llms_txt_sections` callback could outlive a dead request
  process, and a failing callback was asked again on every request. The callback ends itself
  after its deadline (`:timer.kill_after/1`), and a failure is backed off for 30 s (or the TTL).
- **IMPROVEMENT - MEDIUM.** `<.hreflang_tags>` / `<.language_switcher_items>` with `strategy:`
  and no page linked every language to its home page; they raise `ArgumentError` now.

### CHANGELOG

The `## Unreleased` section described only the CSP and username work: PRs #1062–#1069 and the
direct commits since 3.9.0 were missing. It now covers them, with an upgrade note (V237, V238,
the first Owner, `.phoenix_kit.exs`, the sibling floors), and the fixes above.
