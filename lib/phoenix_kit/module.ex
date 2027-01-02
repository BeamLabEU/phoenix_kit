defmodule PhoenixKit.Module do
  @moduledoc """
  Behaviour for PhoenixKit feature modules (internal and external).

  Any module that implements this behaviour can register itself with PhoenixKit's
  tab registry, permission system, supervisor tree, and route system.

  ## Usage

      defmodule PhoenixKitHelloWorld do
        use PhoenixKit.Module

        @impl true
        def module_key, do: "hello_world"

        @impl true
        def module_name, do: "Hello World"

        @impl true
        def enabled?, do: PhoenixKit.Settings.get_boolean_setting("hello_world_enabled", false)

        @impl true
        def enable_system do
          PhoenixKit.Settings.update_boolean_setting_with_module("hello_world_enabled", true, "hello_world")
        end

        @impl true
        def disable_system do
          PhoenixKit.Settings.update_boolean_setting_with_module("hello_world_enabled", false, "hello_world")
        end

        @impl true
        def permission_metadata do
          %{
            key: "hello_world",
            label: "Hello World",
            icon: "hero-hand-raised",
            description: "A demo module",
            # Optional fine-grained permissions under the base key.
            # Stored/checked as "hello_world.moderate"; only effective
            # while the module is enabled.
            sub_permissions: [
              %{
                key: "moderate",
                label: "Moderate content",
                description: "Approve or reject other users' entries"
              }
            ]
          }
        end

        @impl true
        def admin_tabs do
          [%PhoenixKit.Dashboard.Tab{
            id: :admin_hello_world,
            label: "Hello World",
            icon: "hero-hand-raised",
            path: "hello-world",
            priority: 640,
            level: :admin,
            permission: "hello_world",
            match: :prefix,
            group: :admin_modules
          }]
        end
      end

  ## Required Callbacks

  - `module_key/0` - Unique string key (e.g., `"tickets"`, `"billing"`)
  - `module_name/0` - Human-readable display name
  - `enabled?/0` - Whether the module is currently enabled
  - `enable_system/0` - Enable the module system-wide
  - `disable_system/0` - Disable the module system-wide

  ## Optional Callbacks

  All optional callbacks have sensible defaults provided by `use PhoenixKit.Module`:

  - `get_config/0` - Module stats/config map (default: `%{enabled: enabled?()}`).
    The default calls `enabled?()` which may hit the database. External modules
    with expensive config should override this with a cached implementation.
  - `permission_metadata/0` - Permission key, label, icon, description (default: `nil`)
  - `admin_tabs/0` - Admin navigation tabs (default: `[]`)
  - `settings_tabs/0` - Settings subtabs (default: `[]`). Each is a section of the Settings
    overview (`/admin/settings`) and of its search; a tab's `metadata` says what the page
    changes (`PhoenixKit.Dashboard.SettingsCatalog`)
  - `user_dashboard_tabs/0` - User-facing dashboard tabs (default: `[]`)
  - `children/0` - Supervisor child specs (default: `[]`)
  - `route_module/0` - Module providing route macros (default: `nil`)
  - `version/0` - Module version string (default: `"0.0.0"`)
  - `migration_module/0` - Module implementing versioned migrations (default: `nil`).
    When set, `mix phoenix_kit.update` will automatically run this module's migrations
    alongside the core PhoenixKit migrations. `PhoenixKit.Migrations.ModuleChain` reads
    and writes the chain's version marker and validates the prefix.
  - `required_modules/0` - Keys of the modules this one needs enabled (default: `[]`)
  - `required_integrations/0` - Integration provider keys this module needs (default: `[]`).
    Used by the Integrations settings page to show relevant providers.
  - `integration_providers/0` - Additional provider definitions this module contributes (default: `[]`).
    A provider can bring its own connection check: `PhoenixKit.Integrations.Validator`.
  - `notification_types/0` - Notification types this module contributes (default: `[]`)
  - `notification_channels/0` - Modules implementing `PhoenixKit.Notifications.Channel`
    this module contributes (default: `[]`)
  - `before_user_delete/1` - Hook called before a user row is deleted. No default:
    it is called only on a module that defines it.
  - `sign_in_credentials/2` - Count and end the ways into an account that this module
    holds. No default: required of a module that holds any.
  - `handoff_snapshot/1`, `handoff_apply/2` - Carry the module's per-session state when
    a visitor moves from one of the site's domains to another
    (`PhoenixKit.Handoff`). No default: called only on a module that defines them.
  - `resource_links/0` - How this module's resource types deep-link to their pages
    (default: `%{}`). See `PhoenixKit.ResourceLinks`.
  - `css_sources/0` - Tailwind CSS source roots to scan (default: `[]`)
  - `js_sources/0` - JavaScript hook bundles for the host's `LiveSocket` (default: `[]`)
  - `sitemap_sources/0` - Sitemap source modules this module contributes (default: `[]`)
  - `oban_queues/0` - Oban queues this module's jobs run in (default: `[]`)
  - `reserved_route_prefixes/0` - Top-level route segments this module owns (default: `[]`)
  - `migrate_legacy/0` - One-shot legacy data migrations this module owns (default: `:ok`)
  - `email_settings_sections/0` - Sections this module contributes to the core Emails
    Transactional settings page (default: `[]`).
  - `email_templates/0` - Emails this module sends, for the admin email preview
    (default: `[]`).
  - `oban_crons/0` - Scheduled Oban workers as `{cron, worker}` pairs, written into the
    host's crontab by `mix phoenix_kit.install` / `mix phoenix_kit.update` (default: `[]`).
  - `media_reorganizer/0` - Module implementing
    `PhoenixKit.Modules.Storage.Reorganizer.Source` for this module's own
    records (default: `nil`).
  - `job_kinds/0` - Kinds of job run this module contributes (modules
    implementing `PhoenixKit.Jobs.Kind`), for the admin Jobs page
    (default: `[]`).
  - `api_tools/0` - `PhoenixKit.API.Tool` structs this module offers through the
    public and admin machine API (default: `[]`).
  - `api_problems/0` - Error codes this module's API tools answer with beyond core's own
    (default: `%{}`).
  - `header_widgets/0` - Sticky LiveViews this module puts into the admin header, before
    the notifications bell. No default: it is called only on a module that defines it.
  """

  @typedoc """
  A fine-grained permission a module declares under its base key.

  `:key` is the short action name (e.g. `"view_others"`); it is stored and
  checked as the composed dotted key `"<module_key>.<key>"` (e.g.
  `"calendar.view_others"`). Both parts must match `~r/^[a-z][a-z0-9_]*$/`,
  so a composed key always contains exactly one dot.

  `:opt_in` (optional, default `false`) set to `true` keeps the Admin role from
  being given the permission automatically at boot: it is granted to a role only
  by hand, and the default Admin is still treated as holding every permission it
  is meant to (`PhoenixKit.Users.Auth.Scope.holds_all_enabled_permissions?/1`
  leaves the key out). An Owner (`"*"`) holds it regardless.
  """
  @type sub_permission :: %{
          required(:key) => String.t(),
          required(:label) => String.t(),
          required(:description) => String.t(),
          optional(:opt_in) => boolean()
        }

  @typedoc """
  Permission metadata for the module.

  `:sub_permissions` (optional) declares fine-grained permissions under the
  module's base key. The base key gates access to the module's admin pages;
  sub-permissions are additive grants the module checks itself (via
  `PhoenixKit.Users.Auth.Scope.can?/2`) for specific in-module capabilities.
  A sub-permission is only effective while its parent module is enabled.

  `:gettext_backend` / `:gettext_domain` (optional) let the module's
  permission label render translated in the admin permissions matrix, the
  same way `PhoenixKit.Dashboard.Tab` translates sidebar labels: the label
  string is used as the msgid against the given backend (domain defaults to
  `"default"`). Sub-permission labels inherit the module's backend. Without
  a backend the label falls back to the library's own `PhoenixKitWeb.Gettext`
  lookup, which resolves for core-shipped modules and is a no-op msgid
  fallback for everyone else.
  """
  @type permission_meta :: %{
          required(:key) => String.t(),
          required(:label) => String.t(),
          required(:icon) => String.t(),
          required(:description) => String.t(),
          optional(:sub_permissions) => [sub_permission()],
          optional(:gettext_backend) => module(),
          optional(:gettext_domain) => String.t()
        }

  # Required callbacks
  @callback module_key() :: String.t()
  @callback module_name() :: String.t()
  @callback enabled?() :: boolean()
  @callback enable_system() :: :ok | {:ok, term()} | {:error, term()}
  @callback disable_system() :: :ok | {:ok, term()} | {:error, term()}

  # Optional callbacks with defaults provided by __using__
  @callback get_config() :: map()
  @callback permission_metadata() :: permission_meta() | nil
  @callback admin_tabs() :: [PhoenixKit.Dashboard.Tab.t()]
  @callback settings_tabs() :: [PhoenixKit.Dashboard.Tab.t()]
  @callback user_dashboard_tabs() :: [PhoenixKit.Dashboard.Tab.t()]
  @callback children() :: [Supervisor.child_spec() | module() | {module(), term()}]
  @callback route_module() :: module() | nil

  @doc """
  Lifecycle hook: called for every discovered module BEFORE a user row is
  deleted (while the user's related rows — memberships, assignments —
  still exist). Modules use it for remediation the DB cascades can't do:
  succession, audit trails, orphan warnings. Best-effort — a raising
  hook is logged and never aborts the deletion.
  """
  @callback before_user_delete(user_uuid :: String.t()) :: any()

  @doc """
  The ways into an account that this module holds: whatever of its own lets
  somebody sign in as the user with no password of theirs (an identity bound by
  `sign_in_methods/0`, a device token, a card). A module that holds any
  implements this; without it core cannot know about them, and the
  `exclusive` mark of the account's email proof (`PhoenixKit.Users.EmailProof`,
  `guides/email-proof.md`) would be false.

    * `:count` - how many there are for the account. Change nothing.
    * `:end` - end all of them, and answer how many were ended.

  Both answer a non-negative integer, `0` for an account the module knows
  nothing about.

  ## When it is called

    * `:end`, then `:count`, when core ends every way into an account
      (`PhoenixKit.Users.Auth.confirm_user_from_external_proof/2`: an
      unconfirmed account, or `reset_credentials: true`);
    * `:count` when the person resets their password through the mailed link;
    * `:count` once more after the commit, to see that nothing was added in
      between (not when the caller holds a transaction of its own);
    * `:count` when core is asked what a reset would leave behind
      (`PhoenixKit.Users.Auth.reset_credentials_blockers/1`, and first of all
      with `only_if_exclusive: true`), before anything is ended.

  Not for an account the OAuth callback has just created. Otherwise for **every
  registered** module, enabled or not: what a disabled module holds signs in
  again once it is enabled. It must therefore work while the module is off, and
  answer `0` when the module was never set up (no tables yet). It runs before the
  transaction of the reset, so `:end` may run although that transaction later
  fails.

  ## Where it runs

  In a task of its own, with a database connection of its own and a deadline of
  2000 ms per call, while the request that signs the person in waits. The
  `:count` calls of several modules run at the same time, the `:end` calls one
  after another. It does not
  see what a caller's open transaction has not committed, and it does not inherit
  the request's process dictionary or `Logger` metadata. Keep it to quick
  database work, with no network calls, and on no row the caller may hold locked.

  Inside a caller's transaction (the OAuth confirmation of an existing
  unconfirmed account is one) the hook therefore needs a second connection from
  the pool. Under the Ecto SQL sandbox there is none to take: a hook that queries
  there waits for the test's connection, misses the deadline and leaves the
  account without the mark. Test the callback by calling it, and core's use of it
  outside a transaction.

  A raise, exit, throw, missed deadline or any other answer is logged and counts
  as "a way in may remain": the sign-in goes on, and the proof is recorded without
  the mark. Asked ahead of a reset, a failed `:count` is the blocker
  `:module_sign_in_unknown`.
  """
  @callback sign_in_credentials(user_uuid :: String.t(), action :: :count | :end) ::
              non_neg_integer()

  @doc """
  Actions offered in the person drawer a mention chip opens
  (`PhoenixKitWeb.PersonCardController`): `[%{label: String.t(), href:
  String.t(), icon: String.t() | nil}]` for `person` as seen by `scope` —
  a chat module's "Message", for instance. Decide here who may see the
  action; an `href` must be a path on this site (others are dropped), and
  a callback that raises adds nothing. Optional.
  """
  @callback person_actions(
              scope :: PhoenixKit.Users.Auth.Scope.t(),
              person :: PhoenixKit.Users.Auth.User.t()
            ) :: [map()]

  @doc """
  Cross-domain handoff, source side: the state of this module that should follow the visitor to
  another of the site's domains (`PhoenixKit.Handoff`, `guides/cross-domain-handoff.md`).

  ## When it is called

  Only for an **enabled** module (`enabled?/0` is `true`; `before_user_delete/1`, which must reach
  every module, is the other way round), when the visitor follows a handoff link on the source
  domain: once at `mint`, to take the snapshot that is stored; and, for a visitor who is not signed
  in, once more at `start`, to find out whether there is anything to carry (a signed-in visitor
  always has something). So once for a signed-in visitor, twice for a guest. It must be cheap and
  must not change anything.

  It runs in a supervised task of its own, not in the request process. The snapshots of all the
  enabled modules are taken **at the same time** and share one deadline of **2000 ms** for the whole
  round (not 2000 ms each): a task that is still running then is killed and the module is left out.
  The task inherits the request's `$callers` (an Ecto sandbox allowance of a test follows it) and
  its Gettext locales (both process-global and `PhoenixKitWeb.Gettext`; at `redeem`, both are set
  to the target domain's language), and nothing else of the request's process state: it is another process, so
  **no process dictionary** (no per-request dynamic repo or prefix, no request currency or other
  setting a plug put there) and **no `Logger` metadata**. Derive what you need from the context.
  A task that is killed at the deadline may leave effects that are not in the database (a message
  sent, a request made); a snapshot changes nothing, so there are none to leave.

  ## The context

  A plain map with exactly these keys:

    * `:user_uuid` - the signed-in account, or `nil` for a visitor
    * `:session` - the Plug session of the source request (`Plug.Conn.get_session/1`: a map with
      string keys, as stored) **without the kit's own auth material**, the keys of
      `PhoenixKit.Handoff.auth_session_keys/0` (built on
      `PhoenixKit.HeaderWidget.reserved_session_keys/0`): `"user_token"`, `"live_socket_id"` (the
      signed-in session), `"pk_session_accounts"`, `"pk_own_tokens"`, `"pk_impersonators"`,
      `"pk_organization_token"` (the multi-account stack), `"phoenix_kit_session_uuid"`,
      `"website_access_unlock"`, `"website_access_allowed"` (the website gate) and `"_csrf_token"`
    * `:cookies` - the request cookies (`%{name => value}`, unsigned, as the browser sent them)
      **without** the names of `PhoenixKit.Handoff.auth_cookie_names/1`: the remember-me cookie
      (`"_phoenix_kit_web_user_remember_me"`), the account mirror
      (`"_phoenix_kit_web_session_accounts"`), the new-device cookie (`"_phoenix_kit_device"`), the
      OAuth browser cookie (`"pk_oauth_browser"`), the four handoff cookies (`"pk_handoff_src"`,
      `"pk_handoff_nonce"` and their `__Host-` forms) and the host's session cookie. The session
      cookie's name is read from the `session:` connect info of the sockets of the endpoint that
      served the request (`PhoenixKit.Handoff.session_cookie_names/1`). **When that name cannot be
      told** (no socket declares a readable `session:`) **`:cookies` is empty**, whatever the
      request carried: the session cookie holds `user_token` and must not be passed on by
      mistake. That is logged once; a host's endpoint keeps its LiveView socket's
      `connect_info: [session: ...]`, which also restores the cookies.

  A module reads its own identity from `:session` and `:cookies` (a shop's guest cart id): the core
  never names a module's keys. Both are **the visitor's own input**: treat a value from them as you
  would a request parameter.

  ## The answer

  `nil` or `%{}` when there is nothing to carry, otherwise a JSON-safe map whose JSON encoding is at
  most **65 536 bytes**. It is stored under this module's `module_key/0` (as plaintext `jsonb`, for
  the 60 seconds the handoff lives and until the table is pruned: **no secret goes in it**, and
  nothing the module cannot afford to have read from the database) and handed to
  `handoff_apply/2` on the target with string keys, whatever it had here.

  Best effort: a raise, exit or throw, a timeout, a non-map answer, a map that cannot be encoded as
  JSON or one that is too large is logged (the module and the kind of failure, never a message) and
  the module is left out of the handoff; the others still go.
  """
  @callback handoff_snapshot(context :: map()) :: map() | nil

  @doc """
  Cross-domain handoff, target side: re-applies what `handoff_snapshot/1` took
  (`PhoenixKit.Handoff`, `guides/cross-domain-handoff.md`).

  ## When it is called

  On the target domain, in the request that redeems the handoff, **before** the account is signed
  in (the log-in redirects, and merges the target browser's own guest cart itself), for an
  **enabled** module that has an entry in the payload, once. Like the snapshot it runs in a
  supervised task of its own (see `handoff_snapshot/1`, whose notes on the process state apply:
  no process dictionary, no `Logger` metadata). The applies of all the modules run **at the same
  time** under one deadline of **5000 ms** for the round; a module that is still running then is
  killed and ignored, and the visitor is handed over without its contribution. A killed apply may
  have done part of its work (and left effects outside the database): make it idempotent. The
  answers are used in the order of the modules.

  ## The context

  A plain map with exactly these keys:

    * `:user_uuid` - the account that is about to be signed in, or `nil` for a guest
    * `:session` - the Plug session of the target request (string keys), without the kit's own
      auth material (the keys listed at `handoff_snapshot/1`). For a guest on its first visit it
      holds nothing of this module's: a module that needs an identity on the target returns a
      cookie (below)
    * `:cookies` - the request cookies of the target browser, without the names listed at
      `handoff_snapshot/1` (and none at all when the session cookie's name cannot be told)
    * `:host` - the host the request arrived on
    * `:locale` - the enabled language code that host serves (`"de"`, `"de-DE"`), or `nil`

  There is no currency, and nothing else per request either: the core has none, and the task has
  no process dictionary (a per-request dynamic repo or prefix, a request currency, `Logger`
  metadata are not there). A module derives what it needs from `:host` and `:locale` itself.

  `payload` is what `handoff_snapshot/1` returned, with string keys.

  ## The answer

    * `{:ok, notices}` - a list of short strings
    * `{:ok, %{notices: [String.t()], cookies: [{name, value, opts}]}}` - either key may be left
      out; any other key (`moved: 2`, `skipped: [...]`) is ignored
    * `{:error, term}` - logged, ignored

  Anything else, a raise, exit or throw and a timeout are logged (the module and the kind of
  failure) and ignored: the visitor is still handed over. What a module answers is **validated**,
  and what is not valid is left out, never raised on:

    * **Notices** are shown to the visitor with the sign-in message (the flash lives in the cookie
      session, so the total is capped): text only (valid UTF-8, trimmed, empty ones dropped), at
      most **5** notices, at most **300 bytes** each and **600 bytes** in all, cut on a character
      boundary.
    * **Cookies** are set on the response of the redirect. At most **5** per module and **10** in
      all. `name` is an RFC 6265 token (letters, digits and ``!#$%&'*+-.^_`|~``) of 1 to 64 bytes,
      and is none of the kit's own cookie names (`PhoenixKit.Handoff.auth_cookie_names/1`, the
      session cookie included). **When the host's session cookie name cannot be told** (see
      `handoff_snapshot/1`) **every cookie is refused**, whatever its name: nothing could keep a
      module from setting the session cookie itself. `value` is a binary of at most **2048 bytes** of cookie characters
      (printable ASCII except spaces, double quotes, commas, semicolons and backslashes), or any binary of that size when `opts`
      has `sign: true` or `encrypt: true`. `opts` is a keyword list of
      `Plug.Conn.put_resp_cookie/4`'s options, of which only `:max_age` (an integer from 0 to
      34 560 000), `:http_only`, `:secure`, `:sign`, `:encrypt` (booleans, not both), `:same_site`
      (`"Lax"`, `"Strict"` or `"None"`, the last only with `secure: true`) and `:path` (starting
      with `/`, at most 256 bytes) are passed on: any other (`:domain`, ...) is dropped, a value
      that is not valid drops the cookie. Defaults, **unless the module passes the option
      itself**: `secure: true` (`false` on a plain-http dev or test site), `http_only: true`,
      `same_site: "Lax"`. A signed or encrypted cookie is made with the application's
      `secret_key_base` and, besides `:max_age` on the cookie, Plug puts that `:max_age` (a day,
      when not given) into the signature: pass the lifetime the module's own plug expects. **A
      `sign: true` cookie proves the application issued it, not that its value is trustworthy**:
      the value came from the visitor's own cookies and session, and the plug that reads it back
      treats it as input.
  """
  @callback handoff_apply(context :: map(), payload :: map()) ::
              {:ok, [String.t()]} | {:ok, map()} | {:error, term()}
  @callback version() :: String.t()
  @callback migration_module() :: module() | nil
  @callback required_modules() :: [String.t()]
  @callback required_integrations() :: [String.t()]
  @callback integration_providers() :: [map()]

  @doc """
  Returns a list of notification types this module contributes.

  Each type is a map with:
    * `:key` — binary, stable identifier used in user prefs (e.g. `"posts"`).
      Must not contain a `.` (the sub-type separator).
    * `:label` — binary, user-facing display (e.g. `"Posts"`)
    * `:description` — binary, short explainer shown under the toggle
    * `:actions` — list of dotted action strings (`["post.liked", "post.commented"]`)
    * `:default` — boolean, the toggle's default state for users who haven't
      set a preference
    * `:sub_types` — OPTIONAL list of finer-grained toggles under this type, each
      the same shape (`:key` bare + `.`-free, `:label`, `:description`, `:actions`,
      `:default`). Sub keys are composed to `"<type>.<sub>"` at registration.

  And, each OPTIONAL on a type or a sub-type (`PhoenixKit.Notifications.Types`
  has the details):
    * `:channel_defaults` — `%{"email" => true}`: on for that channel until the
      person switches it off. A channel not named is off until switched on.
    * `:shown_to` — `{Module, :function}`, called with `(scope, key)`: who sees
      the line on the settings screens.
    * `:render` — `{Module, :function}`, called with `(notification, locale)`:
      the text, for each reader.
    * `:email` — `{Module, :function}`, called with `(notification, user)`: an
      email of the type's own, or none.

  When a type declares sub-types the base becomes a **master switch** (resolution
  time only): base off ⇒ every sub muted; base on ⇒ each sub follows its own
  toggle. This is the OPPOSITE of the permission sub-key cascade — nothing is
  stored-normalized, so a user's per-sub choices survive toggling the master.
  When a type is fully split, leave its own `:actions` empty so every action is
  owned by exactly one sub. Each action should be claimed by exactly one type or
  sub-type; a duplicate claim is resolved first-declared-wins with a warning.
  **Note:** a NEW sub with `default: false` actively mutes that action for existing
  users under an already-on master — pick defaults deliberately.

  Types merge with core PhoenixKit types (`account`, `posts`, `comments`,
  `security`) and show up automatically on the Notification Settings page. The
  filter in `PhoenixKit.Notifications.maybe_create_from_activity/1` resolves each
  action to its most-specific type/sub-type via `PhoenixKit.Notifications.Types`
  and skips the fan-out when the user has muted it. Labels/descriptions are
  runtime data — `mix gettext.extract` won't see them — so register each in
  your module's backend with `gettext_noop/1` and name that backend as
  `gettext_backend:` on the type: the settings pages show them through it in
  the reader's locale, the sub-types included
  (`PhoenixKit.Notifications.Types.translate/2`).

  Headless modules (no user-facing actions) can skip this callback — the
  default is `[]`.

  ## Example

      def notification_types do
        [
          %{
            key: "reviews",
            label: gettext_noop("Reviews"),
            description: gettext_noop("Reviews people leave you"),
            gettext_backend: MyModule.Gettext,
            actions: [],
            default: true,
            sub_types: [
              %{key: "new", label: "New reviews", actions: ["review.submitted"], default: true},
              %{key: "edited", label: "Edited reviews", actions: ["review.edited"], default: false}
            ]
          }
        ]
      end
  """
  @callback notification_types() :: [map()]

  @doc """
  Declares extra notification delivery channels this module contributes.

  Returns a list of modules implementing the `PhoenixKit.Notifications.Channel`
  behaviour. They are merged with the core channels by
  `PhoenixKit.Notifications.Channels.list/0` (core first, module extras after,
  duplicate keys rejected), exactly like `notification_types/0` merges types.

  A channel is a delivery destination for a user's notifications (Telegram,
  email, …); the default is `[]`.

  ## Example

      def notification_channels, do: [MyApp.Notifications.Channels.Slack]
  """
  @callback notification_channels() :: [module()]

  @doc """
  Declares how this module's resource types deep-link to their pages.

  Lets the activity feed, notifications, and the comments moderation admin turn
  a `(resource_type, resource_uuid)` pair from *this* module into a clickable
  link to the underlying record — with zero host configuration. Returns a map of
  `resource_type => resolver`, where a resolver is either:

    * **a module** implementing `resolve_comment_resources/1` (the same contract
      core's `"user"`/`"file"`/`"post"` handlers use) — for rich resolution with
      a title and optional thumbnail. Return `%{uuid => %{title:, path:}}` with a
      **raw** phoenix_kit path (`Routes.path/1` is applied once at render).

    * **a path-template string** — the no-code shortcut, e.g.
      `"/admin/widgets/:uuid"`. Placeholders: `:uuid` and `:metadata.<key>`
      (pulled from the activity/comment metadata). Treated as an internal
      phoenix_kit route (SPA-navigated, prefix/locale applied). Use the map form
      `%{"path" => "...", "title" => ":metadata.name"}` to set a display title.

  ## Examples

      # No-code: a raw admin route with a uuid segment
      def resource_links, do: %{"widget" => "/admin/widgets/:uuid"}

      # Titled template
      def resource_links,
        do: %{"widget" => %{"path" => "/admin/widgets/:uuid", "title" => ":metadata.name"}}

      # Rich: point at a resolver module (title + thumbnail via a DB lookup)
      def resource_links, do: %{"widget" => MyApp.WidgetLinks}

  Merges with core's built-in handlers and the host's `comment_resource_paths`
  setting via `PhoenixKit.ResourceLinks`. Modules with no linkable resources can
  skip this callback — the default is `%{}`.
  """
  @callback resource_links() :: %{optional(String.t()) => module() | String.t() | map()}

  @doc """
  Returns Tailwind CSS source roots for scanning.

  Each entry is either:

    * an atom — the OTP app name. The compiler resolves it via the parent
      app's `mix.exs` deps (`deps/<app>` for Hex, `path:` value for path deps).
    * a string — a literal path. Absolute paths (starting with `/`) emit as
      `@source "<abs>";` verbatim; relative paths emit as `@source "../../<path>";`
      (relative to `assets/css/_phoenix_kit_sources.css`). Useful when a module
      wants to add a path-dep absolute fallback alongside the OTP-app entry,
      so both Hex and path-dep installs work without parent-app toggles.

  ## Examples

      def css_sources, do: [:phoenix_kit_publishing]

      # Path-dep friendly:
      @source_root Path.expand(Path.join(__DIR__, "../.."))
      def css_sources, do: [:phoenix_kit_publishing, @source_root]

  Headless modules (no templates) can skip this callback — the default is `[]`.
  """
  @callback css_sources() :: [atom() | String.t()]

  @doc """
  Returns JavaScript hook bundles this module needs registered in the host's
  `LiveSocket`.

  A LiveView JS hook must be present in the host's single `LiveSocket` at
  construction time — a nested LiveView cannot register one at runtime. This
  callback lets a module declare a prebuilt bundle (e.g. a standalone Hex
  package's hooks) so the `:phoenix_kit_js_sources` compiler can wire it into
  the host automatically, the same way `css_sources/0` wires Tailwind sources.

  Each entry is a map:

    * `:app` — the OTP app shipping the bundle. Resolved at compile time via
      `:code.priv_dir/1`, so it works for Hex installs and path deps alike (no
      `deps/<app>` path arithmetic).
    * `:file` — path to the prebuilt bundle **inside that app's `priv/`**, e.g.
      `"static/assets/my_hooks.js"`. The file must ship in the app's `priv/`.
    * `:global` — the `window.<Name>` the bundle assigns its hooks to. The
      compiler folds it into `window.PhoenixKitHooks` (which the host already
      spreads into `LiveSocket`), so no per-module `app.js` edit is needed. Must
      be unique across all modules — two bundles sharing a global would clobber
      each other, so the compiler fails loudly on a collision.

  ## Hook names must be globally unique too

  The compiler enforces unique `:global` names, but it cannot see *inside* a
  prebuilt bundle. The final fold is `Object.assign(window.PhoenixKitHooks,
  <bundle globals…>)`, which is last-write-wins on the **hook names** each
  bundle exports. So two modules with distinct globals that happen to export a
  hook of the same name (e.g. both define `Chart`) will silently clobber one
  another — and a bundle hook whose name matches a core PhoenixKit hook (e.g.
  `RowMenu`, `SortableGrid`) overrides the core one. Namespace your hook names
  (e.g. prefix them with the module name) to keep them unique across every
  module and the core set.

  ## Bundles only the admin area uses

  Every public entry is part of `phoenix_kit_modules.js`, which every page
  loads. A bundle whose hooks only admin pages mount can stay out of it:

    * `:scope` — `:public` (the default) or `:admin`.
    * `:hooks` — required with `scope: :admin`: the name of every hook the
      bundle exports, as strings.

  The bundle then rides in the admin bundle (`phoenix_kit_admin.js`), which a
  page fetches the first time one of those hooks mounts. The compiler cannot see
  inside a prebuilt file, and a host's `LiveSocket` needs every hook *name*
  when it is built, so the page gets a small stub under each name you list; it
  loads the admin bundle, takes your hook's callbacks onto the LiveView's own
  hook instance, and calls `mounted`. A hook you export but do not list can
  never be mounted. The bundle must still export through its `:global`
  (`window.<Global> = %{HookName: {...}}`), as for a public one, and each hook
  is a plain object of callbacks (`mounted`, `updated`, …), as hooks given to
  `LiveSocket` have always been: a class-based hook cannot stand behind a stub.

  What a stubbed hook can rely on: it mounts once the bundle has arrived, so
  `updated`/`beforeUpdate`/`disconnected`/`reconnected` calls that reach it
  before that are dropped and `mounted` reads the DOM as it is then; a
  `push_event` to its `handleEvent` that the server sends in that window is not
  replayed. Keep hooks that must see the very first event out of `scope:
  :admin`. An entry without `:scope` behaves exactly as before, and a core that
  predates `:scope` ignores the extra keys and loads the bundle with the rest.

  ## Example

      @impl PhoenixKit.Module
      def js_sources do
        [%{app: :phoenix_live_gantt,
           file: "static/assets/phoenix_live_gantt.js",
           global: "PhoenixLiveGanttHooks"},
         %{app: :my_module,
           file: "static/assets/my_module_admin.js",
           global: "MyModuleAdminHooks",
           scope: :admin,
           hooks: ["MyModuleGrid", "MyModuleEditor"]}]
      end

  Modules with no JS hooks skip this callback — the default is `[]`.
  """
  @callback js_sources() :: [
              %{
                required(:app) => atom(),
                required(:file) => String.t(),
                required(:global) => String.t(),
                optional(:scope) => :public | :admin,
                optional(:hooks) => [String.t()]
              }
            ]

  @doc """
  Returns sitemap source modules this module contributes.

  Each entry is a module implementing the
  `PhoenixKit.Modules.Sitemap.Sources.Source` behaviour. The sitemap
  `Generator` merges these with its built-in sources (router discovery,
  static, publishing, posts, shop) so an external module's content
  (e.g. Entities records) appears in the generated sitemap with no
  host-app configuration — the same zero-config pattern as `css_sources/0`
  and route discovery.

  Sources are collected via `PhoenixKit.ModuleRegistry.all_sitemap_sources/0`
  and appended to the base source list, deduplicated by module.

  ## Example

      @impl PhoenixKit.Module
      def sitemap_sources, do: [PhoenixKitEntities.SitemapSource]

  Headless modules (no public content) skip this callback — the default is `[]`.
  """
  @callback sitemap_sources() :: [module()]

  @doc """
  Returns the Oban queues this module's jobs run in.

  A keyword list of `name: limit` or `name: [limit: n, kind: :interactive |
  :batch]`. `mix phoenix_kit.install` and `mix phoenix_kit.update` write the
  queues a host's Oban config is missing — never changing a limit the host
  already set — and `mix phoenix_kit.doctor` and a boot-time log line report
  any that are still absent. Without a queue, Oban never runs the jobs
  inserted into it. Details: `PhoenixKit.ObanQueues`.

  Split by kind of work, not one queue per module: interactive work someone is
  waiting for deserves its own small queue, so a long batch cannot hold it up.
  The limit is per node.

  ## Example

      @impl PhoenixKit.Module
      def oban_queues, do: [image_generation: [limit: 3, kind: :interactive], image_import: 2]

  Modules whose workers use an existing core queue (`default`,
  `file_processing`, …) skip this callback — the default is `[]`.
  """
  @callback oban_queues() :: keyword(pos_integer() | keyword())

  @doc """
  Returns the Oban cron jobs this module needs, as `{cron, worker}` pairs.

  `mix phoenix_kit.install` and `mix phoenix_kit.update` write the entries a host's Oban
  crontab is missing, the way they do for core's own workers. Details:
  `PhoenixKit.ObanCrons`.

    * `cron` - a five-field cron expression (`"0 3 * * *"`) or a nickname such as
      `"@hourly"`.
    * `worker` - an `Oban.Worker` module of this package.

  **One entry per worker.** The installer decides whether an entry is already there by the
  worker's name, so a worker has one schedule and no `args`.

  The entry goes into the host's config whether or not the module is enabled; the worker
  itself should do nothing while its module is off. One written while `c:enabled?/0`
  answers `false` gets a comment line above it saying so and is named in the task output
  (`PhoenixKit.ObanCrons`). The worker's queue must exist: use a core queue (`default`,
  ...) or declare it in `c:oban_queues/0`, otherwise `mix phoenix_kit.doctor` warns. A
  schedule the host wrote is never changed, and an entry the host commented out of its
  crontab is left out.

  ## Example

      @impl PhoenixKit.Module
      def oban_crons, do: [{"0 3 * * *", MyModule.Workers.NightlyRebuild}]

  Modules with no scheduled jobs skip this callback — the default is `[]`.
  """
  @callback oban_crons() :: [{String.t(), module()}]

  @doc """
  Returns top-level route path segments this module owns for its own
  LiveViews/controllers (e.g. a host app declares `live "/legal", LegalLive`
  and this module IS the "legal" feature).

  Consulted by modules that dispatch requests based on a database-driven
  path segment (e.g. Publishing's `/:language/:group/*path` catch-all, which
  treats any first segment matching a stored group slug as one of its own
  groups) so they don't swallow a route another module owns just because a
  same-named record happens to exist in their own data. Collected via
  `PhoenixKit.ModuleRegistry.all_reserved_route_prefixes/0`.

  Segments are compared literally (no leading/trailing slash, e.g. `"legal"`
  not `"/legal"`).

  ## Example

      @impl PhoenixKit.Module
      def reserved_route_prefixes, do: ["legal"]

  Modules that don't own a reserved top-level segment skip this callback —
  the default is `[]`.
  """
  @callback reserved_route_prefixes() :: [String.t()]

  @doc """
  Run any one-shot legacy data migrations this module owns.

  Two transitions every module that touches Integrations may need:

  1. **Local credentials → Integrations** — the module used to store API
     keys / OAuth tokens itself; move them into a `PhoenixKit.Integrations`
     row and point the module's records at that row by uuid.
  2. **Name-string references → uuid references** — the module already
     used Integrations but referenced rows by `provider:name` strings;
     resolve those to uuids and persist the cleaner reference.

  Implementations should:

  - Be idempotent — safe to call on every host-app boot. Use cheap
    short-circuit guards (a "completed_at" setting, "no rows need
    migration" check, etc.) so repeat runs do nothing.
  - Log activity (`PhoenixKit.Activity.log/3`) for every record actually
    migrated, with `mode: "auto"`. Operators can audit the migration
    via the activity feed.
  - Never raise — wrap risky paths in `try/rescue` and return
    `{:error, reason}` for the orchestrator to log. A failed migration
    must not crash the host app.
  - Redact PII in metadata: log uuids and resource refs, never the
    decrypted API key / OAuth tokens / etc.

  Default implementation returns `:ok` (modules that don't have legacy
  data don't need to override this).

  ## Orchestration

  `PhoenixKit.boot/1` (piped from the host's `Application.start/2`) calls
  `PhoenixKit.ModuleRegistry.run_all_legacy_migrations/0`, which walks
  every registered module and invokes this callback. Per-module errors
  are caught + logged; the boot doesn't fail. It does not run with
  `update_mode` on (`mix phoenix_kit.update` / `mix phoenix_kit.doctor`),
  where `PhoenixKit.Settings` reads answer nil — so a guard read through
  them must not be the only thing keeping a one-shot step from repeating.
  """
  @callback migrate_legacy() :: :ok | {:ok, map()} | {:error, term()}

  @typedoc """
  A module-contributed section on the core Emails Transactional settings page
  (`/admin/settings/email-sending`).

    * `:id` — unique atom, used as the `live_component` DOM id.
    * `:title` — section heading rendered above the component.
    * `:permission` — module permission key gating visibility, checked the
      same way admin tab permissions are (via
      `PhoenixKit.Users.Auth.Scope.has_module_access?/2`); `nil` renders the
      section unconditionally to any admin who can reach the page.
    * `:component` — a `Phoenix.LiveComponent` module. The core page mounts
      it as `<.live_component module={component} id={id} />` — the section
      owns its own `mount/update/handle_event`, so the core page needs no
      knowledge of what's inside.
    * `:link` (optional) — a button beside "Preview emails" on the page's
      Branding tab, shown to whoever may see the section. `%{label: label}`
      opens the section's own tab (`?tab=module_<id>`); `%{label: label,
      path: path}` leads to `path`, a canonical `/admin/...`-style path that
      the core prefixes (`PhoenixKit.Utils.Routes.path/1`). The button is
      not rendered when the label is not a string, or the path is not a
      string starting with a single `/` (a relative path, `//host/...` or
      `/\\host/...`) — it does not fall back to the tab. Its icon is fixed.
  """
  @type email_settings_section :: %{
          required(:id) => atom(),
          required(:title) => String.t(),
          required(:permission) => String.t() | nil,
          required(:component) => module(),
          optional(:link) => %{
            required(:label) => String.t(),
            optional(:path) => String.t()
          }
        }

  @doc """
  Returns module-contributed sections to render on the core Emails
  Transactional settings page (`/admin/settings/email-sending`), below the core sections
  (sender identity, transport, default integration, test send).

  Lets a module (e.g. an emails or newsletters package) add its own
  settings UI to the shared page without the core page needing to know it
  exists — the same zero-config pattern as `settings_tabs/0`, but for
  composing INTO one page instead of adding a new tab. Collected via
  `PhoenixKit.ModuleRegistry.all_email_settings_sections/0`, which only
  consults **enabled** modules — a disabled module must not inject a
  live_component that assumes its own supervised state is running.

  ## Example

      @impl PhoenixKit.Module
      def email_settings_sections do
        [%{
          id: :emails_queue_pacing,
          title: "Queue & Pacing",
          permission: "emails",
          component: PhoenixKit.Modules.Emails.Web.SettingsSection
        }]
      end

  Modules with nothing to add here skip this callback — the default is `[]`.
  """
  @callback email_settings_sections() :: [email_settings_section()]

  @doc """
  Returns the emails this module sends, so the admin email preview
  (`/admin/settings/email-sending/preview`) can list them next to core's.

  Each entry is a `t:PhoenixKit.Email.Catalog.entry/0`: the template `name`
  the module passes to `PhoenixKit.Mailer.send_from_template/4`, a `label`,
  and — so the preview renders what a real send would — the same `defaults`
  function the send uses, sample `variables`, and the `layout` option the
  send passes. Collected via `PhoenixKit.ModuleRegistry.all_email_templates/0`
  from **enabled** modules only; a name core already lists is ignored.

  ## Example

      @impl PhoenixKit.Module
      def email_templates do
        [%{
          name: "billing_invoice",
          label: gettext("Invoice"),
          defaults: &MyModule.Emails.invoice_defaults/0,
          variables: fn -> %{"invoice_number" => "INV-0001"} end,
          layout: "billing"
        }]
      end

  Modules that send no email skip this callback — the default is `[]`.
  A module that must still compile against an older core, where the callback
  does not exist, defines it without `@impl` (with `@impl` that compile warns).
  """
  @callback email_templates() :: [PhoenixKit.Email.Catalog.entry()]

  @doc """
  Returns the module implementing
  `PhoenixKit.Modules.Storage.Reorganizer.Source` for this module's own
  records, or `nil` if it has nothing to contribute.

  Collected from **enabled** modules by
  `PhoenixKit.ModuleRegistry.all_media_reorganizers/0` — same rationale as
  `sitemap_sources/0`: a disabled module's records must not be touched.

  ## Example

      @impl PhoenixKit.Module
      def media_reorganizer, do: PhoenixKitCatalogue.MediaReorganizer

  Modules with no media of their own skip this callback — the default is `nil`.
  """
  @callback media_reorganizer() :: module() | nil

  @doc """
  The places in this module's own tables that point at a stored file, so the
  orphan check of `PhoenixKit.Modules.Storage` does not take a file the module
  uses for an orphan.

  Returns `{table, condition}` pairs. `condition` is an `Ecto.Query.dynamic/2`
  over the file (`f`) that is true when **this table does not reference the
  file**, normally a `NOT EXISTS` — the same shape as an entry of the host's
  `:file_reference_sources` config, and ANDed onto the orphan query the same way. The
  table name is what core checks first: a bare table name (no schema, as
  Postgres would fold it) that the connection's `search_path` resolves, or
  that is a table in `public` or the configured prefix schema. A pair whose
  table does not exist is left out, so a module whose tables are not migrated
  yet cannot break the check. The name need not start with `phoenix_kit_`.

  Collected from **all** modules, enabled or not
  (`PhoenixKit.ModuleRegistry.all_file_references/0`): a disabled
  module's data still holds its files. Fails closed: if this function raises,
  or returns anything but a list of such pairs, no file is treated as orphaned
  until it is fixed.

  ## Example

      import Ecto.Query, only: [dynamic: 2]

      @impl PhoenixKit.Module
      def file_references do
        [
          {"phoenix_kit_post_media",
           dynamic(
             [f],
             fragment(
               "NOT EXISTS (SELECT 1 FROM phoenix_kit_post_media pm WHERE pm.file_uuid = ?)",
               f.uuid
             )
           )}
        ]
      end

  **Replaces core's list for this module's tables.** Until core 3.0 core keeps
  its own built-in checks for the tables it created for modules, and skips one
  only when the module that owns the table implements this callback, so a
  module must return *every* table of its own that holds a file reference, not
  only the new ones. A module whose tables hold no file reference skips the
  callback; one that must compile against an older core defines it without
  `@impl`.
  """
  @callback file_references() :: [{String.t(), Ecto.Query.dynamic_expr()}]

  @doc """
  The columns of this module's own tables that hold values encrypted with
  `PhoenixKit.Integrations.Encryption` (`encrypt_value/1`, the `enc:v1:`
  prefix), so `mix phoenix_kit.integrations.rotate_key` re-encrypts them with
  core's own rows, in the same transaction.

  Returns `{table, pk_column, column}` triples of bare names (lower case,
  digits and `_`; the configured prefix schema is added by core). `pk_column`
  is the table's primary key, used to write each row back and to lock the rows
  in a fixed order.

  * Only values that start with `enc:v1:` are touched (`WHERE column LIKE
    'enc:v1:%'`). A row holding plaintext or JSON in the same column (an
    unencrypted snapshot, say) is never read or rewritten, so a module that
    marks rows by an `encoding` column stays consistent.
  * Every declared value is decrypted first, in the dry run too: one that does
    not decrypt under the current key aborts the whole rotation, core's rows
    included, and nothing is written.
  * A declared table that does not exist yet (the module is not migrated) is
    skipped.
  * A malformed entry, or a callback that raises, refuses the rotation.

  Collected from **all** registered modules, enabled or not: a disabled
  module's rows are still encrypted. The rotation locks the rows; writers that
  encrypt into them should be paused until the application restarts on the new
  key (the task says so).

  ## Example

      @impl PhoenixKit.Module
      def encrypted_columns do
        [
          {"phoenix_kit_console_keys", "uuid", "private_key"},
          {"phoenix_kit_console_snapshots", "uuid", "body"}
        ]
      end

  Optional. A module that encrypts nothing into its own tables skips it; the
  rotation task then names the module in its warning.
  """
  @callback encrypted_columns() :: [
              {table :: String.t(), pk_column :: String.t(), column :: String.t()}
            ]

  @doc """
  Whether a stored file may be served to the person asking: this module's
  file access guard (`PhoenixKit.Modules.Storage.AccessGuard`, which has the
  whole contract). Called with the `%PhoenixKit.Modules.Storage.File{}` and
  the request's `Plug.Conn` before the kit's file routes serve it (every
  variant, the info and unedited endpoints, the image tiles), for every
  registered module, switched on or off.

  Answers `:allow` (no objection: served as without a guard, `public` cache
  headers included, so a shared cache serves that response to everyone),
  `:private` (this person may see it: served `private, no-store`, never as a
  redirect to a bucket URL) or `:deny` (the 404 a missing file gets). Any
  `:deny` of any guard wins. ⚠️ `:allow` means public to all: a file this
  guard denies to anyone is answered `:private`, never `:allow`, to everyone
  it lets through (its owner and the staff who manage it included). Answer
  `:allow` fast for a file that is not this module's. A raise or any other
  answer is a `:deny`. A module with no files of its own
  to protect skips the callback; one that must compile against an older core
  defines it without `@impl`.
  """
  @callback file_access_guard(file :: struct(), conn :: Plug.Conn.t()) ::
              :allow | :private | :deny

  @doc """
  The manifest of this module's own tables, so `mix phoenix_kit.repair` and
  `mix phoenix_kit.doctor` can check and repair them.

  Returns a module implementing `PhoenixKit.Migrations.ExpectedSchema.Behaviour`
  (the same contract as core's own manifest), or `nil`. It describes the
  tables the module's own migration chain builds, **as that chain leaves them
  at its current version**, and is generated from that chain, never written by
  hand (`dev_docs/squash/generate_module_manifest.exs` in core).

  Repair checks the module only while the database is at the chain's current
  version (`migration_module/0`'s `migrated_version/1` equals
  `current_version/0`): a module that is behind, or was never migrated, is
  reported as such, not healed against a shape it is not supposed to have yet.
  Like all of repair it is additive: it creates what is missing and reports the
  rest, and never drops, alters or rewrites anything.

  Collected from all modules, enabled or not
  (`PhoenixKit.ModuleRegistry.all_expected_schemas/0`). A module that must
  compile against a core that lacks this callback defines it without `@impl`.

  ## Example

      def expected_schema, do: PhoenixKitCustomerSupport.ExpectedSchema
  """
  @callback expected_schema() :: module() | nil

  @doc """
  The kinds of job run this module contributes — modules implementing
  `PhoenixKit.Jobs.Kind`.

  A *run* is a durable record of one logical piece of long background work (an
  import, a broadcast, a backfill) that an admin can watch, pause, resume and
  cancel from **Admin → Jobs**; Oban executes it batch by batch. Declaring a
  kind here is what makes `PhoenixKit.Jobs.start/4` accept it and the Jobs page
  describe it. Collected from **enabled** modules by
  `PhoenixKit.ModuleRegistry.all_job_kinds/0`: a run whose module was disabled
  fails with "kind unavailable" rather than looping, and can be retried once the
  module is back.

  ## Example

      @impl PhoenixKit.Module
      def job_kinds, do: [MyModule.Jobs.ImportRows]

  A module with no long-running work skips this callback — the default is `[]`.
  """
  @callback job_kinds() :: [module()]

  @doc """
  Returns the API tools this module offers (`PhoenixKit.API.Tool`).

  A tool is one operation (`"ecommerce.set_prices"`): its audience (`:admin` needs a key,
  `:public` needs none), the scope and role permission it requires, a JSON Schema for its
  input and a `{module, function}` handler. Core builds the REST surface (and later MCP)
  from them, so validation, permission checks, rate limits and the shape of the response
  are done once, in core. Details: `PhoenixKit.API.Tool`, `PhoenixKit.API.Registry`.

  Collected from **enabled** modules by `PhoenixKit.ModuleRegistry.all_api_tools/1`: a
  disabled module's tools cannot be called, and neither can those of a module whose API the
  install has switched off (its `module_key/0` in the `api_disabled_modules` setting).
  `PhoenixKit.ModuleRegistry.disabled_api_tool?/3` asks the switched-off modules, so the API
  can answer "module disabled" instead of "no such tool".

  Build every tool with `PhoenixKit.API.Tool.new!/1`. A tool that fails
  `PhoenixKit.API.Tool.validate/1` is ignored, with one warning per module. So is a tool
  named `system.*`: that namespace is core's own and skips the scope and permission checks.

  ## Example

      @impl PhoenixKit.Module
      def api_tools do
        [
          PhoenixKit.API.Tool.new!(
            name: "catalogue.list_products",
            audience: :admin,
            scope: "catalogue.products:read",
            permission: "catalogue",
            title: "List products",
            handler: {MyModule.API, :list_products},
            annotations: %{read_only: true}
          )
        ]
      end

  A module that must also compile against an older core, which has no such callback,
  defines `api_tools/0` without `@impl` (with `@impl` that compile warns).

  Modules with no API skip this callback — the default is `[]`.
  """
  @callback api_tools() :: [PhoenixKit.API.Tool.t()]

  @doc """
  Returns the error codes this module's API tools answer with, beyond the ones core defines.

  A tool handler fails with `{:error, code, message, context}` (`PhoenixKit.API.Executor`),
  and `code` is what an agent branches on. Core knows its own codes (`not_found`,
  `validation_failed`, ...); a code of the module's own, such as `quota_spent`, answers
  `500` and is logged unless the module declares it here, with the HTTP `status` (400..599),
  a `title` for the problem document, and the `advice` an MCP client reads after the error
  (`nil` for the generic sentence). The values on the wire (`code`, `status`, `title`) are a
  contract with clients: change them like an API.

  Collected from **enabled** modules by `PhoenixKit.ModuleRegistry.all_api_problems/0`, and
  only when an error is answered, so a successful call pays nothing. A code of core cannot
  be overridden: such a declaration, an invalid entry, and a code a module before this one
  already declared are each dropped with one warning.

  ## Example

      @impl PhoenixKit.Module
      def api_problems do
        %{
          quota_spent: %{
            status: 422,
            title: "Quota spent",
            advice: "Wait for the next hour, then repeat."
          }
        }
      end

  A module that must also compile against an older core, which has no such callback,
  defines `api_problems/0` without `@impl` (with `@impl` that compile warns).

  Modules that answer with core's codes only skip this callback - the default is `%{}`.
  """
  @callback api_problems() :: %{
              atom() => %{
                status: 400..599,
                title: String.t(),
                advice: String.t() | nil
              }
            }

  @doc """
  Returns the sticky LiveViews this module puts into the admin header, before the
  notifications bell (`PhoenixKit.HeaderWidget`).

  Each entry is `{live_view, id, session_fun}`, or `{live_view, id, session_fun, opts}` with
  `opts = [dock: true]` for a widget that uses the dock column (see below):

    * `live_view` - the LiveView module.
    * `id` - the DOM id of the nested LiveView. Keep it stable: it is what lets the widget
      survive admin navigation (`sticky: true`) with its state and subscriptions.
    * `session_fun` - `(layout_assigns -> session | nil)`. It gets the assigns of the admin
      layout (`:socket`, `:phoenix_kit_current_scope`, `:phoenix_kit_current_user`,
      `:current_locale`, `:impersonating?`, ...) and returns the session map of the nested
      LiveView: **string** keys, values that can be signed into the page (ids and strings,
      not structs). `nil` means "no widget for this user": nothing is rendered, no dock, no
      warning. The keys `user_token`, `pk_session_accounts`, `pk_own_tokens`,
      `pk_impersonators`, `pk_organization_token`, `live_socket_id` and
      `phoenix_kit_session_uuid` are reserved (they belong to the cookie session, which a
      nested LiveView's session would otherwise hide): they are dropped from the map, with
      one warning per module and widget.

  Collected from **enabled** modules by `PhoenixKit.ModuleRegistry.all_header_widgets/0`.
  The admin layout renders a widget only when it has the parent LiveView's socket and a
  signed-in user, with `Phoenix.Component.live_render/3`, `sticky: true`; a widget whose
  session function raises is skipped (one warning per module and widget id), and so is an
  invalid entry (one warning per module).
  The callback runs on every render of the layout, so keep it a cheap list of literals. The
  user dashboard has its own header and does not render widgets.

  ## Who may see the widget

  Core decides only whether the widget can be shown at all (enabled module, socket, signed-in
  user); who of the users may see it, the module does, in `session_fun`: it gets the scope
  and returns `nil` for a user who may not, so that no process is started for him. A nested
  sticky LiveView does **not** go through the `live_session`'s `on_mount` hooks and gets no
  `current_scope`: it starts from nothing but its session map. And `session_fun` runs for
  **every** signed-in user of a page with the admin layout, including a user with no admin
  permission at all who lands on the `/admin` page. So check the permission there, and check
  it again in `mount/3` (rebuilding the user from the session the way the notifications bell
  does with its `user_uuid`), which is what holds when the session was made for someone else.
  Put only server-derived ids and strings into the session, never a value that came from the
  browser. The session is signed, not encrypted: whoever has the page can read it, so no
  secret and no token in it.

  `:impersonating?` in the assigns is `true` while the session acts as an account other than
  the root of the browser's multi-session stack (`PhoenixKit.HeaderWidget.impersonating?/1`:
  an operator's "log in as this user" looks like that, and so does an account the user added
  with a password). A widget that must not run for a borrowed session returns `nil` then.

  `session_fun` gets the layout's assigns and does **not** get the cookie session or the
  session token. `:impersonating?` is a hint for rendering, not a guarantee: it reads
  `scope.multi_session_accounts` and is always `false` while multi_session is off. A widget
  that needs the session reference or a reliable impersonation check does it in its own
  connected `mount/3`: LiveView merges the cookie session from `connect_info` into the
  session of any LiveView, so `PhoenixKit.Users.Auth.SessionRef.from_session/1` and
  `PhoenixKitWeb.Users.MultiSession.impersonated?/1` work on the `session` argument there
  (they arrive with the agent-execute PR, not with this one). Never put a secret in the
  session map: a nested LiveView's session is signed, not encrypted.

  ## The dock column

  A widget may need room beside the page: a chat panel, for instance. The admin layout has
  an optional right-hand column for it, `#pk-dock` inside `#admin-drawer`. It is rendered
  **only while a rendered widget declares `dock: true`**, so a layout without such a widget
  is exactly the layout it has always been. The contract (details and the JS commands:
  `PhoenixKitWeb.Components.AdminDock`):

    * the container is `#pk-dock`; it is empty and hidden;
    * the widget opens and closes it with the class `pk-dock-open` on `<body>`
      (`AdminDock.open/1`, `close/1`, `toggle/1`) or on an element of its own markup in the
      header, after which the work area is narrower by the column's width instead of being
      overlapped; below `lg` the column covers the screen under the header. `<body>` is the
      element above both the header (where the widget is) and `#admin-drawer` (where the
      dock is), and LiveView does not patch it: the state survives a live redirect to another
      LiveView and a patch; only a full page load resets it;
    * the width comes from the CSS variable `--pk-dock-width` (default `25rem`), which the
      widget or the host sets on `:root` or `<body>` so that both the dock and a panel in the
      header see it.

  ## Example

      @impl PhoenixKit.Module
      def header_widgets do
        [
          {MyModule.Web.Assistant, "my-assistant",
           fn
             %{impersonating?: true} ->
               nil

             assigns ->
               %{
                 "user_uuid" => assigns.phoenix_kit_current_user.uuid,
                 "locale" => assigns[:current_locale_base]
               }
           end, dock: true}
        ]
      end

  A module that must also compile against an older core, which has no such callback,
  defines `header_widgets/0` without `@impl` (with `@impl` that compile warns).

  Modules with no header widget skip this callback; there is no default, so that the
  registry asks only the modules that define it.
  """
  @callback header_widgets() :: [PhoenixKit.HeaderWidget.entry()]

  @doc """
  Tabs this module adds to the signed-in user's settings strip, `/profile/settings/<id>`.

  Each is a map described in `PhoenixKit.ProfileSettingsTab` (`:id`, `:label`, `:icon`,
  `:after`, `:permission`, `:visible`, `:live_view`). The tab links to a page of the
  module's own, which renders `PhoenixKitWeb.Components.ProfileSettingsTabs.profile_tabs/1`
  with `active` set to the tab's id. With `:live_view`, core declares the route; the route
  exists whether or not the module is enabled, the tab is offered only while it is, so the
  page checks `enabled?/0` in its own `mount/3`.

  ## Example

      def profile_settings_tabs do
        [
          %{
            id: "my-tab",
            # `use Gettext, backend: MyModule.Gettext` in this module; called on
            # every render, after the request's locale is set
            label: fn -> gettext("My tab") end,
            icon: "hero-puzzle-piece",
            after: "security",
            live_view: MyModule.Web.MyTabLive
          }
        ]
      end

  A module that must also compile against an older core, which has no such callback,
  defines `profile_settings_tabs/0` without `@impl`.
  """
  @callback profile_settings_tabs() :: [map()]

  @doc """
  Sign-in methods this module adds to the log-in and registration pages, as buttons after the
  built-in ones (passkey, magic link, QR code, OAuth providers).

  Each is a map described in `PhoenixKit.SignInMethod` (`:id`, `:label`, `:icon`, `:path`,
  `:pages`, `:visible`, `:priority`). The button is a plain link to `:path`, a controller of the
  module's own, which starts the flow and ends it as the OAuth callback does. The methods are
  offered only while the module is enabled. Each entry may also be a keyword list.

  The route exists whether or not the module is enabled, so the controller must itself:

    * check `enabled?/0` (a page that is already open keeps its buttons until it is reloaded);
    * rate-limit before any lookup;
    * treat `return_to` as untrusted: keep it in the session across a flow of several requests,
      pass it in the params (`"return_to"`) to `PhoenixKitWeb.Users.Auth.log_in_user/4`, which
      resolves it safely, and never redirect to it directly;
    * if the flow creates accounts, respect the `allow_registration` setting and pass
      `first_owner: PhoenixKit.Users.Setup.claim_from_conn(conn)` and `site_wide: true` to
      `PhoenixKit.Users.Auth.register_user/3` (without them the first visitor of a site with no
      Owner yet becomes its Owner).

  The full list is in `PhoenixKit.SignInMethod`, "What the module's controller must do".

  `:visible` and the host it is given decide only what is shown, never who gets in (the host
  comes from the request's Host header on the first render and from the URL the client sends on
  the connected mount; in both cases the client supplies it). On these pages `scope` is the
  anonymous scope: a signed-in visitor is redirected before the methods are resolved.
  `enabled?/0`, `sign_in_methods/0`, the label function and `:visible` run synchronously on the
  public page, twice per visit (the first render and the connected mount), so keep them cheap:
  no network, no slow I/O.

  ## Example

      def sign_in_methods do
        [
          %{
            id: :smart_id,
            # `use Gettext, backend: MyModule.Gettext` in this module; called once
            # when the page resolves its methods, after the request's locale is set
            label: fn -> gettext("Smart-ID") end,
            icon: "hero-identification",
            path: "/users/smart-id/start",
            pages: [:login, :register]
          }
        ]
      end

  A module that must also compile against an older core, which has no such callback,
  defines `sign_in_methods/0` without `@impl`.

  Modules with no sign-in method skip this callback; there is no default, so that the
  registry asks only the modules that define it. A method that keeps something of its own
  that signs a person in also implements `c:sign_in_credentials/2`.
  """
  @callback sign_in_methods() :: [map() | keyword()]

  @doc """
  Sign-in providers this module serves: `:google`, `:github` or `:facebook`. Each entry is a map
  or a keyword list; see `PhoenixKit.SignInProvider` for the fields, all required.

  PhoenixKit runs the sign-in itself (routes, session, accounts); the module's
  `PhoenixKit.SignInProvider.Handler` only talks to the provider. That is the difference from
  `c:sign_in_methods/0`, where the module runs the whole flow. PhoenixKit does not read
  `sign_in_methods/0` of a module with at least one valid entry here; a module whose entries are
  all refused keeps its methods. A key PhoenixKit does not know is ignored with a warning.

  Read from every installed module, enabled or not, each time a sign-in page or a sign-in asks,
  so keep it cheap. The provider is offered when `oauth_enabled` and `oauth_<id>_enabled` are on
  and the keys are set; `enabled?/0` of such a module should read `oauth_<id>_enabled`, and
  `enable_system/0` and `disable_system/0` write it.

  There is no default. A module that must also compile against an older core defines it without
  `@impl`.
  """
  @callback sign_in_providers() :: [map() | keyword()]

  @optional_callbacks [
    get_config: 0,
    permission_metadata: 0,
    admin_tabs: 0,
    settings_tabs: 0,
    user_dashboard_tabs: 0,
    children: 0,
    route_module: 0,
    version: 0,
    migration_module: 0,
    required_modules: 0,
    required_integrations: 0,
    integration_providers: 0,
    notification_types: 0,
    notification_channels: 0,
    before_user_delete: 1,
    sign_in_credentials: 2,
    person_actions: 2,
    handoff_snapshot: 1,
    handoff_apply: 2,
    resource_links: 0,
    css_sources: 0,
    js_sources: 0,
    sitemap_sources: 0,
    oban_queues: 0,
    oban_crons: 0,
    reserved_route_prefixes: 0,
    migrate_legacy: 0,
    email_settings_sections: 0,
    email_templates: 0,
    media_reorganizer: 0,
    file_references: 0,
    encrypted_columns: 0,
    file_access_guard: 2,
    expected_schema: 0,
    job_kinds: 0,
    api_tools: 0,
    api_problems: 0,
    header_widgets: 0,
    profile_settings_tabs: 0,
    sign_in_methods: 0,
    sign_in_providers: 0
  ]

  defmacro __using__(_opts) do
    quote do
      @behaviour PhoenixKit.Module

      # Persist marker in .beam file for zero-config auto-discovery.
      # Same pattern as Elixir's protocol consolidation — scannable via :beam_lib.chunks/2
      # without loading the module.
      Module.register_attribute(__MODULE__, :phoenix_kit_module, persist: true)
      @phoenix_kit_module true

      @impl PhoenixKit.Module
      def get_config, do: %{enabled: enabled?()}

      @impl PhoenixKit.Module
      def permission_metadata, do: nil

      @impl PhoenixKit.Module
      def admin_tabs, do: []

      @impl PhoenixKit.Module
      def settings_tabs, do: []

      @impl PhoenixKit.Module
      def user_dashboard_tabs, do: []

      @impl PhoenixKit.Module
      def children, do: []

      @impl PhoenixKit.Module
      def route_module, do: nil

      @impl PhoenixKit.Module
      def version, do: "0.0.0"

      @impl PhoenixKit.Module
      def migration_module, do: nil

      @impl PhoenixKit.Module
      def required_modules, do: []

      @impl PhoenixKit.Module
      def required_integrations, do: []

      @impl PhoenixKit.Module
      def integration_providers, do: []

      @impl PhoenixKit.Module
      def notification_types, do: []

      @impl PhoenixKit.Module
      def notification_channels, do: []

      @impl PhoenixKit.Module
      def resource_links, do: %{}

      @impl PhoenixKit.Module
      def css_sources, do: []

      @impl PhoenixKit.Module
      def js_sources, do: []

      @impl PhoenixKit.Module
      def sitemap_sources, do: []

      @impl PhoenixKit.Module
      def oban_queues, do: []

      @impl PhoenixKit.Module
      def oban_crons, do: []

      @impl PhoenixKit.Module
      def reserved_route_prefixes, do: []

      @impl PhoenixKit.Module
      def migrate_legacy, do: :ok

      @impl PhoenixKit.Module
      def email_settings_sections, do: []

      @impl PhoenixKit.Module
      def email_templates, do: []

      @impl PhoenixKit.Module
      def media_reorganizer, do: nil

      @impl PhoenixKit.Module
      def job_kinds, do: []

      @impl PhoenixKit.Module
      def api_tools, do: []

      @impl PhoenixKit.Module
      def api_problems, do: %{}

      defoverridable get_config: 0,
                     permission_metadata: 0,
                     admin_tabs: 0,
                     settings_tabs: 0,
                     user_dashboard_tabs: 0,
                     children: 0,
                     route_module: 0,
                     version: 0,
                     migration_module: 0,
                     required_modules: 0,
                     required_integrations: 0,
                     integration_providers: 0,
                     notification_types: 0,
                     notification_channels: 0,
                     resource_links: 0,
                     css_sources: 0,
                     js_sources: 0,
                     sitemap_sources: 0,
                     oban_queues: 0,
                     oban_crons: 0,
                     reserved_route_prefixes: 0,
                     migrate_legacy: 0,
                     email_settings_sections: 0,
                     email_templates: 0,
                     media_reorganizer: 0,
                     job_kinds: 0,
                     api_tools: 0,
                     api_problems: 0
    end
  end
end
