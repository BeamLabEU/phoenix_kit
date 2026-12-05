defmodule PhoenixKit.Utils.Routes do
  @moduledoc """
  Utility functions for working with PhoenixKit routes and URLs.

  This module provides helpers for constructing URLs with the correct
  PhoenixKit prefix configured in the application.
  """

  require Logger

  alias PhoenixKit.Config
  alias PhoenixKit.Modules.Languages
  alias PhoenixKit.Modules.Languages.DialectMapper
  alias PhoenixKit.Users.Auth.Scope

  # List of path prefixes that should NEVER have a locale added.
  # Keep the entries both lists share (api, mcp, webhooks, assets, static,
  # files, images) in sync with @reserved_path_segments in
  # PhoenixKitWeb.Users.Auth, which names them without the slashes. `/api` and
  # `/mcp` are the machine API's and MCP's endpoints; `/oauth` (the authorization server of
  # the MCP endpoint) is listed under `@reserved_segments` below, as `/mcp` is.
  @reserved_prefixes ~w(/api /webhooks /assets /static /files /images /fonts /js /css /sitemap)

  # Reserved as a whole path segment only: `/mcp` and `/mcp/...` keep their
  # place, a host page such as `/mcp-servers` still gets its locale. The same holds for
  # `/oauth`: the endpoints of the authorization server have one address, whatever the
  # visitor's language, and a host page such as `/oauth-guide` still gets its locale.
  # `/handoff` (the cross-domain handoff, `PhoenixKit.Handoff`) is the same: its four
  # endpoints are called by the domains of one site and have one address each.
  @reserved_segments ~w(/mcp /oauth /handoff)

  @warn_interval_ms 60_000

  @doc """
  Returns the configured PhoenixKit URL prefix.

  ## Examples

      iex> PhoenixKit.Utils.Routes.url_prefix()
      "/phoenix_kit"

  """
  @spec url_prefix() :: String.t()
  def url_prefix, do: Config.get_url_prefix()

  @doc """
  Returns `true` when `path` is safe to use as a local redirect / `return_to`
  target: a binary that begins with a single `/` but not `//` or `/\\` — both of
  which browsers resolve as protocol-relative, host-switching URLs. Use this to
  guard user-supplied redirect params against open-redirect attacks.

  ASCII control characters are rejected too. Browsers strip tab/CR/LF while
  parsing a URL, so `"/\\t/evil.example"` (from `?return_to=%2F%09%2Fevil.example`)
  becomes `//evil.example` — a cross-origin navigation — once it reaches
  `window.location`. `Phoenix.Controller.redirect/2` blocks those itself, but
  LiveView's `validate_local_url!` only rejects `\\\\` and a leading `//`, so a
  LiveView `redirect(socket, to: ...)` would otherwise pass it through.

  ## Examples

      iex> PhoenixKit.Utils.Routes.local_path?("/admin/dashboard")
      true
      iex> PhoenixKit.Utils.Routes.local_path?("//evil.com")
      false
      iex> PhoenixKit.Utils.Routes.local_path?("https://evil.com")
      false
      iex> PhoenixKit.Utils.Routes.local_path?("/\\t/evil.com")
      false

  """
  @spec local_path?(term()) :: boolean()
  def local_path?(path) when is_binary(path) do
    String.starts_with?(path, "/") and
      not String.starts_with?(path, "//") and
      not String.starts_with?(path, "/\\") and
      not contains_control_char?(path)
  end

  def local_path?(_), do: false

  @doc false
  # A path safe to use as a link or a redirect.
  #
  # ASCII controls are removed first: a browser drops tab, CR and LF, so
  # `/\t/evil.com` is the off-site link `//evil.com`. A leading run of `/`
  # and `\` (which browsers also read as `/`) then collapses to one `/`.
  # What is still not a local path — a scheme, a bare host — is `/`.
  @spec safe_local_path(term()) :: String.t()
  def safe_local_path(path) when is_binary(path) do
    path =
      path
      |> strip_ascii_controls()
      |> String.replace(~r{\A[/\\]+}, "/")

    if local_path?(path), do: path, else: "/"
  end

  def safe_local_path(_), do: "/"

  # ASCII control chars (C0 + DEL). Checked bytewise: a control char is
  # single-byte in UTF-8 and can never appear inside a multi-byte sequence.
  defp contains_control_char?(path) do
    path
    |> :binary.bin_to_list()
    |> Enum.any?(fn byte -> byte <= 0x1F or byte == 0x7F end)
  end

  defp strip_ascii_controls(path) do
    for <<byte <- path>>, byte > 0x1F and byte != 0x7F, into: <<>>, do: <<byte>>
  end

  @doc """
  Resolves where to send a user once they are signed in and confirmed.

  Takes candidate destinations in priority order (e.g. a `?return_to=` param,
  then the session's `user_return_to`) and returns the first that passes
  `local_path?/1`. Falls back to the `after_login_path` setting, then to
  core's own guaranteed landing, `/admin`.

  The setting is validated as a local path when saved, but is re-guarded here
  so a hand-edited DB row can't turn a post-auth redirect into an open
  redirect. Single source of truth for the post-auth landing page — used by
  the login flow (`signed_in_path/1`) and by both confirmation LiveViews.

  ## Options

    * `:context` — the `conn`/`socket` the redirect is being built for. **Pass
      it wherever one is at hand.** `"/"` is the host's home page and core
      declares no route for it; with a context the tail of the chain is probed
      with `routable?/2` and, when the host really has no `/`, handed to
      `safe_destination/2`, which can then pick the *best* destination for this
      subject instead of merely a safe one. Without a context the tail is
      `path("/admin")` — still safe, just less specific.
    * `:scope` — the subject, forwarded to `safe_destination/2` for that last
      step. Only consulted when a `:context` is present.

  The context-less tail is `path("/admin")` and deliberately **not**
  `safe_destination(nil, opts)`: with no scope to go on that call runs the
  ANONYMOUS chain and terminates on `/users/log-in`, whose `on_mount` bounces
  an authenticated visitor straight back through here — the "core-owned
  destination" guarantee would survive exactly one hop. `/admin` is scope-blind
  on purpose: core declares it unconditionally and admits every authenticated
  visitor, so it cannot bounce anyone.

  ## Examples

      iex> PhoenixKit.Utils.Routes.post_auth_path(["/checkout"])
      "/checkout"

  With nothing usable to go on the chain lands on core's guaranteed landing.
  Its exact shape depends on the host's mount prefix and the language settings,
  so these read as comparisons rather than literals — they asserted `"/"` back
  when the tail was the host's unowned home page:

      iex> alias PhoenixKit.Utils.Routes
      iex> Routes.post_auth_path(["https://evil.com", nil]) == Routes.path("/admin")
      true

      iex> alias PhoenixKit.Utils.Routes
      iex> Routes.post_auth_path(["/users/log-out"]) == Routes.path("/admin")
      true

  """
  @spec post_auth_path([term()], keyword()) :: String.t()
  def post_auth_path(candidates \\ [], opts \\ [])
      when is_list(candidates) and is_list(opts) do
    Enum.find(candidates, &usable_candidate?/1) || home_after_auth(opts)
  end

  defp home_after_auth(opts) do
    # An administrator's explicit `after_login_path` is honoured as given — the
    # same rule as before, deliberately NOT routability-probed. It names a page
    # in the host's application, and silently ignoring it because this router
    # cannot see that page would break the setting rather than protect it.
    #
    # The home page is the opposite case: nobody chose it, core named it, and it
    # is the one destination core has no way to declare. So it is only used
    # where the host proves it exists — both shapes, see `home_candidates/0` —
    # and a core-owned landing takes over where it does not.
    after_login_setting() || home_or_core_landing(Keyword.get(opts, :context), opts)
  end

  # No context, so nothing can be probed: hand back the landing core declares
  # unconditionally instead of synthesizing the host's `"/"`, which 404s on
  # every install that never declared a root route.
  #
  # Scope-blind ON PURPOSE. Delegating to `safe_destination(nil, opts)` looks
  # tidier and is wrong: with no scope that call runs the ANONYMOUS chain and
  # terminates on `/users/log-in`, an auth page, which bounces an authenticated
  # visitor straight back through `post_auth_path/2` — the one-hop loop
  # described in that function's `@doc`. `/admin` admits every authenticated
  # visitor and simply renders for them, so it is safe to return without
  # knowing who is asking.
  defp home_or_core_landing(nil, _opts), do: path("/admin")

  defp home_or_core_landing(context, opts) do
    found =
      home_candidates()
      |> Stream.map(& &1.())
      |> Enum.find(&admissible_candidate?(context, &1, false))

    found || safe_destination(context, scope: Keyword.get(opts, :scope))
  end

  # A candidate carries the same two requirements as the setting: local, and
  # not a page that bounces an authenticated visitor. The candidates are the
  # LESS trusted of the two — `?return_to=` is whatever a link contained — so
  # `?return_to=/users/log-out` on any auth link would otherwise sign the user
  # back out the instant they signed in.
  defp usable_candidate?(path), do: local_path?(path) and not auth_page?(path)

  @typedoc """
  The request a redirect is being built for. The application's router is read
  from it, which is how `routable?/2` works. `nil` is accepted — it simply
  makes every candidate fail closed, so the chain lands on a core-owned page.
  """
  @type request_context :: Plug.Conn.t() | Phoenix.LiveView.Socket.t() | nil

  @doc """
  Resolves where to send a visitor that core is *allowed* to send them.

  Replaces every hardcoded `"/"` / `Routes.path("/")` destination in core.
  `Routes.path("/")` emits a locale-prefixed root (`/en`); the route that would
  serve it belongs to the host application, which core cannot declare, so on a
  host that never declared one every such redirect 404s.

  ## The chain

  Authenticated (`opts[:scope]` passes `Scope.authenticated?/1`):

    1. `:return_to` — the untrusted explicit destination
    2. `/admin`, when `Scope.can_access_admin_area?/1` and `:skip_admin` is not set
    3. `/dashboard`
    4. the `after_login_path` setting
    5. the host's home page — `path("/")`, then `"/"`

  Anonymous:

    1. the `main_page_path` setting, when set and still resolvable
    2. the host's home page — `path("/")`, then `"/"`

  Every candidate must be a local path (`local_path?/1`), not an auth page
  (`auth_page?/1`), **and actually routable** (`routable?/2`). Under
  `:skip_admin` it must additionally not be an admin-area path
  (`admin_area_path?/1`) — see the option below.

  The home page is a candidate like any other, and only like any other. It is
  the one destination in this whole mechanism that core cannot declare, so it
  is used exactly where the host proves it declared it, and skipped silently
  everywhere else. Dropping it entirely would have been a silent regression for
  every already-working install, where logging out has always landed on the
  site home.

  Both shapes are offered, locale-prefixed first, because a multilingual host
  may declare either or both — see `home_candidates/0`. The prefixed form is
  what the eleven original call sites emitted; the defect was that they emitted
  it *unprobed*, not that they named it.

  When nothing survives, the terminal is core's own: `/admin` for any
  authenticated visitor, `/users/log-in` for an anonymous one. The terminal
  follows authentication rather than being a single page, because
  `/users/log-in` bounces a signed-in visitor straight back out again —
  terminating an authenticated chain there would hand the decision to
  `post_auth_path/2`, one hop later.

  ## Options

    * `:scope` — `%PhoenixKit.Users.Auth.Scope{}` or `nil`. **Pass it
      explicitly.** Several call sites run on pipelines that never assign a
      scope, and full logout still carries the just-logged-out user in
      `conn.assigns` after the session has been cleared, so inferring it here
      would answer "authenticated" about someone who no longer is.
    * `:return_to` — a candidate path, or a list of them in priority order.
      Honoured on the authenticated chain only: an anonymous pending
      destination belongs in the `user_return_to` session key, not in a
      redirect.
    * `:skip_admin` — the caller is *rejecting* this visitor from the admin
      area. It suppresses step 2 **and drops every remaining candidate that
      resolves into the admin area** (`admin_area_path?/1`), whichever step
      produced it — a `:return_to`, or an `after_login_path` an operator
      pointed at `/admin/users`. Suppressing only step 2 was not enough: on a
      host with `user_dashboard_enabled: false` the setting was the first
      candidate left standing, it is routable, and handing it back re-entered
      the same gate that had just refused the visitor — a candidate always won,
      the terminal was never reached, and the browser gave up with
      `ERR_TOO_MANY_REDIRECTS`.

      The terminal is deliberately NOT filtered: it is the `/admin` index,
      which the gate admits every authenticated visitor to, so arriving there
      is a render rather than a second bounce. That asymmetry is the whole
      point — the chain has somewhere to end.

  ## The invariant

  Every value returned is either a path the caller supplied, an administrator
  configured, or one of the two shapes of the host's own home page — **each
  proven to resolve in the router** — or one of the two landings core declares
  itself. There is no third branch, and nothing is ever returned unprobed
  except those two landings, which core declares and permits unconditionally.

  `path("/")`, the locale-prefixed root that started all this, is therefore
  still a candidate — it simply may no longer be *synthesized*. That distinction
  is the fix: the eleven original call sites returned it without asking whether
  it resolved, which is why it 404'd.

  The invariant used to be "every candidate was probed, terminals included",
  because core could promise nothing about its own pages: `/dashboard` is
  compiled out by `user_dashboard_enabled: false`, and `/admin` used to reject
  an authenticated visitor who held no admin rights. Neither is true of the
  terminals any more:

    * `/admin` is declared unconditionally by the admin index route and, since
      `:phoenix_kit_ensure_admin` exempts that one view from its permission
      checks (`PhoenixKitWeb.Users.Auth.landing_view?/1`), admits every
      authenticated visitor — one who holds no rights is greeted and shown
      nothing else. So it can neither 404 nor bounce.
    * `/users/log-in` is declared unconditionally too, by the public auth
      surface. That is a **separate** fact from the `/admin` decision: it rests
      on `generate_public_live_routes/1` in `PhoenixKitWeb.Integration`, not on
      anything the admin area does, and it holds independently of it.

  So the invariant is now: **the chain ends at a path core declares
  unconditionally and permits unconditionally.** The terminal is still handed
  to `routable?/2`, but only as a diagnostic — the arm is returned either way,
  and the probe exists to name a misconfigured install in the log instead of
  letting it surface as a mystery 404. See `terminal/2`.

  That invariant is about the TERMINAL, and stating it was not enough to make
  the chain terminate. A candidate that wins is returned instead of the
  terminal, so under `:skip_admin` — the rejection path — the candidates are
  held to the weaker fact the caller actually needs: **no candidate may be an
  admin-area path.** Otherwise the resolver can answer with the very kind of
  page the visitor was just refused, the gate refuses it again, and the
  identical computation runs forever without ever reaching the terminal it was
  promised. With the filter in place a `skip_admin` resolution is either a
  non-admin path proven routable in this router, or the `/admin` index — and
  the index admits everyone, so the next hop renders.

  The authenticated terminal is not an auth page: `/users/log-in` redirects an
  authenticated visitor through `post_auth_path/2`, which re-enters this
  function, so using it there is an infinite redirect rather than a fallback.
  """
  @spec safe_destination(request_context(), keyword()) :: String.t()
  def safe_destination(context, opts \\ []) do
    scope = Keyword.get(opts, :scope)
    authenticated? = Scope.authenticated?(scope)
    skip_admin? = Keyword.get(opts, :skip_admin, false)
    admin? = not skip_admin? and Scope.can_access_admin_area?(scope)

    candidates =
      if authenticated? do
        authenticated_candidates(opts, admin?)
      else
        anonymous_candidates()
      end

    found =
      candidates
      # Lazily: candidates are thunks so the settings read at the tail of the
      # chain never happens for a visitor the earlier steps already placed.
      |> Stream.map(& &1.())
      |> Enum.find(&admissible_candidate?(context, &1, skip_admin?))

    found || terminal(context, authenticated?)
  end

  defp authenticated_candidates(opts, admin?) do
    explicit = Enum.map(List.wrap(Keyword.get(opts, :return_to)), fn c -> fn -> c end end)

    explicit ++
      [
        fn -> if admin?, do: path("/admin") end,
        # A CANDIDATE, not the terminal. `/dashboard` is still conditionally
        # compiled by the host router (`user_dashboard_enabled`, whose
        # deprecation stands), so it is probed with `routable?/2` like any
        # other candidate rather than assumed. Where the host compiled it out
        # the chain simply moves on — nothing below depends on it any more.
        fn -> path("/dashboard") end,
        fn -> setting_candidate("after_login_path") end
      ] ++ home_candidates()
  end

  defp anonymous_candidates do
    [fn -> main_page_path() end] ++ home_candidates()
  end

  # The host's home page, in the two shapes core can name it by, most specific
  # first. NEITHER is synthesized blind — both go through
  # `admissible_candidate?/3` like every other candidate, and that probe is the
  # whole difference from the defect this module was written for: the eleven
  # call sites emitted `path("/")` UNPROBED, so it 404'd on every host that
  # never declared a locale-prefixed root.
  #
  # Probed, `path("/")` is simply the BETTER of the two wherever the host did
  # declare one — which is the setup core's own release notes have been asking
  # hosts for. Dropping it left a real regression on those hosts: a logout, a
  # maintenance eject or a password-reset failure used to land on `/et` and now
  # landed on `/`, silently switching the visitor's language — or, where the
  # host declared ONLY the locale-prefixed root, fell past the home page
  # entirely and terminated on `/users/log-in`.
  #
  # It collapses to `"/"` whenever no locale prefix applies (a single-language
  # install, or the default language configured prefixless); the second element
  # is dropped then rather than probing the same path twice. Under a mount
  # prefix a multilingual site yields `/phoenix_kit/en`, which a host may
  # declare as its localized landing — the probe decides.
  #
  # The bare mount point is never offered. On a single-language site under
  # `url_prefix: "/phoenix_kit"`, `path("/")` is `/phoenix_kit/` itself — core's
  # own mount, not anybody's home — and the probe cannot be trusted to refuse
  # it: a host with a catch-all such as `get "/:username"` routes `/phoenix_kit`
  # like any other segment, so a logout landed on the host's "no such user"
  # page instead of its home.
  defp home_candidates do
    case path("/") do
      "/" -> [fn -> "/" end]
      root -> if bare_mount?(root), do: [fn -> "/" end], else: [fn -> root end, fn -> "/" end]
    end
  end

  # `path("/")` emits the mount with a trailing slash (`/phoenix_kit/`), and the
  # router matches it either way.
  defp bare_mount?(path), do: String.trim_trailing(path, "/") == prefix_base()

  @doc """
  The host's own home page, localized — for a plain navigation link (the
  admin header's project-title link), not a redirect chain.

  Deliberately NOT `path("/", locale: locale)`. That function's `"/"` is core's
  OWN mount point — under `url_prefix: "/phoenix_kit"` it is
  `/phoenix_kit/ru`, which is where CORE lives, not where the host's home page
  is. `home_candidates/0` above treats it as a candidate for exactly that
  reason — a multilingual host is free to also declare a route matching core's
  mount+locale shape — but a plain "go home" link means the host's own root,
  independent of wherever core happens to be mounted, so the candidate here is
  built directly from `locale` rather than through `path/2`:

    1. `"/" <> locale` — the host's home page in the visitor's language, e.g.
       `/ru`. Tried first: a visitor reading the admin area in a non-default
       language is kept in it.
    2. `"/"` — the host's unlocalized home. The unconditional fallback, same
       as the hardcoded `href="/"` every admin page carried before #843 — so a
       host that never declared a `/:locale` scope sees no regression.

  Neither is emitted unprobed: `routable?/2` gates the first, same rule #685
  put on every other core-owned link. The second is not re-probed — it is the
  fallback of last resort, exactly as unconditional as it was before this
  function existed.

  `context` is the `conn` or `socket` the link is being rendered for;
  `nil` fails every probe closed and returns `"/"`.
  """
  @spec home_path(request_context(), String.t() | nil) :: String.t()
  def home_path(context, locale) do
    # The prefixless-primary rule applies here as everywhere else a locale
    # segment is emitted: the default language on a
    # `default_language_no_prefix: true` site lives at `/`, not `/en`.
    candidates =
      if is_binary(locale) and not prefixless_locale?(locale),
        do: ["/" <> locale, "/"],
        else: ["/"]

    Enum.find(candidates, &routable?(context, &1)) || List.last(candidates)
  end

  # The terminal follows AUTHENTICATION, not the admin flag: sending a signed-in
  # visitor to `/users/log-in` would bounce them straight back — that page
  # redirects an authenticated visitor through `post_auth_path/2`, which
  # re-enters this function, so an auth page as an authenticated terminal is an
  # infinite redirect, not a fallback.
  #
  # Both arms are ASSERTED rather than chosen, because each is a path core
  # declares unconditionally AND permits unconditionally:
  #
  #   * `/admin` — the admin index route is declared unconditionally, and
  #     `:phoenix_kit_ensure_admin` exempts that one view from both of its
  #     permission checks (`PhoenixKitWeb.Users.Auth.landing_view?/1`), so every
  #     authenticated visitor may open it; one holding no rights is greeted and
  #     shown nothing else.
  #
  #     This is why there is no longer an `admin?` gate here. The previous
  #     version gated every /admin arm on it, and had to: an unconditional
  #     /admin arm looped, because the admin guard bounced a non-admin back
  #     through `safe_destination/2` with `skip_admin: true` and got the same
  #     arm again. /admin no longer rejects an authenticated visitor, so THIS
  #     ARM has nothing left to bounce off and nothing left to loop.
  #
  #     That is a statement about the terminal and nothing else — it was once
  #     written as though it settled the whole function, and it did not. A
  #     candidate that resolves is returned INSTEAD of the terminal, so an
  #     admin-area candidate reproduced the very loop this arm had been cleared
  #     of: the guard bounced the visitor back with `skip_admin: true`, the
  #     candidate won again, and the terminal was never reached. Candidates
  #     carry their own rule, in `admissible_candidate?/3`: under `skip_admin`
  #     none of them may be an admin path. Only then is the terminal the one
  #     admin path the resolver can produce on that path, and only then does
  #     "nothing left to loop" describe the function rather than this line.
  #
  #     (`skip_admin` also suppresses the /admin CANDIDATE above — that one is a
  #     preference between two pages the visitor may open, not a permission
  #     check.)
  #
  #   * `/users/log-in` — licensed by a DIFFERENT fact: the public auth surface
  #     (`generate_public_live_routes/1` in `PhoenixKitWeb.Integration`)
  #     declares it unconditionally. That holds independently of anything the
  #     admin area does, and would still hold if the /admin decision were
  #     reversed.
  #
  # The trailing bare `"/"` arm went with them. It was there because neither
  # core landing could be promised — and it is the one destination core cannot
  # promise either, since the route belongs to the host.
  #
  # `routable?/2` is still consulted, but only as a DIAGNOSTIC: the arm is
  # returned either way. See `unreachable_terminal/3`.
  defp terminal(context, authenticated?) do
    arm = if authenticated?, do: path("/admin"), else: path("/users/log-in")

    unreachable_terminal(context, authenticated?, arm)

    arm
  end

  # Core's own landing does not resolve in this host's router. After the two
  # guarantees above that means the install is misconfigured rather than merely
  # minimal — typically `phoenix_kit_routes()` mounted at a prefix that
  # disagrees with `config :phoenix_kit, url_prefix:`. A 404 is unavoidable at
  # that point, so the value of this branch is that the cause is named in the
  # log rather than reaching an operator as "some users get a 404 after logging
  # in".
  #
  # Silent when the router cannot be determined at all (no context, a conn
  # before dispatch, a socket not mounted at the router): `routable?/2` fails
  # closed there by design, and "nothing to ask" is not evidence of a
  # misconfiguration.
  defp unreachable_terminal(context, authenticated?, arm) do
    if router_for(context) && not routable?(context, arm) do
      Logger.error("""
      PhoenixKit's guaranteed landing for \
      #{if authenticated?, do: "an authenticated", else: "an anonymous"} visitor \
      — #{arm} — does not resolve in this application's router. It is being used \
      anyway, and it will 404.

      Core declares that route unconditionally, so a router that cannot match it \
      is misconfigured rather than minimal. Check that `phoenix_kit_routes()` is \
      mounted at the prefix `config :phoenix_kit, url_prefix:` names.\
      """)
    end

    :ok
  end

  # A candidate has to be usable and routable — and, on the rejection path,
  # admissible for a visitor who was just refused the admin area.
  #
  # Routability is necessary but NOT sufficient there. `/admin/users` resolves
  # perfectly well; the visitor simply may not open it, and `:phoenix_kit_ensure_admin`
  # answers that by calling straight back into this function with the same
  # arguments. Probing only `routable?/2` is what let an `after_login_path`
  # inside the admin area loop forever on a host with no `/dashboard` route.
  #
  # This is a PATH test rather than a permission one, deliberately. Asking
  # `PhoenixKitWeb.Users.Auth.can_access_admin_view?/2` would answer the finer
  # question — "may THIS scope open THAT page" — at three costs this module
  # cannot pay: a call from `PhoenixKit.*` into `PhoenixKitWeb.*`, which is the
  # wrong direction (`PhoenixKitWeb.Users.Auth` already depends on this module,
  # so the two would be mutually recursive); a path→LiveView resolution that
  # only works when a router is readable, while `safe_destination/2` is
  # documented to work with `context: nil`; and a verdict that varies with
  # permissions, module enablement and settings, so termination would rest on
  # a computation rather than on the shape of the value. The categorical
  # version needs none of that: under `skip_admin` no candidate is ever an
  # admin path, so the only admin path the resolver can return is the terminal,
  # which admits everyone. Termination by construction.
  defp admissible_candidate?(context, candidate, true) do
    not admin_area_path?(candidate) and routable_candidate?(context, candidate)
  end

  defp admissible_candidate?(context, candidate, false) do
    routable_candidate?(context, candidate)
  end

  @doc """
  The kit's URL prefix as a path base: `""` when the kit is mounted at the
  root (`url_prefix` `"/"` or `""`), the prefix without a trailing slash
  otherwise — so `prefix_base() <> "/access"` is a path in both cases.
  """
  @spec prefix_base() :: String.t()
  def prefix_base do
    case Config.get_url_prefix() do
      prefix when prefix in ["", "/"] -> ""
      prefix -> String.trim_trailing(prefix, "/")
    end
  end

  @doc """
  Whether a REAL URL lands in PhoenixKit's admin area.

  Not the same question as the argument to `path/1` answers. `path/1` takes the
  canonical, unprefixed, unlocalized shape (`"/admin/users"`); this takes the
  other shape — a value an operator typed into a setting, a `?return_to=`, an
  HTTP referer — already wearing the host's mount prefix and, on a multilingual
  site, a locale segment (`/phoenix_kit/et/admin/users`). So the path is
  un-built the way `path/1` builds it: drop the configured `url_prefix`, allow
  one leading segment for the locale, and compare the remainder by **segment**
  against `PhoenixKit.Config.get_admin_path/0`.

  Two properties that matter to callers:

    * It reads the **configured** admin segment, so it keeps working on a host
      that set `config :phoenix_kit, admin_path:`. Hand-rolling
      `String.contains?(path, "/admin/")` does not, and it also claims
      `/administrators` and a host's own page at `/shop/admin`.
    * It is **over-strict on purpose**, exactly as `auth_page?/1` is: a host
      page at `/shop/admin` is reported as admin-area. Refusing one legitimate
      path is a better failure than the alternatives this guards — for core's
      own resolver, an unbounded redirect loop; for a caller allowlisting a
      client-supplied return path, an open redirect.

  ## For module packages

  This is the supported way to ask the question. A package that allowlists a
  redirect target (a `_live_referer`, a `?return_to=`) should pair it with
  `local_path?/1`, which is what rejects `//evil.com`, `/\\evil.com` and ASCII
  control characters:

      if Routes.local_path?(path) and Routes.admin_area_path?(path) do
        path
      end

  Order matters only for readability — neither implies the other.
  `admin_area_path?/1` is about WHERE a path points; `local_path?/1` is about
  whether it points off-site at all.

  ## Examples

      iex> PhoenixKit.Utils.Routes.admin_area_path?("/phoenix_kit/admin/users")
      true

      iex> PhoenixKit.Utils.Routes.admin_area_path?("/phoenix_kit/et/admin/users")
      true

      iex> PhoenixKit.Utils.Routes.admin_area_path?("/phoenix_kit/users/log-in")
      false

  """
  @spec admin_area_path?(term()) :: boolean()
  def admin_area_path?(candidate) when is_binary(candidate) do
    # The CONFIGURED segment, not the canonical `"admin"` — this predicate reads
    # real URLs (a `?return_to=`, an `after_login_path` an operator typed), and
    # on a host that renamed the admin area those wear the new name. Comparing
    # against `"admin"` there would leave the loop guard matching nothing, which
    # is the one failure this function exists to prevent.
    admin = String.trim_leading(Config.get_admin_path(), "/")

    segments =
      candidate
      |> path_only()
      |> strip_url_prefix()
      |> String.split("/", trim: true)

    match?([^admin | _], segments) or match?([_locale, ^admin | _], segments)
  end

  def admin_area_path?(_candidate), do: false

  @doc """
  Whether a REAL path (mount prefix and locale segment included, as a page's
  `current_path` is) is one of PhoenixKit's own pages rather than one of the
  host application's.

  With a mount prefix, it is exactly the paths under it (a whole segment:
  `/phoenix_kit?x=1` is, `/phoenix_kitn` is not). Mounted at the root, the kit
  can tell apart only its admin area (`admin_area_path?/1`) and its account
  pages: `/users/...`, `/dashboard/...`, `/profile/...` and
  `/notifications/...`, with or without the segment of a language the site
  serves in front.

  What it answers matters wherever a path is rebuilt for another language: the
  kit's own pages take their language from the URL's locale segment alone (the
  locale plug derives none from the host or the session), while a host page
  may be served without one.

      iex> PhoenixKit.Utils.Routes.kit_path?("/phoenix_kit/admin/users")
      true

      iex> PhoenixKit.Utils.Routes.kit_path?("/masinad")
      false

  """
  @spec kit_path?(term()) :: boolean()
  def kit_path?(path) when is_binary(path) do
    case prefix_base() do
      "" ->
        admin_area_path?(path) or root_kit_page?(path)

      base ->
        path == base or String.starts_with?(path, [base <> "/", base <> "?", base <> "#"])
    end
  end

  def kit_path?(_path), do: false

  @root_kit_segments ~w(users dashboard profile notifications)

  defp served_segment?(segment), do: segment in switchable_locale_codes(nil)

  defp root_kit_page?(path) do
    case path |> path_only() |> String.split("/", trim: true) do
      [segment | _] when segment in @root_kit_segments -> true
      [locale, segment | _] when segment in @root_kit_segments -> served_segment?(locale)
      _ -> false
    end
  end

  # Mirrors the `base_path` computation in `path/1`: a `url_prefix` of `"/"`
  # contributes no segment at all, anything else is a literal leading segment.
  defp strip_url_prefix(path) do
    prefix = Config.get_url_prefix()

    cond do
      prefix == "/" -> path
      path == prefix -> "/"
      String.starts_with?(path, prefix <> "/") -> String.replace_prefix(path, prefix, "")
      true -> path
    end
  end

  defp routable_candidate?(context, candidate) do
    usable_candidate?(candidate) and routable?(context, candidate)
  end

  # Raw setting read. Deliberately NOT `after_login_path/0`, which substitutes
  # `"/"` when the setting is blank or unsafe — that would smuggle the unowned
  # root back into the chain as a value core synthesized rather than one an
  # administrator chose.
  defp setting_candidate(key) do
    case key |> PhoenixKit.Settings.get_setting_cached("") |> to_string() |> String.trim() do
      "" -> nil
      value -> value
    end
  end

  @doc """
  The configured site main page, or `nil` when unset or unusable.

  `nil` rather than `"/"` is deliberate: an unset setting means "nobody chose",
  and `safe_destination/2` probes `"/"` on its own as the *last* candidate. A
  `"/"` default here would instead assert it as the administrator's
  first-priority choice — ahead of everything, on a host that may not route it.

  The setting is validated as a local path when saved and re-guarded here on
  read, so a hand-edited DB row can't turn it into an open redirect.
  """
  @spec main_page_path() :: String.t() | nil
  def main_page_path do
    case setting_candidate("main_page_path") do
      nil -> nil
      value -> if usable_candidate?(value), do: value, else: nil
    end
  end

  @doc """
  Where the "Settings" entry in the user menu should point.

  Core's own account page, `/profile/settings`, unless an operator set
  `user_settings_path` — the escape hatch for a host that wants to own the
  account UI. Every user-facing link to the settings page resolves through
  here, so pointing one setting at a host page moves all of them at once.

  Replaces the older `/dashboard/settings`, which tied the account UI to the
  user dashboard that hosts can compile out (`user_dashboard_enabled`).

  The override is validated as a local path when saved and re-guarded here on
  read — same `usable_candidate?/1` check as `main_page_path/0` and
  `after_login_path` — so a hand-edited DB row cannot turn a menu entry into
  an off-site link, or into `/users/log-out`, silently converting every
  "Settings" link into a sign-out link. An override names the host's own
  page in **served form** — the shape a browser actually requests, e.g.
  `/crm/settings`, or `/phoenix_kit/profile/settings` for core's own page
  reached through a mount prefix — and gets only a locale segment inserted
  into it, via `localize_served_path/2`, so it moves with the visitor's
  language exactly like `/profile/settings` does. It does NOT go through
  `path/2`: that function's job is to build a served path FROM a canonical
  one by adding both the mount prefix and the locale, and an override is
  already served — running it through `path/2` a second time would add the
  mount prefix again, in front of a path that may not even be mounted under
  it (a host page is normally reached at its own root, not underneath
  `url_prefix`).

  ## Options

    * `:locale` — locale segment for the built-in path, as `path/2` takes it.
      Applied to an override too, via `localize_served_path/2`.
    * `:tab` — a tab of core's page (`"sessions"`, `"security"`), for a link
      that should land where the reader acts on it (a sign-in notice opens the
      list of sessions). Ignored under an override: core cannot know how the
      host's page is divided, so the link goes to that page itself. A tab the
      reader is not offered falls back to the first tab on the page.

  ## Examples

      iex> PhoenixKit.Utils.Routes.user_settings_path()
      "/phoenix_kit/profile/settings"

      iex> PhoenixKit.Utils.Routes.user_settings_path(tab: "sessions")
      "/phoenix_kit/profile/settings/sessions"

  """
  @spec user_settings_path(keyword()) :: String.t()
  def user_settings_path(opts \\ []) do
    {tab, opts} = Keyword.pop(opts, :tab)
    builtin = if is_binary(tab), do: "/profile/settings/" <> tab, else: "/profile/settings"

    case setting_candidate("user_settings_path") do
      nil ->
        path(builtin, opts)

      value ->
        if usable_candidate?(value),
          do: localize_served_path(value, opts),
          else: path(builtin, opts)
    end
  end

  @doc """
  Inserts a locale segment into an already-served path, without touching
  `url_prefix`.

  For a path a host administrator typed in — an override setting, not
  something core builds from a canonical `/foo` via `path/2`. Such a path is
  already in served form: it might sit under core's mount prefix (an
  operator pointed the setting back at one of core's own pages) or it might
  not (the common case — a page the HOST serves at its own root). `path/2`
  cannot tell those apart; it always adds `url_prefix`, which is correct for
  a canonical path and wrong for a served one — pointing `user_settings_path`
  at a host's `/crm/settings` used to come back as
  `/phoenix_kit/en/crm/settings`, nesting the host's own page under core's
  mount point.

  This inserts *only* the locale segment, and only where it is safe to:

    * If `served_path` starts with `url_prefix`, the segment goes right after
      it — the same position `path/2` would put it in for a canonical path,
      so an override pointed back at one of core's own pages (e.g.
      `/phoenix_kit/profile/settings`) localizes identically to the default.
    * Otherwise the segment goes at the very front. `url_prefix` is never
      added — the path is the host's own, mounted independently of core.
    * A `served_path` whose relevant leading segment already matches an
      enabled locale code is returned unchanged, so re-running this on an
      already-localized override (or switching locales without re-reading
      the setting) cannot stack segments.
    * The default locale on a `default_language_no_prefix: true` site is
      never inserted, matching `path/2`'s own primary-prefixless rule.

  `opts` takes `:locale` exactly as `path/2` does.
  """
  @spec localize_served_path(String.t(), keyword()) :: String.t()
  def localize_served_path(served_path, opts \\ []) when is_binary(served_path) do
    case resolve_locale(opts) do
      :none -> served_path
      locale -> insert_locale_segment(served_path, locale)
    end
  end

  defp insert_locale_segment(served_path, locale) do
    if prefixless_locale?(locale) do
      served_path
    else
      {prefix, rest} = split_served_prefix(served_path)

      if served_locale_segment?(rest) do
        served_path
      else
        prefix <> locale_prefixed_path("", locale, if(rest == "", do: "/", else: rest))
      end
    end
  end

  # Mirrors `strip_url_prefix/1`, but returns the split pair instead of just
  # the remainder — `insert_locale_segment/2` needs the prefix back to put it
  # ahead of the locale segment it inserts.
  defp split_served_prefix(served_path) do
    prefix = Config.get_url_prefix()

    cond do
      prefix in ["", "/"] ->
        {"", served_path}

      served_path == prefix ->
        {prefix, ""}

      String.starts_with?(served_path, prefix <> "/") ->
        {prefix, String.replace_prefix(served_path, prefix, "")}

      true ->
        {"", served_path}
    end
  end

  # Whether the leading segment of a served path (after `url_prefix` has been
  # split off) is already a locale this site recognises. Deliberately the
  # enabled set. An explicit current locale is only added when switching away
  # from a page whose locale may have since been disabled.
  defp served_locale_segment?(rest_path) do
    case String.split(rest_path, "/", parts: 3) do
      ["", segment | _] -> segment in enabled_locale_codes_with_base()
      _ -> false
    end
  end

  defp enabled_locale_codes_with_base do
    codes =
      if Code.ensure_loaded?(Languages) and
           function_exported?(Languages, :enabled_locale_codes, 0) do
        Languages.enabled_locale_codes()
      else
        []
      end

    codes
    |> Enum.flat_map(&locale_spellings/1)
    |> Enum.uniq()
  end

  @doc """
  `user_settings_path/1` with the locale taken from `assigns`.

  Same relationship to `user_settings_path/1` as `locale_aware_path/2` has to
  `path/2` — for templates that hold the current locale in assigns rather than
  a keyword list.
  """
  @spec locale_aware_user_settings_path(map()) :: String.t()
  def locale_aware_user_settings_path(assigns) do
    locale =
      assigns[:current_locale_base] ||
        DialectMapper.extract_base(assigns[:current_locale] || Config.default_locale())

    user_settings_path(locale: locale)
  end

  @doc """
  The current page's path, under a different locale.

  What the language switcher links to. Strips whatever locale segment the path
  already carries and rebuilds it for `locale`, so switching twice cannot stack
  prefixes.

  ## The bug this replaces

  Three near-copies of this lived in `AdminNav`, `LayoutWrapper` and
  `UserDashboardNav`, and each decided differently which leading segment counted
  as a locale worth removing:

    * two of them tested membership of an *enabled-codes* list, while the
      dropdown beside them was populated from `get_display_languages/0` — a
      strictly larger set. Any language the switcher offered but the module had
      not enabled was therefore not recognised on the way back out: from
      `/phoenix_kit/ja/admin`, switching to English produced
      `/phoenix_kit/en/ja/admin`, which routes nowhere.
    * the third matched by shape (a 2-character segment, or 5 with a dash),
      which strips `ja` correctly but would also eat an unrelated two-letter
      path segment and misses 3-letter codes entirely.

  The set used here is the site's enabled locale codes, including their base
  codes and the lowercase form a sibling dialect's URL carries (`en-gb` next
  to an `en-US` that `/en/` already serves), plus an explicitly supplied
  `:current_locale`. Preview defaults and disabled languages are excluded: a
  host path such as `/nl/products` keeps its first segment when Dutch is not
  served by the site.

  The target is passed to `path/2` unchanged. A full dialect is then emitted
  as the segment the site serves it under (`Languages.url_locale_segment/1`):
  `en-US` as `en` when that dialect owns `/en/`, an enabled sibling `en-GB`
  as `en-gb`. Reducing the target to its base first made those two dialects
  share one URL, and left a real `/en-gb/...` path in place so the next
  language stacked a prefix that does not route.

  `locale` may be `:none`: the same path with no locale segment at all, as a
  language's own domain serves it (a link to another domain, see
  `PhoenixKit.Handoff`).

  ## Options

    * `:current_locale` — the locale the page is being viewed in. Included in
      the strip set, so an active locale is removed even if it has since been
      disabled.
    * `:prefix` — `false` to build a link to one of the **host's** pages, which
      live outside the kit's `url_prefix`. The path is taken as it is (no mount
      prefix is split off or added, no admin or reserved-path handling); only
      the locale logic applies: the leading locale segment is replaced, and the
      primary language gets none when the site serves it prefixless. Default
      `true`, a kit path.

          Routes.locale_switch_path("/masinad", "ru")                  # "/phoenix_kit/ru/masinad"
          Routes.locale_switch_path("/masinad", "ru", prefix: false)   # "/ru/masinad"
          Routes.locale_switch_path("/ru/masinad", "et", prefix: false) # "/et/masinad" ("/masinad" when et is a prefixless primary)
  """
  @spec locale_switch_path(String.t() | nil, String.t() | :none, keyword()) :: String.t()
  def locale_switch_path(current_path, locale, opts \\ []) do
    if Keyword.get(opts, :prefix, true) == false do
      current_path
      |> Kernel.||("")
      |> rooted()
      |> strip_locale_segment(opts[:current_locale])
      |> then(&build_path_with_locale("", &1, resolve_locale(locale: locale)))
    else
      {_prefix, rest} = split_page_prefix(current_path || "")

      rest
      |> strip_locale_segment(opts[:current_locale])
      |> path(locale: locale)
    end
  end

  @doc """
  A page's own path (what a host or a module gave for it, mount prefix and query included) as the
  domain of `locale` serves it: the leading segment of `locale`'s own, after the mount prefix when
  the path has one, is removed, because that domain carries the language. Anything else is left
  as it is: the segment of another language, a segment that is not the leading one
  (`/blog/de/...`), a path outside the mount prefix (`/de/docs` stays a path of its own; no
  prefix is added). Only the leading segment goes: `/de/de/x` is `/de/x`.

  `locale`'s own segments are its base code (`de`) and the segment the site serves it under
  (`Languages.url_locale_segment/1`), compared without regard to case. For a dialect beside a
  sibling of the same base (`en-GB` next to `en-US`) the base code is still one of them: `/en/`
  is `en-US`'s URL, but a path given for `en-GB` that carries it is `en-GB`'s page. A path that is only the
  segment becomes the root (`/de?x=1` is `/?x=1`). What follows a removed segment starts with
  exactly one slash (`/de//host` is `/host`, never `//host`, a link to another host). A path left
  as it is gets no such repair, so whoever uses the result as a link still checks it
  (`PhoenixKit.Handoff.valid_to/1`).

      Routes.domain_page_path("/phoenix_kit/de/docs/x?y=1", "de-DE")  # "/phoenix_kit/docs/x?y=1"
      Routes.domain_page_path("/de/docs/x", "de-DE")                   # "/docs/x"
      Routes.domain_page_path("/blog/de/docs/x", "de-DE")              # unchanged
  """
  @spec domain_page_path(String.t(), String.t()) :: String.t()
  def domain_page_path(page_path, locale) when is_binary(page_path) and is_binary(locale) do
    {prefix, rest} = split_page_prefix(page_path)
    own = own_locale_segments(locale)

    with [_, segment, tail] <- Regex.run(~r{\A/([^/?#]*)(.*)\z}s, rest),
         true <- String.downcase(segment) in own do
      prefix <> root_of(tail)
    else
      _ -> page_path
    end
  end

  defp own_locale_segments(locale) do
    [DialectMapper.extract_base(locale), Languages.url_locale_segment(locale)]
    |> Enum.map(&String.downcase/1)
    |> Enum.uniq()
  end

  # `{prefix, rest}` of a served path: the kit's mount prefix, when the path is under it (a whole
  # segment: `/phoenix_kit?x=1` is, `/phoenix_kitn` is not), and the rest as a path of its own
  # (`/` when nothing is left).
  defp split_page_prefix(path) do
    prefix =
      case Config.get_url_prefix() do
        "/" -> ""
        url_prefix -> url_prefix
      end

    cond do
      prefix == "" ->
        {"", rooted(path)}

      path == prefix ->
        {prefix, "/"}

      String.starts_with?(path, [prefix <> "/", prefix <> "?", prefix <> "#"]) ->
        {prefix,
         path |> binary_part(byte_size(prefix), byte_size(path) - byte_size(prefix)) |> rooted()}

      true ->
        {"", rooted(path)}
    end
  end

  defp rooted(""), do: "/"
  defp rooted("/" <> _ = path), do: path
  defp rooted(path), do: "/" <> path

  @doc """
  The language a path names in its first segment (after the mount prefix), or
  `nil` when it names none. Only languages the site serves count, so a host
  path such as `/nl/products` names none when Dutch is not served.

      Routes.path_locale("/de/admin")  # "de"
      Routes.path_locale("/admin")     # nil
  """
  @spec path_locale(String.t() | nil) :: String.t() | nil
  def path_locale(path) when is_binary(path) do
    url_prefix = Config.get_url_prefix()
    prefix = if url_prefix == "/", do: "", else: url_prefix

    case path |> String.replace_prefix(prefix, "") |> String.split(["/", "?", "#"], parts: 3) do
      ["", segment | _] -> if segment in switchable_locale_codes(nil), do: segment
      _ -> nil
    end
  end

  def path_locale(_path), do: nil

  @doc "Whether the site serves pages in `locale` (compared by base language too)."
  @spec served_locale?(String.t() | nil) :: boolean()
  def served_locale?(locale) when is_binary(locale) do
    known = switchable_locale_codes(nil)
    locale in known or DialectMapper.extract_base(locale) in known
  end

  def served_locale?(_locale), do: false

  # Drop a leading locale segment, leaving "/" when it was the whole path. The segment ends at
  # the next "/", "?" or "#": `/de?x=1` is the German root with a query.
  #
  # The result starts with exactly one slash. The path is the visitor's to shape (`/de//evil.com`
  # routes as `/:locale/*path`), and a leading run of slashes, or of backslashes (which browsers
  # read as slashes), is a link to another host (`//evil.com`) as soon as nothing is put in
  # front of it: the primary language served without a segment, the kit mounted at the root, a
  # host page (`prefix: false`). A tab, CR or LF in that run is the same link — browsers drop
  # them — so those bytes go too (`safe_local_path/1`).
  defp strip_locale_segment(path, current_locale) do
    known = switchable_locale_codes(current_locale)

    with [_, segment, rest] <- Regex.run(~r{\A/([^/?#]*)(.*)\z}s, path),
         true <- segment in known do
      root_of(rest)
    else
      _ -> path |> nonempty() |> single_root()
    end
  end

  defp root_of(rest), do: single_root("/" <> rest)

  # `//evil.com`, `/\evil.com`, `/\t/evil.com` and `///x` become a path of this site.
  defp single_root(path), do: safe_local_path(path)

  defp nonempty(""), do: "/"
  defp nonempty(path), do: path

  # Only served locales, plus the page's explicit locale to handle stale links.
  # Each code contributes the stored spelling, its base, and the lowercase
  # form (`en-GB` → `en-gb`): the locale plug accepts both cases.
  defp switchable_locale_codes(current_locale) do
    (enabled_locale_codes_with_base() ++ locale_spellings(current_locale))
    |> Enum.uniq()
  end

  defp locale_spellings(code) when is_binary(code) and code != "" do
    [code, DialectMapper.extract_base(code), String.downcase(code)]
  end

  defp locale_spellings(_code), do: []

  @doc """
  Whether `path` actually resolves to a `GET` route in the application's router.

  The router is taken from the request: `conn.private[:phoenix_router]`, set by
  the generated router before dispatch, or `socket.router`, set when the
  LiveView is mounted at the router.

  **When the router cannot be determined this returns `false`.** The two failure
  modes are asymmetric: emitting an unverified path is the 404 this whole
  mechanism exists to eliminate, while skipping the candidate merely falls
  through to a core-owned page that is guaranteed to exist.
  """
  @spec routable?(request_context(), term()) :: boolean()
  def routable?(context, path) when is_binary(path) do
    case router_for(context) do
      nil ->
        false

      router ->
        Phoenix.Router.route_info(router, "GET", path_only(path), host_for(context)) != :error
    end
  rescue
    # A router module that isn't loaded under a release, or a malformed path.
    _ -> false
  catch
    :exit, _ -> false
  end

  def routable?(_context, _path), do: false

  defp router_for(%Plug.Conn{private: private}), do: Map.get(private, :phoenix_router)
  defp router_for(%Phoenix.LiveView.Socket{router: router}), do: router
  defp router_for(_), do: nil

  defp host_for(%Plug.Conn{host: host}) when is_binary(host), do: host

  defp host_for(%Phoenix.LiveView.Socket{host_uri: %URI{host: host}}) when is_binary(host),
    do: host

  # `socket.host_uri` is the atom `:not_mounted_at_router` outside a router, and
  # routes without a `host:` constraint match any host anyway.
  defp host_for(_), do: "localhost"

  # `route_info/4` matches path SEGMENTS, so "/foo?x=1" would be probed as the
  # single segment "foo?x=1" and never match. Same normalisation `auth_page?/1`
  # applies.
  defp path_only(path), do: path |> String.split(["?", "#"], parts: 2) |> hd()

  @doc """
  Renders `?return_to=<path>` for a link, or `""` when there is nothing safe to
  carry. Lets the auth pages hand the pending destination to each other instead
  of dropping it the moment a visitor switches to another sign-in method.
  """
  @spec return_to_query(term()) :: String.t()
  def return_to_query(path) do
    if local_path?(path), do: "?" <> URI.encode_query(%{"return_to" => path}), else: ""
  end

  # Every path that bounces an authenticated visitor elsewhere, plus log-out.
  # Setting the post-login destination to any of them loops forever; pointing
  # it at `/users/log-out` is worse — it is a real GET route, so every
  # successful login immediately signs the user back out and nobody, including
  # the admin who set it, can stay in to undo it.
  # `/users/referral` belongs here for the same reason `/users/confirm` does:
  # the invite-only gate parks users there and stashes where they came from, so
  # without it a stashed `return_to` could send an admitted user straight back
  # to the page that had just released them.
  @auth_paths ~w(/users/log-in /users/log-out /users/register /users/confirm
  /users/referral /users/magic-link /users/qr-login /users/reset-password)

  # The configured post-login landing, or `nil` when unset or unusable. `nil`
  # rather than `"/"`: the caller decides what an unset setting falls back to,
  # and `post_auth_path/2` can only probe `"/"` if it can tell "the
  # administrator chose the home page" apart from "nobody chose anything".
  #
  # `"/"` is explicitly excluded here even though it is a usable local path,
  # for the same reason main_page_path/0 returns nil rather than "/": it is
  # the synthesized core default written back into the row on every settings
  # save, not a deliberate administrator choice. Treating it as a configured
  # value causes `home_after_auth/1` to return it immediately, bypassing
  # `home_or_core_landing/2` — the only place that probes routability against
  # the host's router. On a host with no root route, post_auth_path/2 would
  # then return "/" and every post-login redirect 404s: the exact defect this
  # module exists to prevent. An explicit non-default path (e.g. "/welcome")
  # is still honoured verbatim — it names a page in the host application.
  defp after_login_setting do
    case setting_candidate("after_login_path") do
      nil -> nil
      "/" -> nil
      value -> if usable_candidate?(value), do: value
    end
  end

  @doc """
  Whether a path lands on one of the sign-in pages (or `/users/log-out`).

  Public because the `after_login_path` / `after_registration_path` changeset
  applies the same rule when the setting is saved — one list, one predicate, so
  a new auth route can't be guarded on read and forgotten on write.

  Suffix-matched, since the real URL carries the host's mount prefix and an
  optional locale segment (`/app/et/users/log-in`). A host page whose own path
  happens to end in one of these segments is refused too — over-strict rather
  than allowing a redirect loop.

  ## Examples

      iex> PhoenixKit.Utils.Routes.auth_page?("/users/log-in")
      true
      iex> PhoenixKit.Utils.Routes.auth_page?("/et/users/log-out/")
      true
      iex> PhoenixKit.Utils.Routes.auth_page?("/dashboard")
      false

  """
  @spec auth_page?(term()) :: boolean()
  def auth_page?(path) when is_binary(path) do
    trimmed = path |> String.split(["?", "#"], parts: 2) |> hd() |> String.trim_trailing("/")
    Enum.any?(@auth_paths, &(trimmed == &1 or String.ends_with?(trimmed, &1)))
  end

  def auth_page?(_), do: false

  @doc """
  Builds a PhoenixKit path: the host's mount prefix, plus a locale segment when
  the site is multilingual.

  ## The `:locale` option

  This is the contract, and it is what a bilingual site needs when auth pages
  come out in the wrong language. Without it the locale is *determined* — from
  the process's Gettext locale — which is right for a link rendered inside a
  request and wrong for a link built outside one (an email, a background job, a
  script).

  - `locale: "et"` — force this locale. A full dialect is emitted as the
    segment the site serves it under (`Languages.url_locale_segment/1`):
    `"en-US"` as `en` when it is English's only or primary dialect, an
    enabled sibling such as `"en-GB"` as `en-gb`.
  - `locale: :none` — emit no locale segment at all. For anything that is not a
    page: assets, webhooks, `sitemap.xml`.
  - `locale: nil` or omitted — determine it from the current process.

  ### Examples

      Routes.path("/users/log-in")                 # current locale
      Routes.path("/users/log-in", locale: "et")   # /et/users/log-in
      Routes.path("/sitemap.xml", locale: :none)   # never localized

  Note that the primary language is emitted prefixlessly when the site is
  configured that way, so `locale: "en"` on an English-primary site yields a
  path with no `/en` segment — that is deliberate, not a dropped option.

  See the multilang guide for how locales are resolved and switched; the symptom
  of getting this wrong (English auth pages on a translated site) reads like an
  i18n bug rather than a routing one.
  """
  # NOTE: Locale override logic below exists for the publishing component system integration.
  # Switch to the upcoming media/storage helpers once they land.
  def path(url_path, opts \\ [])

  def path("/" <> _ = url_path, opts) do
    url_prefix = PhoenixKit.Config.get_url_prefix()
    base_path = if url_prefix === "/", do: "", else: url_prefix

    cond do
      # Admin paths follow the same primary-prefixless rule as non-admin
      # paths (see `build_admin_path/3`). The dual-scope router emission
      # keeps `/phoenix_kit/admin/*` AND `/phoenix_kit/:locale/admin/*`
      # both reachable, so the emitted shape is purely cosmetic.
      admin_path?(url_path) ->
        locale = resolve_locale(opts)
        build_admin_path(base_path, apply_admin_segment(url_path), locale)

      # Reserved paths (API, webhooks, assets) NEVER get a locale prefix.
      reserved_path?(url_path) ->
        "#{base_path}#{url_path}"

      true ->
        build_localized_path(base_path, url_path, opts)
    end
  end

  def path(_url_path, _opts) do
    raise """
    Url path must start with "/".
    """
  end

  defp build_localized_path(base_path, url_path, opts) do
    locale = resolve_locale(opts)
    build_path_with_locale(base_path, url_path, locale)
  end

  defp resolve_locale(opts) do
    case Keyword.fetch(opts, :locale) do
      {:ok, :none} -> :none
      {:ok, nil} -> determine_locale()
      {:ok, locale_value} -> url_locale(locale_value)
      :error -> determine_locale()
    end
  end

  # An explicit full dialect goes into the URL in the shape the locale plug
  # serves (`Languages.url_locale_segment/1`): its base code when it is the
  # base's own dialect ("en-US" → "en" — the plug redirects /en-US/ there),
  # its lowercase full code when it is an enabled sibling ("en-GB" → "en-gb"
  # next to a primary en-US). Normalised before the prefixless-primary check,
  # so "et-EE" on an et-primary prefixless site emits no segment at all.
  # Without settings (a mix task, an unreachable database) the base code is
  # the URL every locale-aware route accepts.
  defp url_locale(locale) when is_binary(locale) do
    cond do
      not String.contains?(locale, "-") -> locale
      mix_task_context?() -> DialectMapper.extract_base(locale)
      true -> Languages.url_locale_segment(locale)
    end
  rescue
    error ->
      Logger.debug(fn ->
        "[Routes] url_locale fell back to the base code for #{inspect(locale)}: " <>
          Exception.message(error)
      end)

      DialectMapper.extract_base(locale)
  catch
    :exit, _ -> DialectMapper.extract_base(locale)
  end

  defp url_locale(locale), do: locale

  defp build_path_with_locale(base_path, url_path, :none), do: "#{base_path}#{url_path}"

  defp build_path_with_locale(base_path, url_path, locale_value) do
    if prefixless_locale?(locale_value) do
      "#{base_path}#{url_path}"
    else
      locale_prefixed_path(base_path, locale_value, url_path)
    end
  end

  # Builds a locale-prefixed URL (`/{locale}{url_path}`).
  #
  # The bare root (`url_path == "/"`, or `"/"` followed by a query or fragment)
  # is special-cased to emit `/{locale}` rather than `/{locale}/`: Phoenix
  # routers do not match a trailing slash, so a `/:locale` landing route
  # declared by the parent app would 404 on `/{locale}/`. Every other path
  # keeps its leading slash, so the concatenation is already correct.
  defp locale_prefixed_path(base_path, locale, "/"), do: "#{base_path}/#{locale}"

  defp locale_prefixed_path(base_path, locale, "/" <> <<mark, _::binary>> = root)
       when mark in [??, ?#],
       do: "#{base_path}/#{locale}#{binary_part(root, 1, byte_size(root) - 1)}"

  defp locale_prefixed_path(base_path, locale, url_path), do: "#{base_path}/#{locale}#{url_path}"

  # Whether a CANONICAL path names the admin area.
  #
  # Segment-aware on purpose: a plain `String.starts_with?(url_path, "/admin")`
  # also claimed `/administrators`, and once `apply_admin_segment/1` started
  # rewriting the prefix that stopped being a cosmetic mismatch — it would have
  # turned `/administrators` into `/backofficeistrators`.
  defp admin_path?(url_path), do: admin_prefix_length(url_path) != nil

  # Length of the leading `/admin` segment, or nil when the path does not have
  # one. `?`/`#` count as boundaries so a path carrying a query or fragment
  # (`/admin?tab=1`) is still recognised.
  defp admin_prefix_length("/admin"), do: 6

  defp admin_prefix_length("/admin" <> rest) do
    if String.starts_with?(rest, ["/", "?", "#"]), do: 6, else: nil
  end

  defp admin_prefix_length(_url_path), do: nil

  @doc """
  The configured top-level segment of the admin area — `"/admin"` by default.

  See `PhoenixKit.Config.get_admin_path/0` for why `/admin` remains the name
  used in code regardless of what this returns.
  """
  @spec admin_segment() :: String.t()
  def admin_segment, do: Config.get_admin_path()

  @doc """
  Rewrites a canonical `/admin...` path onto the configured segment.

  The **emit** half of the rename. Every URL core hands out goes through here,
  via `path/2` or `admin_path/2`; the router's own route table gets the same
  substitution at compile time in `PhoenixKitWeb.Integration`.

  A no-op on the default configuration, and on any path that is not an admin
  path — including one that has already been rewritten, so applying it twice is
  safe.

  ## Examples

      iex> PhoenixKit.Utils.Routes.apply_admin_segment("/admin/users")
      "/admin/users"

      iex> PhoenixKit.Utils.Routes.apply_admin_segment("/users/log-in")
      "/users/log-in"

  """
  @spec apply_admin_segment(String.t()) :: String.t()
  def apply_admin_segment(url_path) when is_binary(url_path) do
    segment = Config.get_admin_path()

    if segment == "/admin" do
      url_path
    else
      case admin_prefix_length(url_path) do
        nil -> url_path
        len -> segment <> binary_slice(url_path, len..-1//1)
      end
    end
  end

  @doc """
  Rewrites a real `/<configured segment>...` path back to canonical `/admin...`.

  The **read** half of the rename, and the exact inverse of
  `apply_admin_segment/1`. Anything that compares an incoming request path
  against a path written in code — tab active state, the admin nav's parser,
  the language switcher — canonicalises first so the comparison is between two
  values spelled the same way.

  Expects the URL prefix and any locale segment to have been stripped already;
  it only looks at the leading segment.

  ## Examples

      iex> PhoenixKit.Utils.Routes.canonical_admin_path("/admin/users")
      "/admin/users"

  """
  @spec canonical_admin_path(String.t()) :: String.t()
  def canonical_admin_path(url_path) when is_binary(url_path) do
    segment = Config.get_admin_path()

    if segment == "/admin" do
      url_path
    else
      rest = String.replace_prefix(url_path, segment, "")

      if rest != url_path and (rest == "" or String.starts_with?(rest, ["/", "?", "#"])) do
        "/admin" <> rest
      else
        url_path
      end
    end
  end

  def canonical_admin_path(url_path), do: url_path

  # Admin paths follow the same primary-prefix rule as non-admin paths.
  # Both URL shapes (`/admin/*` and `/:locale/admin/*`) are emitted by the
  # admin route macros so either shape is routable; the choice between
  # them is the cosmetic site-wide setting controlled via
  # `Languages.default_language_no_prefix?/0`.
  #
  # The two shapes share one `live_session :phoenix_kit_admin`, so
  # switching locales inside admin stays on the WebSocket
  # (`push_navigate`) — no full-page reload. See `generate_admin_routes/2`
  # in `PhoenixKitWeb.Integration`.
  defp build_admin_path(base_path, url_path, :none), do: "#{base_path}#{url_path}"

  defp build_admin_path(base_path, url_path, locale) when is_binary(locale) do
    if prefixless_locale?(locale) do
      "#{base_path}#{url_path}"
    else
      "#{base_path}/#{locale}#{url_path}"
    end
  end

  defp build_admin_path(base_path, url_path, _), do: "#{base_path}#{url_path}"

  # Whether `locale` is emitted without a locale segment: every locale on a
  # single-language site (there is nothing to switch to, so the segment means
  # nothing), and the primary language on a multilingual site that serves it
  # prefixless.
  defp prefixless_locale?(locale) do
    Languages.single_language_safe?() or (default_locale?(locale) and prefixless_primary?())
  end

  # Reads the site-wide setting controlled by the Languages admin page.
  # Defers to the canonical boot-safe wrapper on `Languages` so all
  # URL-emission call sites (this module + `Users.Auth`) share one
  # rescue policy.
  defp prefixless_primary?, do: Languages.prefixless_primary_safe?()

  # Check if a path starts with one of the reserved prefixes, or is (or lies
  # under) one of the reserved segments.
  defp reserved_path?(path) do
    Enum.any?(@reserved_prefixes, &String.starts_with?(path, &1)) or
      Enum.any?(@reserved_segments, &segment_path?(path, &1))
  end

  defp segment_path?(path, segment) do
    path == segment or
      Enum.any?(["/", "?", "#"], &String.starts_with?(path, segment <> &1))
  end

  defp determine_locale do
    # Fall back to extracting base from Gettext locale
    # This is only used when locale is not explicitly passed to Routes.path
    # Gettext.get_locale/1 always returns a string
    locale = Gettext.get_locale(PhoenixKitWeb.Gettext)
    DialectMapper.extract_base(locale)
  end

  # Check if the given locale is the default language
  # Default locale doesn't need a prefix in URLs for cleaner URLs
  defp default_locale?(locale) do
    default = get_default_language_base()
    locale == default
  end

  defp get_default_language_base do
    # During mix tasks (like phoenix_kit.install), the database may not have
    # the settings table yet. We detect this by checking if we're in a mix task
    # context and fall back to the configured default locale to avoid database
    # errors.
    if mix_task_context?() do
      fallback_language_base()
    else
      DialectMapper.extract_base(Languages.primary_language_code())
    end
  rescue
    _ -> fallback_language_base()
  catch
    # A connection-pool failure EXITS rather than raising, so `rescue` alone
    # never delivered the "path building works without a reachable database"
    # guarantee above. Seen as a flaky suite failure: the settings read is
    # ETS-cached, so a DB-less test only reached the pool on a cache miss —
    # which another test's settings write could cause at any time.
    :exit, _ -> fallback_language_base()
  end

  defp fallback_language_base, do: DialectMapper.extract_base(Config.default_locale())

  # Detect if we're running in a mix task context where the database
  # may not be fully set up yet
  defp mix_task_context? do
    # Check if Mix is loaded and we're not in a running application context
    # The settings cache being unavailable is a reliable indicator
    case Process.get(:phoenix_kit_config_status) do
      nil -> false
      _ -> true
    end
  end

  @doc """
  Returns a locale-aware admin path. On a single-language site (multi-language
  support off) no locale segment is emitted for any locale. Otherwise, for
  non-primary locales the locale segment is always emitted. For the primary locale the shape follows
  the site-wide `default_language_no_prefix` setting
  (`Languages.default_language_no_prefix?/0`): prefixless when the
  setting is on, prefixed when off.

  Both URL shapes resolve at the router level — the admin route macros
  declare `/:locale/admin/*` AND `/admin/*` scopes — so either shape is
  routable. The two shapes share one `live_session :phoenix_kit_admin`,
  so locale switching across them stays on the WebSocket
  (`push_navigate`) without a full-page reload.

  ## Examples

      iex> Routes.admin_path("/admin/users", "uk")
      "/phoenix_kit/uk/admin/users"

      iex> Routes.admin_path("/admin/users", nil)
      "/phoenix_kit/admin/users"

  Primary-locale shape depends on the `default_language_no_prefix`
  setting (not shown as doctests because the result varies with
  runtime state):

      # setting OFF (default)
      Routes.admin_path("/admin/users", "en") #=> "/phoenix_kit/en/admin/users"

      # setting ON
      Routes.admin_path("/admin/users", "en") #=> "/phoenix_kit/admin/users"

  """
  def admin_path(url_path, locale) when is_binary(locale) do
    url_prefix = Config.get_url_prefix()
    base_prefix = if url_prefix == "/", do: "", else: url_prefix
    url_path = apply_admin_segment(url_path)
    locale = url_locale(locale)

    if prefixless_locale?(locale) do
      "#{base_prefix}#{url_path}"
    else
      "#{base_prefix}/#{locale}#{url_path}"
    end
  end

  def admin_path(url_path, _locale), do: path(url_path)

  @doc """
  Returns a locale-aware path using locale from assigns.

  This function is specifically designed for use in component templates
  where the locale needs to be passed explicitly via assigns.

  Prefers base locale code for URL generation (current_locale_base),
  falls back to extracting base from full dialect code (current_locale).
  """
  def locale_aware_path(assigns, url_path) do
    # Prefer base code, fall back to extracting from full dialect
    locale =
      assigns[:current_locale_base] ||
        DialectMapper.extract_base(assigns[:current_locale] || Config.default_locale())

    path(url_path, locale: locale)
  end

  @doc """
  `home_path/2` with the locale taken from `assigns` — the same relationship
  `locale_aware_path/2` has to `path/2`.
  """
  @spec locale_aware_home_path(map(), request_context()) :: String.t()
  def locale_aware_home_path(assigns, context) do
    locale =
      assigns[:current_locale_base] ||
        DialectMapper.extract_base(assigns[:current_locale] || Config.default_locale())

    home_path(context, locale)
  end

  @doc """
  Returns the default locale (base code) from the Languages module.

  The base code of `Languages.primary_language_code/0` (e.g., "en-US" becomes
  "en") — the site's primary language whether or not multi-language support is
  on.

  ## Examples

      iex> Routes.get_default_admin_locale()
      "en"
  """
  def get_default_admin_locale do
    get_default_language_base()
  end

  @doc """
  Returns a full url with preconfigured prefix.

  This function first checks for a configured site URL in Settings,
  then automatically detects the correct URL from the running Phoenix
  application endpoint when possible, falling back to static configuration.
  This ensures that magic links and other email links work correctly in both
  development and production environments, with full control over the base URL
  through the Settings admin panel.

  Takes the options of `path/2`. A link in an email passes `locale:` (the
  recipient's language), or the path is built in the current process's
  language, which in an admin's request is the admin's.

      Routes.url("/users/log-in", locale: "de-DE")
  """
  def url(url_path, opts \\ []) do
    base_url = get_base_url_for_emails()
    full_path = path(url_path, opts)

    normalized_base = String.trim_trailing(base_url, "/")
    "#{normalized_base}#{full_path}"
  end

  @doc """
  The bare base URL (scheme + host, no trailing slash), same source `url/1` uses.

  For absolutizing a path that is **already** url-prefixed and locale-prefixed
  (e.g. a notification's `link`, built via `path/1`) — concatenate it onto this
  directly. Do NOT pass such a path to `url/1`, which re-applies `path/1` and
  would double-prefix it.
  """
  @spec base_url() :: String.t()
  def base_url, do: String.trim_trailing(get_base_url_for_emails(), "/")

  @doc """
  The host a language is served from, as the host application's
  `config :phoenix_kit, :canonical_host_resolver, {mod, fun}` MFA says, or
  `nil`.

  This is the one place that calls the resolver. The resolver is host code, so
  a failure in it must never crash the page or API call that asked: it is run
  under `rescue`, `catch :exit` (a connection-pool failure exits rather than
  raises) and `catch :throw`, and `nil` is the answer when it is absent, fails,
  or answers anything but a bare host.

  The resolver gets `language` as given (trimmed), a dialect code such as
  `"en-GB"` included, and maps dialects itself: answer `nil` for a dialect
  without a domain of its own and the caller keeps that dialect's language
  segment on the site base. It is called once per URL, so it must be cheap and
  must not block; a failing resolver is reported with one warning per process
  per minute, not one per call.

  A usable answer is a bare `host` or `host:port` (a name or an IP literal),
  lower-cased: a name of non-empty labels that neither start nor end with a
  hyphen, a port from 1 to 65535. Anything else (a scheme, a path or trailing
  slash, a query, credentials, inner whitespace, an empty label) is not a host
  and counts as no answer. A blank answer is no answer without a warning. An
  internationalized name is not converted: answer it punycoded.

  ## Examples

      iex> PhoenixKit.Utils.Routes.canonical_host(nil)
      nil

  """
  @spec canonical_host(String.t() | nil) :: String.t() | nil
  def canonical_host(language) do
    with code when is_binary(code) <- clean_language(language),
         {mod, fun} <- resolver_config() do
      mod |> apply(fun, [code]) |> usable_host()
    else
      _ -> nil
    end
  rescue
    error ->
      warn_once(
        :raised,
        "canonical_host_resolver raised #{inspect(error.__struct__)}, falling back to site base"
      )

      nil
  catch
    # A connection-pool failure under the host's resolver EXITS rather than
    # raising (see `get_default_language_base/0` for the same class of bug) —
    # `rescue` alone does not catch it.
    :exit, _reason ->
      warn_once(:exited, "canonical_host_resolver exited, falling back to site base")
      nil

    :throw, _value ->
      warn_once(:thrown, "canonical_host_resolver threw, falling back to site base")
      nil
  end

  defp resolver_config do
    case Application.get_env(:phoenix_kit, :canonical_host_resolver) do
      nil ->
        nil

      {mod, fun} = mfa when is_atom(mod) and is_atom(fun) ->
        mfa

      _other ->
        warn_once(
          :bad_config,
          "canonical_host_resolver is not a {module, function} pair, ignoring it"
        )

        nil
    end
  end

  defp usable_host(nil), do: nil

  defp usable_host(host) when is_binary(host) do
    host = host |> String.trim() |> String.downcase()

    cond do
      host == "" ->
        nil

      bare_host?(host) ->
        host

      true ->
        warn_once(
          :bad_host,
          "canonical_host_resolver answered something that is not a bare host[:port], " <>
            "falling back to site base"
        )

        nil
    end
  end

  defp usable_host(_other) do
    warn_once(
      :non_string,
      "canonical_host_resolver returned a non-string, falling back to site base"
    )

    nil
  end

  # A name of non-empty labels that neither start nor end with a hyphen, or an
  # IP literal, then an optional port from 1 to 65535. Non-ASCII letters are
  # let through as they are: an internationalized name has to come punycoded
  # from the resolver to be a valid URL host.
  defp bare_host?(host) do
    case Regex.run(~r/\A(\[[0-9a-f:.]+\]|[^:\[]*)(?::(\d{1,5}))?\z/, host) do
      [_, name] -> host_name?(name)
      [_, name, port] -> host_name?(name) and String.to_integer(port) in 1..65_535
      nil -> false
    end
  end

  defp host_name?("[" <> _ip_literal), do: true

  defp host_name?(name) do
    name
    |> String.split(".")
    |> Enum.all?(&Regex.match?(~r/\A[\p{L}\p{N}](?:[\p{L}\p{N}-]*[\p{L}\p{N}])?\z/u, &1))
  end

  defp clean_language(language) when is_binary(language) do
    case String.trim(language) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp clean_language(_language), do: nil

  defp language_base(language) do
    case clean_language(language) do
      nil -> nil
      code -> DialectMapper.extract_base(code)
    end
  end

  # A resolver that keeps failing is hit on every URL of a list response; one
  # warning per kind, process and minute says it without flooding the log.
  defp warn_once(kind, message) do
    key = {__MODULE__, :warned, kind}
    now = System.monotonic_time(:millisecond)

    case Process.get(key) do
      last when is_integer(last) and now - last < @warn_interval_ms ->
        :ok

      _ ->
        Process.put(key, now)
        Logger.warning("[Routes] " <> message)
    end
  end

  @doc """
  `scheme <> "://" <> host` for the host `canonical_host/1` finds, or `nil`.

  The scheme is the one of the explicit `site_url` setting when that is `http`
  or `https`, and `https` otherwise (also when `site_url` is unset, whatever
  scheme the endpoint URL has), so a plain-HTTP staging site that sets
  `site_url` does not get `https` links.

  `nil` means the language has no host of its own: fall back to `base_url/0`
  and keep the language segment in the path. `canonical_url/2`,
  `canonical_absolute/2` and `canonical_absolute_or_nil/2` do exactly that, so
  build URLs with them rather than with the origin, and do not call this to
  probe for a host before calling them.
  """
  @spec canonical_origin(String.t() | nil) :: String.t() | nil
  def canonical_origin(language) do
    case canonical_host(language) do
      nil -> nil
      host -> site_scheme() <> "://" <> host
    end
  end

  @doc """
  The scheme (`"https"` or `"http"`) of the URLs the site builds for its own domains: the one of
  the explicit `site_url` setting when that is `http` or `https`, and `https` otherwise (also when
  `site_url` is unset, whatever scheme the endpoint URL has). The scheme `canonical_origin/1`
  uses; a plain-HTTP dev or staging site says so by setting `site_url`.
  """
  @spec canonical_scheme() :: String.t()
  def canonical_scheme, do: site_scheme()

  defp site_scheme do
    case PhoenixKit.Settings.get_setting_cached("site_url", "") do
      site_url when is_binary(site_url) ->
        case URI.parse(site_url).scheme do
          scheme when scheme in ["http", "https"] -> scheme
          _ -> "https"
        end

      _unset ->
        "https"
    end
  end

  @doc """
  Absolute public URL of a canonical path (the argument of `path/2`, e.g.
  `"/users/register"`) in `language`.

  Where the language has its own host (`canonical_origin/1`) the host carries
  the language, so the URL has no language segment:
  `https://de.example.com/phoenix_kit/users/register`. Otherwise it is the
  site's base URL plus the language-prefixed `path/2`.

  Use `canonical_absolute/2` for a path that is already built. The site base
  is read from the settings cache, so the call is cheap enough to make per URL.

  The language segment is the language's **base** code (`"en-GB"` gives `/en`),
  unlike `canonical_absolute/2`, which keeps the segment of the path it is
  given. A site that serves a dialect under its own segment (`/en-gb`) next to
  its base language builds that dialect's pages with `path/2` and
  `canonical_absolute/2`, not with this function.
  """
  @spec canonical_url(String.t(), String.t() | nil) :: String.t()
  def canonical_url("/" <> _ = url_path, language) do
    case canonical_origin(language) do
      nil -> cached_base_url() <> path(url_path, locale: language_base(language))
      origin -> origin <> without_root_slash(path(url_path, locale: :none), url_path)
    end
  end

  # `path/2` spells the root under a mount prefix `/phoenix_kit/`; the other
  # builders (`canonical_absolute/2` after `path(.., locale: "de")`) spell it
  # `/phoenix_kit`. One spelling per canonical URL: the one without the slash.
  defp without_root_slash(served, "/") when served != "/", do: String.trim_trailing(served, "/")
  defp without_root_slash(served, _url_path), do: served

  @doc """
  Absolute public URL of a path that is **already built** (mount prefix and
  language segment included, as `path/2` or a module's own URL builder returns
  it), in `language`. This is what a module API wants when it holds the paths
  of its pages and must hand out URLs.

  `language` goes to the host resolver as given (`canonical_host/1`). Where it
  answers a host, the language segment is removed and the host put in front.
  Without a host the path is kept as it is behind the site's base URL. To
  fall back to another base instead, use `canonical_absolute_or_nil/2`.

  Only the segment that equals the language's **base** code is removed, and
  only straight after the mount prefix, ignoring case: for `"de"` and `"de-DE"`
  `/de` goes, for `"en-GB"` `/en` goes. A dialect segment stays: `/en-gb/pages`
  for `"en-GB"` is `https://<en host>/en-gb/pages`, never the page of the
  sibling dialect that owns `/en`. This holds on a dialect's own host too:
  when the resolver gives `"en-GB"` a host of its own, `/en-gb/pages` for
  `"en-GB"` is `https://<en-GB host>/en-gb/pages`. A page named like a language
  (`/pages/de`) stays too.

  The site base is read from the settings cache, so the call is cheap enough to
  make per URL.

  ## Examples

      Routes.canonical_absolute("/de/pages/home", "de-DE")
      #=> "https://de.example.com/pages/home"  # resolver gives de.example.com
      #=> "https://example.com/de/pages/home"  # resolver gives nothing
  """
  @spec canonical_absolute(String.t(), String.t() | nil) :: String.t()
  def canonical_absolute("/" <> _ = built_path, language) do
    canonical_absolute_or_nil(built_path, language) || cached_base_url() <> built_path
  end

  @doc """
  `canonical_absolute/2` for a language with a host, `nil` for one without.

  One resolver call answers both, so this is the call for a presenter that has
  a base of its own to fall back to: no `canonical_origin/1` probe first, which
  would ask the resolver twice per URL.

      Routes.canonical_absolute_or_nil("/de/pages/home", "de") || my_base <> "/de/pages/home"
  """
  @spec canonical_absolute_or_nil(String.t(), String.t() | nil) :: String.t() | nil
  def canonical_absolute_or_nil("/" <> _ = built_path, language) do
    case canonical_origin(language) do
      nil -> nil
      origin -> origin <> strip_base_segment(built_path, language_base(language))
    end
  end

  defp strip_base_segment(built_path, base) do
    {prefix, rest} = split_served_prefix(built_path)

    with [_, segment, tail] <- Regex.run(~r{\A/([^/?#]*)(.*)\z}s, rest),
         true <- String.downcase(segment) == String.downcase(base) do
      root_if_empty(prefix, tail)
    else
      _ -> built_path
    end
  end

  # What is left of the path once the segment is gone: "" is the site root and
  # "?x" / "#x" is the root with a query or fragment.
  defp root_if_empty("", tail) do
    if tail == "" or String.starts_with?(tail, ["?", "#"]), do: "/" <> tail, else: tail
  end

  defp root_if_empty(prefix, tail), do: prefix <> tail

  # Gets the base URL for email links.
  #
  # Priority:
  # 1. site_url setting from Settings (if configured)
  # 2. Dynamic URL from Phoenix endpoint
  # 3. Static configuration fallback
  #
  # This allows administrators to override the email link URLs through
  # the Settings panel, which is especially useful in production.
  defp get_base_url_for_emails, do: site_url_or_endpoint(&PhoenixKit.Settings.get_setting/2)

  @doc """
  `base_url/0` read through the settings cache instead of the database.

  For helpers that run once per URL on a page render (hreflang alternates,
  language links): the same value as `base_url/0` once the cache holds the
  `site_url` setting, without one query per link.
  """
  @spec cached_base_url() :: String.t()
  def cached_base_url do
    String.trim_trailing(site_url_or_endpoint(&PhoenixKit.Settings.get_setting_cached/2), "/")
  end

  defp site_url_or_endpoint(read_setting) do
    case read_setting.("site_url", "") do
      site_url when is_binary(site_url) and site_url != "" ->
        site_url

      _unset ->
        PhoenixKit.Config.get_dynamic_base_url()
    end
  end

  @doc """
  Gets the base module name for the parent application.

  Reads from :phoenix_kit, :layouts_module config (e.g., MprojectWeb.Layouts -> MprojectWeb).

  ## Examples

      iex> PhoenixKit.Utils.Routes.phoenix_kit_app_base()
      "MprojectWeb"

  """
  @spec phoenix_kit_app_base() :: String.t()
  def phoenix_kit_app_base do
    case PhoenixKit.Config.get(:layouts_module) do
      {:ok, module} when is_atom(module) ->
        module
        |> Module.split()
        # Drop last segment (Layouts)
        |> Enum.slice(0..-2//1)
        |> Module.concat()

      _ ->
        "AppWeb"
    end
  end
end
