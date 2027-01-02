# External Module Development

Everything about writing a standalone `phoenix_kit_*` module package:
discovery, assets, routes. The two landmines (the `extra_applications`
requirement and the inline-hook ban) are also kept in the root `AGENTS.md`.

## Auto-Discovery

Standalone module packages **must** include `:phoenix_kit` in `extra_applications`:

```elixir
def application, do: [extra_applications: [:logger, :phoenix_kit]]
```

Without this, `PhoenixKit.ModuleDiscovery` won't find it and routes 404. Template: `phoenix_kit_hello_world`.

## Tailwind CSS for External Modules

Modules with UI implement `css_sources/0`:

```elixir
@impl PhoenixKit.Module
def css_sources, do: [:phoenix_kit_my_module]
```

Discovery is automatic at compile time via the `:phoenix_kit_css_sources` compiler — generates `assets/css/_phoenix_kit_sources.css`. Parent setup (one-time, by `mix phoenix_kit.install`): add the compiler to `compilers:` in `mix.exs` (before `:phoenix_live_view`) and `@import "./_phoenix_kit_sources.css";` in `app.css`. After setup, adding/removing modules is zero-config. The same generated file redefines Tailwind's `hover` variant to `@media (any-hover: hover)` for the host's whole stylesheet, so `hover:` styles work on an iPad with a trackpad or a mouse (`config :phoenix_kit, css_hover_variant: false` in `config.exs` keeps Tailwind's own); a module needs no `[&:hover]` workaround.

## JavaScript Hooks for External Modules

PhoenixKit ships hooks (RowMenu, TableCardView, SortableGrid, etc.) in `priv/static/assets/phoenix_kit.js`, exposed as `window.PhoenixKitHooks`. (The code of the admin and user-dashboard ones is in `phoenix_kit_admin.js`, fetched on the first mount of any of them, with a stub of the same name here; see `guides/public-and-admin-javascript.md`. A module's own admin-only hooks go there too: `scope: :admin` in `js_sources/0`.) Parent spreads into LiveSocket:

```javascript
hooks: { ...window.PhoenixKitHooks, ...colocatedHooks }
```

**Parent setup (by `mix phoenix_kit.install`):** copy `phoenix_kit.js` to `priv/static/assets/vendor/`, add `<script src={~p"/assets/vendor/phoenix_kit.js"}></script>` **before** `app.js` in root layout. `mix phoenix_kit.update` refreshes it.

**External modules ship their own hooks as a prebuilt bundle declared by `js_sources/0`** (`%{app:, file:, global:}`). The `:phoenix_kit_js_sources` compiler concatenates every declared bundle into `priv/static/assets/vendor/phoenix_kit_modules.js` and folds each `window.<Global>` into `window.PhoenixKitHooks`, so the host needs one `<script>` tag and no per-module `app.js` edits. Namespace hook names (`PhoenixKitCommentsAudioRecorder`, not `AudioRecorder`): the fold is last-write-wins across every bundle and core's own hooks. **Never register a hook from an inline `<script>` in a template** — morphdom does not execute inserted script tags, so an inline hook works on a hard load and silently vanishes on `live_redirect`. Reference: `phoenix_kit_comments`. **A bundle only admin pages mount** can stay out of that file (which every page loads): add `scope: :admin, hooks: ["Name", …]` to the entry and it rides in the lazily loaded admin bundle behind stubs registered under those names — see `PhoenixKit.Module` (`js_sources/0`) and `guides/public-and-admin-javascript.md`. Entries without `scope:` are unchanged.

Templates in module packages use the same Layout Wrapper as core — see
`dev_docs/guides/2026-09-11-core-components.md` → "Layout Wrapper".

## Content-Security-Policy in a module

A host may send `script-src 'self' 'nonce-…'` (core: `guides/content-security-policy.md`,
`PhoenixKitWeb.CSP`). A module has to work under it **and** on a core older than the one that
introduced the nonce, so it never raises its core floor for this:

- **Inline `<script>` / `<style>`** take `nonce={MyModule.Web.CSP.nonce(:style)}` from a small
  helper of the module's own that reaches `PhoenixKitWeb.CSP.nonce/1` through `apply/3` behind
  `Code.ensure_loaded?/1` + `function_exported?/3` and answers `nil` otherwise (`nonce={nil}`
  renders no attribute). A direct call does not pass dialyzer on the older core. The model is
  `phoenix_kit_hello_world` (`lib/phoenix_kit_hello_world/web/csp.ex`).
- **No inline event handlers.** In order: a `phx-` binding (`phx-submit={%JS{}}` replaces
  `onsubmit="return false"`; an empty `phx-click={%JS{}}` on a wrapper keeps a click from the
  row's own `phx-click`, where `event.stopPropagation()` also hid it from LiveView); else a
  delegated listener in the module's own bundle (`js_sources/0`) on an attribute of the
  module's own (`data-pkb-print`, not `data-pk-*`: core's listeners are absent from an older
  core). `phoenix_kit_sync` is the small reference.
- **A `<style>` the bundle creates** is stamped before insertion:
  `window.PhoenixKitInternals && PhoenixKitInternals.adoptStyle && PhoenixKitInternals.adoptStyle(el)`.
- **A view embedded with `live_render/3` on bare `Phoenix.LiveView`** restores the nonce with
  the helper's own `on_mount` (feature-detected the same way).
- **Never in a cached body, never in an e-mail body.**
- Each module has `test/**/csp_inline_tags_test.exs`, a copy of core's lint; a new module
  copies hello_world's.

## Route Discovery

Routes auto-discovered at compile time via `ModuleDiscovery` beam scanning. The host router auto-recompiles when module deps change — `phoenix_kit_routes()` injects `__mix_recompile__?/0` with a hash of the discovered set.

**Two patterns:**
1. **Single page** — set `live_view: {Module.Web.IndexLive, :index}` on a tab in `admin_tabs/0` or `settings_tabs/0`. Route auto-generated; dynamic segments (`"hello-world/:id/edit"`) are spliced verbatim, and hidden CRUD pages are tabs with `visible: false`. Tab-only modules: calendar, comments, dashboards, db, locations, posts, staff, user_connections.
2. **Multi-page** — implement `route_module/0` returning a module with `admin_routes/0` and `admin_locale_routes/0` (admin LiveViews, both variants with distinct `:as`), plus `generate/1` / `public_routes/1` for controllers, forwards and public pages. Route-module-only: ai, entities, publishing, newsletters. Most other modules mix the two (tabs for the admin pages, a route module for public/controller routes); never put `live_view:` on a tab AND declare the same path in the route module.

**Settings tabs and the Settings overview** — a tab from `settings_tabs/0` is a section of Settings: it is in the sidebar, on the overview at `/admin/settings`, in the ▾ of every settings page's header, and found by the overview's search by its label. Nothing more is needed, and the section is described by the `description` of the module's `permission_metadata/0`. To be found by what the page *changes*, say it in the tab's `metadata` (plain data, so it compiles on any core; an older core ignores it):

```elixir
Tab.new!(
  id: :admin_settings_bookings, label: "Bookings", path: "bookings",
  parent: :admin_settings, permission: "bookings", gettext_backend: MyModule.Gettext,
  metadata: %{
    description: "Opening hours, slots and reminders",   # one sentence on the overview
    keywords: "calendar appointments",                   # matched, never shown, not translated
    search: [
      %{label: "Opening hours", tab: "hours", items: ["Time zone", "Closed days"]},
      %{label: "Reminders", path: "bookings/reminders", keywords: "sms email"}
    ]
  }
)
```

A group is usually a tab of the page: `tab:` is the id the page reads from `?tab=`, `path:` a page of its own (relative to `/admin/settings`, like the tab's path), neither opens the section. Labels, items and the description are msgids of the tab's `gettext_backend`; use the strings the page already shows, so they are translated already. Reference: `PhoenixKit.Dashboard.SettingsCatalog`. Give the settings page `page_section: "Settings"` with `page_section_path: Routes.path("/admin/settings")`, and on a page under it the section as the first crumb, so the header's ▾ lands on the section's name. `general` is core's own path under Settings.

**Sign-in methods** — `sign_in_methods/0` returns maps (`id`, `label`, `icon`, `path`, `pages`, `visible`, `priority`; reference: `PhoenixKit.SignInMethod`) that add a button to the log-in and registration pages, after the built-in ways in, while the module is enabled. The button is a plain link to a controller of the module. Everything that decides who gets in is that controller's: `enabled?/0`, the rate limit, `return_to` kept in the session, `log_in_user/4`, and for a sign-up `first_owner: Setup.claim_from_conn(conn)` with `site_wide: true` (the list: `PhoenixKit.SignInMethod`, "What the module's controller must do").

**Sign-in providers** — `sign_in_providers/0` declares Google, GitHub or Facebook sign-in (reference: `PhoenixKit.SignInProvider`). Unlike a sign-in method, PhoenixKit runs the whole sign-in: the routes `/users/auth/:provider`, the session, the switches, the keys, the accounts and the links. The module gives a `PhoenixKit.SignInProvider.Handler` that only sends the browser to the provider and reads its answer, plus a name, a logo, the field labels and the setup steps. PhoenixKit does not read `sign_in_methods/0` of a module that has this callback.

**Ways in that the module holds** — a module that keeps anything of its own that signs a person in (an identity bound by its sign-in method, a device token, a card) implements `sign_in_credentials(user_uuid, :count | :end)`, answering a non-negative integer (`:end` ends them all and answers how many). Core calls `:end` then `:count` when it ends every way into an account (`Auth.confirm_user_from_external_proof/2` on an unconfirmed account or with `reset_credentials: true`), and `:count` after a mailed password reset. It asks **every registered module, enabled or not**, so the callback works while the module is off and answers `0` when its tables are not there. Each call runs in a task with its own database connection and a 2000 ms deadline, and core counts once more after the commit. A raise, a missed deadline or another answer is logged and costs the account the `exclusive` mark of its email proof (`guides/email-proof.md`), never the sign-in. Without the callback the mark is false while the module's credential still works. A module that must also compile against an older core defines it without `@impl`.

**Offering sign-in on a page of your own** — a module page that needs a signed-in visitor (a checkout, say) calls `PhoenixKit.SignInOptions.for_page(:login, socket: socket)` in `mount/3` and draws `<PhoenixKitWeb.Components.SignInOptions.sign_in_options options={@sign_in_options} return_to={…} />`. That is exactly the list on the log-in page: passkey, magic link, QR code, the OAuth providers and every enabled module's `sign_in_methods/0` entry, each link carrying a local `return_to`; a method added later, by core or a module, appears with no change on your page. Passkey completes inside the component (one-time token, `PasskeyLoginComplete`, `log_in_user/3`), so the page defines no `handle_event`. Needs a core release that has `PhoenixKit.SignInOptions` (feature-detect with `Code.ensure_loaded?(PhoenixKit.SignInOptions)` if your floor is lower). Full contract: `guides/sign-in-on-your-own-page.md`.

**Profile settings tabs** — `profile_settings_tabs/0` returns maps (`id`, `label`, `icon`, `after`, `permission`, `visible`, `live_view`; reference: `PhoenixKit.ProfileSettingsTab`) that add a tab to `/profile/settings/<id>`. With `live_view:` core routes the page in its authenticated session, both URL shapes, before its own `/profile/settings/:tab`; the page renders `ProfileSettingsTabs.profile_tabs/1` with `active` set to its id. The route exists while the module is disabled, so the page checks `enabled?/0` itself. A host declares the same maps in `config :phoenix_kit, :profile_settings_tabs`.

Only one `live_view:` per path (core deduplicates, first wins — avoid). Fallback for failed auto-discovery:

```elixir
config :phoenix_kit, route_modules: [PhoenixKitEntities.Routes]
```

## Session revocation in host transactions and tests

Delete session tokens through `PhoenixKit.Users.Sessions.Revocation`, including
inside a host's own `Repo.transaction/2`. Disconnects wait for the actual database
commit; a rollback preserves the sockets. The observer stops after 30 consecutive
failed database checks and logs the batch size without tokens. A reachable,
still-open transaction does not consume that failure budget. If retries are
exhausted, token validation still refuses a committed deletion, but existing
sockets may remain connected until their next authorization check or reconnect.

An SQL sandbox's outer transaction never commits: it rolls back at test cleanup.
A revoke inside a host-owned transaction therefore does not produce a disconnect
in an ordinary sandbox test. To assert commit/disconnect behavior, use real
connections (for example, a synchronous test with sandbox `:auto` mode), clean up
the committed fixtures, and restore the sandbox mode afterward. Core's own
transaction wrapper can otherwise be tested with the normal sandbox.

## A module's own migration chain

A coordinator (`migration_module/0`) reads and writes its version marker, validates the prefix and guards an `ADD CONSTRAINT` through `PhoenixKit.Migrations.ModuleChain`, not a private copy. Its reader raises when the catalog cannot be read and never answers `0` for it: a wrong `0` makes `mix phoenix_kit.update` write a migration whose rollback drops populated tables. The moduledoc has the steps for switching a module over; the marker format and the unmarked version stay as they were. It needs a core floor that carries it.

## Files a module stores

A module that keeps stored files (`PhoenixKit.Modules.Storage`) in its own tables has two duties, or the media screens and the orphan cleanup work against it:

- **Say which columns you encrypt.** A module that stores `PhoenixKit.Integrations.Encryption` ciphertext (`enc:v1:`) in a table of its own implements `encrypted_columns/0` (`PhoenixKit.Module`): `{table, pk_column, column}` triples. `mix phoenix_kit.integrations.rotate_key` then re-encrypts those values with core's rows in one transaction (only `enc:v1:` values; plaintext in the same column is left alone). Without it the rotation names your module in its warning and your values stay under the old key.
- **Say where your tables point at files.** Implement `file_references/0` (`PhoenixKit.Module`): one `{table, condition}` pair per table, the condition a `NOT EXISTS` over `f.uuid`. Core's orphan check ANDs them on; a file only your table holds otherwise looks unused, and "Delete orphaned" or the cleanup job moves it to the trash. The table can have any name.
- **Let go of files through the cleanup job, never by deleting them.** When your row stops pointing at a file (a record deleted, an image replaced), call `Storage.queue_file_cleanup([file_uuid])`. The job waits a minute, checks every reference again (yours, other modules', the host's) and moves the file to the trash only if nothing uses it any more. Deleting the file yourself can take bytes another record still shows: stored objects are shared between rows of the same content.

A host application's own tables are covered the same way through config instead of a callback (`config :phoenix_kit, :file_reference_sources, [{"my_app_items", :file_uuid}]`, or `{table, :jsonb_key, key}`, or a `{Mod, :fun}` returning dynamics): see the moduledoc of `PhoenixKit.Modules.Storage`, "Protecting host-owned files". An entry that names a missing table fails closed (no file is treated as orphaned until it is fixed).

## Publishing Routing Strategy

Publishing's `/:language/:group/*path` catch-all matches every 2+ segment URL and Phoenix has no fall-through — host routes declared after `phoenix_kit_routes()` shaped `/:locale/<literal>/...` were silently shadowed. Fix: `compile_publishing_routing/1` in `integration.ex` emits an internal `__phoenix_kit_publishing_dispatch` scope plus a host-router `call/2` override that prepends the internal prefix on a `RouterDispatch.maybe_rewrite/1` cache hit (`restore_path/2` un-rewrites after route bind). Known blind spot: `mix phx.routes` shows publishing routes under the internal prefix, not the user-facing URL. The mechanism generalizes — lift to a registry shape when a second module needs it.

### Managed organization settings and invitations

While acting for an organization, mail and visible addresses use
`PhoenixKit.Users.Auth.User.delivery_email/1`. Use `PhoenixKitWeb.Actor.opts/1`
for activity so the real person travels into activity metadata. Credential
settings are unavailable; the managed account never signs in independently.

A host that replaces the kit settings page can embed the UserSettings
`:managers` section. In the host LiveView's mount, construct
`PhoenixKit.Users.ManagedOrganizations.Actor.from_session(session)` from the
trusted signed session and pass the returned non-secret reference as
`manager_actor:` to UserSettings, alongside the token-loaded `user:`. Never
construct it from client parameters. Manager events recheck the live grant;
the host does not need to grant access to the admin Users section. Contact and
conversion saves send the usual `{:phoenix_kit_user_updated, user}` message to
the parent. Reload the current browser identity through its token, as the kit
ProfileSettings page does, to retain that browser’s acting-person provenance.

Kit live sessions attach `PhoenixKitWeb.Hooks.InvitationHook`. A host's own
session can attach it after its user/scope hook. The hook is idempotent and
only offers invitations from a person's own account. LayoutWrapper reads
pending banners through the mounted scope; a custom layout can render
`InvitationBanner.invitation_banners/1` with `pk_pending_invitations` explicitly.
