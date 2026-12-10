defmodule PhoenixKitWeb.Users.MultiSession do
  @moduledoc """
  Multi-account session switching.

  The Plug session holds an ordered stack of raw session tokens under
  `:pk_session_accounts`. `hd/1` of the stack is the ROOT account (the original
  login). The currently active token stays in `:user_token`, so all existing auth
  resolution (`fetch_phoenix_kit_current_*`, `on_mount`) is untouched.

  Read helpers (`gate_allowed?/1`, `list_accounts/1`) take the string-keyed session
  map (works from both the plug and the LiveView on_mount). Conn-mutating ops
  (`add_account/3`, `add_authenticated_user/3`, `switch_to/2`, `remove_account/2`,
  logout helpers) take and return a `Plug.Conn`.

  ## Surviving a lost session

  The Plug session is the only place the stack lives, and on most hosts that is
  a *browser-session* cookie: `mix phx.new` ships `@session_options` with no
  `max_age`, so it is gone on browser restart. The remembered identity survives
  that — `PhoenixKitWeb.Users.Auth.ensure_user_token/1` rebuilds the session
  from the remember-me cookie — but that cookie holds exactly ONE token, so
  every account the user had added silently disappeared and the switcher came
  back holding a single row.

  So the added accounts are mirrored into a second persistent cookie
  (`persist_account/2`), and `restore_persisted_accounts/2` rebuilds the whole
  stack next to the remembered root. Three rules keep that mirror honest:

  - **It never outlives the remembered identity.** Nothing is written unless
    this browser already holds a remember-me cookie, so a deliberately
    session-only login stays session-only for every account in it, and
    `remember_me_enabled: false` blocks the mirror exactly as it blocks
    remember-me.
  - **It holds only what the user asked for.** An impersonation is support
    access, not an account of the operator's, so `impersonate/2` appends to the
    session stack and writes nothing here: "sign in as this user" ends with the
    browser session, as it did before any of this existed.
  - **It is bound to the identity that built it.** The cookie names the root
    token it belongs to, and `restore_persisted_accounts/2` refuses a mirror
    naming any other. A fresh login clears the cookie too, but that is hygiene,
    not the control: a browser is free to ignore a deletion, and the tokens in a
    stale mirror stay valid until they expire — so on a shared computer the next
    person to sign in would otherwise inherit the previous user's accounts.

  ## Own and borrowed accounts

  An account the user added themselves, with its password or through OAuth, is theirs; one
  that joined on someone else's authority (an impersonation, a managed organization's slot) is
  borrowed. The stack alone cannot tell them apart, so the tokens of the first kind are listed
  under `:pk_own_tokens`, and `impersonated?/1` answers true only for an active account that is
  neither the root nor on that list. The list says what is allowed, not what is refused, so a
  session from before it existed, or one whose list was lost, errs on the safe side: its added
  accounts count as borrowed until they are added again.

  The same cookie remembers which of those accounts was ACTIVE, so a lost
  session (Safari dropping a backgrounded tab's cookie, a browser restart) comes
  back on the account the user was using rather than silently on the root. Only
  an account the user added themselves can be remembered as active: an
  impersonation is never in the mirror, so switching into one clears the marker
  and a lost session falls back to the root instead of resuming inside a
  borrowed account.
  """

  import Plug.Conn

  alias PhoenixKit.Notifications.Push
  alias PhoenixKit.Settings
  alias PhoenixKit.Users.ActiveRole
  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Users.Auth.Scope
  alias PhoenixKit.Users.ManagedOrganizations.Sessions, as: OrganizationSessions
  alias PhoenixKit.Users.Role
  alias PhoenixKit.Users.Sessions
  alias PhoenixKit.Utils.IpAddress
  alias PhoenixKitWeb.Users.Auth, as: WebAuth

  @stack_key :pk_session_accounts
  # The tokens of the stack the user added THEMSELVES (password, OAuth, or restored from the
  # durable mirror, which only ever holds those). `impersonated?/1` reads it; see there.
  @own_key :pk_own_tokens
  @impersonators_key :pk_impersonators
  @organization_key :pk_organization_token
  @max_accounts 5

  # The durable mirror of the accounts ADDED beyond the remembered one. Separate
  # from the remember-me cookie rather than folded into it: that cookie's value
  # is a bare token read by every released version, and widening it to a list
  # would turn every in-flight cookie into a decode failure — a silent mass
  # sign-out on upgrade.
  @accounts_cookie "_phoenix_kit_web_session_accounts"

  @doc "Maximum number of accounts allowed in one stack."
  def max_accounts, do: @max_accounts

  @doc """
  The session keys (strings, as `Plug.Conn.get_session/1` returns them) that hold this module's
  session tokens: the account stack, the tokens added by the user, the impersonation origins and
  the organization slot. Auth material: never to be handed to code that does not own it.
  """
  @spec session_keys() :: [String.t()]
  def session_keys do
    Enum.map([@stack_key, @own_key, @impersonators_key, @organization_key], &Atom.to_string/1)
  end

  @doc "The name of the persistent cookie that mirrors the account stack."
  @spec accounts_cookie() :: String.t()
  def accounts_cookie, do: @accounts_cookie

  @doc "Whether this signed browser session carries an organization slot."
  def acting?(session), do: is_binary(organization_token(session))

  defp organization_token(session), do: session["pk_organization_token"]

  @doc false
  def recover_organization(conn) do
    session = get_session(conn)
    token = organization_token(session)

    if token && token == session["user_token"] &&
         is_nil(bound_person_token(token, stack_tokens(session))) do
      case leave_organization(conn) do
        {:ok, conn, _user} -> conn
        _ -> conn
      end
    else
      conn
    end
  end

  @doc """
  Enters an organization on the authority of `person_token/1`: the account shown, when it
  is the session's first one or one the person added with its own password; the
  organization's session is bound to that account's session row, so signing it out ends
  the organization's too.
  """
  def act_as_organization(conn, uuid) do
    session = get_session(conn)

    impersonator = impersonated_by(session)

    with person when is_binary(person) <- person_token(session),
         {:ok, %{token: token, user: user}} <-
           OrganizationSessions.enter(person, uuid, organization_token(session),
             impersonated_by: impersonator
           ) do
      stack = Enum.reject(stack_tokens(session), &(&1 == organization_token(session)))

      conn =
        conn
        |> put_session(@stack_key, stack ++ [token])
        |> put_session(@organization_key, token)
        |> renew_and_put_active_token(token)

      # Entered from a borrowed account, it ends with the browser session like the
      # account it came from: never written to the durable mirror.
      conn = if impersonator, do: conn, else: persist_organization(conn, token)

      {:ok, conn, user}
    else
      {:error, _} = error -> error
      _ -> {:error, :session_gone}
    end
  end

  @doc """
  Deletes the organization slot and returns to the account it was entered from
  (`person_token/1`).
  """
  def leave_organization(conn) do
    session = get_session(conn)

    with person when is_binary(person) <- person_token(session),
         %Auth.User{} = user <- root_user_from_token(person),
         {:ok, :ok} <- OrganizationSessions.leave(person, organization_token(session)) do
      conn =
        conn
        |> put_session(
          @stack_key,
          Enum.reject(stack_tokens(session), &(&1 == organization_token(session)))
        )
        |> delete_session(@organization_key)
        |> renew_and_put_active_token(person)
        |> forget_organization()
        |> remember_active(person)

      {:ok, conn, user}
    else
      _ -> {:error, :root_gone}
    end
  end

  @doc """
  The raw session token of the person whose authority enters, leaves and lists
  organizations, and manages them (`ManagedOrganizations.Actor.from_session/1`):

    * while acting for an organization, the account its session is bound to (the one it
      was entered from), else the stack's root;
    * otherwise the account shown: the root, one the person added themselves with its own
      password (2026-11-09, from WoodMatrix: an Admin who had added the account holding
      the links could not enter its companies), or a borrowed one ("sign in as this
      user"), which acts as that user everywhere they could go (the same day: staff
      signing in as a client saw the client's companies and could enter none). Who signed
      in as them is kept apart (`impersonated_by/1`), and what belongs to the person alone
      still checks `impersonated?/1` (personal API keys, standing credentials).

  `nil` without a session. Reads no database unless acting.
  """
  @spec person_token(map()) :: String.t() | nil
  def person_token(session) when is_map(session) do
    stack = stack_tokens(session)
    active = session["user_token"]
    organization = organization_token(session)

    cond do
      stack == [] ->
        nil

      is_binary(organization) and active == organization ->
        bound_person_token(organization, stack) || hd(stack)

      is_binary(active) ->
        active

      true ->
        hd(stack)
    end
  end

  @doc """
  The uuid of whoever signed in as the person behind this session ("sign in as this
  user"), or `nil`: the own account that authorized the borrowed session, falling back to
  the stack's root for sessions created before that provenance was recorded.
  Recorded on the activity of that session
  (`Scope` field `impersonated_by_uuid`) and on entering an organization from it.
  """
  @spec impersonated_by(map()) :: String.t() | nil
  def impersonated_by(session) when is_map(session) do
    with [root | _] <- stack_tokens(session),
         person when is_binary(person) and person != root <- person_token(session),
         false <- person in own_tokens(session) do
      case Map.get(impersonators(session), person) do
        %{user_uuid: uuid} ->
          uuid

        _ ->
          case root_user_from_token(root) do
            %Auth.User{uuid: uuid} -> uuid
            _ -> nil
          end
      end
    else
      _ -> nil
    end
  end

  # The account whose authority signs in as someone else: the one shown when it is the
  # person's own (the root, or added with its password), else the own account that
  # authorized the impersonation (the root for older sessions). A borrowed account
  # never lends its authority on: signing in as an Admin does not let anyone sign in as
  # whom that Admin could.
  defp own_account_token(session) do
    case stack_tokens(session) do
      [] ->
        nil

      [root | _] ->
        if impersonated?(session),
          do: impersonator_token(session, session["user_token"]),
          else: session["user_token"] || root
    end
  end

  defp impersonators(session) do
    case session["pk_impersonators"] do
      value when is_map(value) -> value
      _ -> %{}
    end
  end

  defp impersonator_token(session, token) do
    root = List.first(stack_tokens(session))

    case Map.get(impersonators(session), token) do
      %{token: operator} -> operator
      _ -> root
    end
  end

  defp remember_impersonator(conn, token, operator, actor) do
    origins = conn |> get_session() |> impersonators()
    origins = Map.put(origins, token, %{token: operator, user_uuid: actor.uuid})
    put_session(conn, @impersonators_key, origins)
  end

  defp own_user(session) do
    case own_account_token(session) do
      token when is_binary(token) -> root_user_from_token(token)
      _ -> nil
    end
  end

  @doc """
  The list of raw session tokens in the stack. Falls back to the single active
  token when no explicit stack is stored, and `[]` when there is no active token.
  """
  def stack_tokens(session) when is_map(session) do
    case session["pk_session_accounts"] do
      [_ | _] = stack -> stack
      _ -> session["user_token"] |> List.wrap()
    end
  end

  @doc """
  The session tokens a request with this session uses, and so keeps alive
  (`PhoenixKit.Users.Auth.touch_session_tokens/1`): the active account's and the
  stack's root (the original sign-in, which the remember-me cookie and the
  accounts mirror are bound to). The other accounts of the stack are not used by
  the request and are not renewed: one nobody switches to expires 60 days after
  its last use. An acting (organization) session renews the person's session it
  is bound to in the same statement.
  """
  @spec tokens_in_use(map()) :: [binary()]
  def tokens_in_use(session) when is_map(session) do
    [session["user_token"] | Enum.take(stack_tokens(session), 1)]
    |> Enum.filter(&is_binary/1)
    |> Enum.uniq()
  end

  @doc """
  True when the session's active account is **borrowed**: neither the root of its stack (the
  original login) nor an account the user added themselves (`:pk_own_tokens`, see "Own and
  borrowed accounts").

  An impersonation is always borrowed (`impersonate/2` appends to the stack and makes the
  borrowed account active, without marking it as the user's own), and so is a managed
  organization's slot. An account added with its own password or through OAuth
  (`add_account/3`, `add_authenticated_user/3`) is not. A session without the list, from before
  it existed, answers `true` for every added account: a caller that must never act inside a
  borrowed account (an assistant spending the account's limits, reading its history, a
  standing credential being made) errs on the safe side. Takes the string-keyed session map,
  so it works in a plug and in a LiveView mount alike; reads no database.

  A nested (sticky) LiveView calls it itself, with the session LiveView hands it: the
  cookie session is merged into the session of every LiveView, in the connected mount
  and in the static render alike (`SessionRef.from_session/1` follows the same rule), so
  the answer is the same in both. Act on it only in the connected mount.
  """
  @spec impersonated?(map()) :: boolean()
  def impersonated?(session) when is_map(session) do
    case {session["user_token"], stack_tokens(session)} do
      {active, [root | _]} when is_binary(active) ->
        active != root and active not in own_tokens(session)

      _no_active_account ->
        false
    end
  end

  # The accounts the user added themselves; anything but a list of tokens is none.
  defp own_tokens(session) do
    case session["pk_own_tokens"] do
      tokens when is_list(tokens) -> Enum.filter(tokens, &is_binary/1)
      _ -> []
    end
  end

  defp put_own(conn, token) do
    own = conn |> get_session() |> own_tokens()
    put_session(conn, @own_key, Enum.uniq(own ++ [token]))
  end

  defp drop_own(conn, token) do
    origins = conn |> get_session() |> impersonators() |> Map.delete(token)
    conn = put_session(conn, @impersonators_key, origins)

    case conn |> get_session() |> own_tokens() do
      [] -> conn
      own -> put_session(conn, @own_key, List.delete(own, token))
    end
  end

  @doc """
  True when the root session belongs to ANY authenticated user AND the
  `multi_session_enabled` setting is on. Evaluated against the root so the
  switcher stays visible even when a secondary account is active.

  Anonymous (no root token / no valid user) always returns false.
  """
  def gate_allowed?(session) when is_map(session) do
    Settings.get_boolean_setting("multi_session_enabled", false) and root_authenticated?(session)
  end

  defp root_authenticated?(session) do
    with [root_token | _] <- stack_tokens(session),
         %Auth.User{} <- root_user_from_token(root_token) do
      true
    else
      _ -> false
    end
  end

  @doc """
  Resolves each stack token to a render struct:
  `%{ref, user, email, role, active?, root?, own?}`. Tokens that no longer resolve to a
  user (expired/deleted) are dropped. `role` labels the roles in effect for
  that account's session (`PhoenixKit.Users.ActiveRole`).
  """
  def list_accounts(session) when is_map(session) do
    active = session["user_token"]
    tokens = stack_tokens(session)

    tokens
    |> Enum.with_index()
    |> Enum.flat_map(fn {token, index} ->
      case {Auth.get_user_by_session_token(token), Auth.get_session_token_record(token)} do
        {%Auth.User{managed_by_members: false, is_active: true} = user, %{uuid: ref}} ->
          [
            %{
              ref: ref,
              user: user,
              email: Auth.User.delivery_email(user),
              role: role_label(user),
              active?: token == active,
              root?: index == 0,
              own?: index == 0 or token in own_tokens(session)
            }
          ]

        _ ->
          []
      end
    end)
  end

  @doc """
  Resolves the two transient Scope fields `{multi_session_allowed?, multi_session_accounts}`
  for a session in one call.

  Crucially, the (DB-heavy) account stack is resolved ONLY when the setting is on.
  When `multi_session_enabled` is off — the default — this short-circuits to
  `{false, []}` without touching the DB, so the hot auth path (plug + every
  LiveView mount) pays nothing for a feature that is disabled.

  When it IS on, `allowed?` is derived from the resolved stack (a surviving root
  account) rather than a separate `gate_allowed?/1` call, which would re-resolve
  the root token in its own query on top of the `list_accounts/1` walk.
  """
  def scope_fields(session) when is_map(session) do
    if Settings.get_boolean_setting("multi_session_enabled", false) do
      accounts = list_accounts(session)
      {Enum.any?(accounts, & &1.root?), accounts}
    else
      {false, []}
    end
  end

  @doc false
  def populate_scope(%Scope{} = scope, session) do
    {allowed, accounts} = scope_fields(session)
    organizations_on = Auth.organization_accounts_enabled?()
    root_account = Enum.find(accounts, & &1.root?)
    person = person_token(session)

    # The person whose organizations the "Acting as" menu lists and enters with:
    # `person_token/1`, which is the root's unless the account shown is the person's own.
    root =
      cond do
        root_account && person == List.first(stack_tokens(session)) -> root_account.user
        root_account || organizations_on || acting?(session) -> person_user(person)
        true -> nil
      end

    organizations =
      case root do
        %Auth.User{account_type: "person", managed_by_members: false} when organizations_on ->
          OrganizationSessions.list_for(root.uuid)

        _ ->
          []
      end

    person = if root && Scope.acting_user_uuid(scope) == root.uuid, do: root

    %{
      scope
      | multi_session_allowed?: allowed,
        multi_session_accounts: accounts,
        acting_organizations: organizations,
        acting_person: person,
        organization_root: root,
        impersonated_by_uuid: impersonated_by(session)
    }
  end

  @doc """
  Returns the user's most descriptive display role name.

  Priority: Owner > Admin > first custom (non-"User") role > "User". This
  correctly labels custom roles (e.g. "Manager", "Client") instead of
  bucketing all permission-holders as "Admin".

  Use this for any "what is this account?" label. In particular do **not**
  derive one from `Scope.can_access_admin_area?/1`: that gate is true for
  Owner, Admin *or any single permission holder*, so a Client — who holds
  `client_portal` — reads back as "Admin".

  Labels the roles IN EFFECT — for a user acting as one role
  (`PhoenixKit.Users.ActiveRole`), that role — read through
  `ActiveRole.effective_role_names/1` rather than by building a full `Scope`:
  the scope carries an opaque `MapSet` of permissions we don't need here (and
  constructing it tripped a Dialyzer opaqueness warning).
  """
  def role_label(user), do: user |> ActiveRole.effective_role_names() |> role_label_from_roles()

  @doc """
  `role_label/1` for callers that already hold the role names.

  `Auth.User.get_roles/1` queries, so a render path with the names in hand —
  `Scope`'s `cached_roles`, loaded once at `Scope.for_user/1` — should pass them
  here instead of handing over the user and paying for the lookup again.
  """
  @spec role_label_from_roles([String.t()]) :: String.t()
  def role_label_from_roles(roles) when is_list(roles) do
    system = Role.system_roles()

    cond do
      system.owner in roles ->
        system.owner

      system.admin in roles ->
        system.admin

      true ->
        # Pick the first role that isn't the plain "User" baseline.
        # Falls back to "User" (or the system.user name) when no custom role exists.
        Enum.find(roles, system.user, fn r -> r != system.user end)
    end
  end

  @doc """
  Validates credentials and appends a real session for that user to the stack,
  making it the active account. The new account may be any role; the gate is
  enforced by the caller (controller) against the root account.

  Returns `{:error, :already_in_stack}` if the user is already present.
  """
  def add_account(conn, email_or_username, password) do
    session = get_session(conn)
    stack = stack_tokens(session)

    cond do
      acting?(session) ->
        {:error, :acting_organization}

      length(stack) >= @max_accounts ->
        {:error, :stack_full}

      true ->
        # Pass the IP so the per-IP login bucket applies here as it does on the
        # main login form — otherwise only the per-email bucket limits a spray.
        case Auth.get_user_by_email_or_username_and_password(
               email_or_username,
               password,
               IpAddress.extract_from_conn(conn)
             ) do
          {:ok, %Auth.User{is_active: true, api_only: false, managed_by_members: false} = user} ->
            if already_in_stack?(stack, user) do
              {:error, :already_in_stack}
            else
              token = Auth.generate_user_session_token(user)

              conn =
                conn
                |> put_session(@stack_key, stack ++ [token])
                |> put_own(token)
                |> renew_and_put_active_token(token)
                |> persist_account(token)

              log_event("session.account_added", root_user(session), user)
              {:ok, conn}
            end

          {:ok, %Auth.User{}} ->
            {:error, :inactive}

          {:error, reason} ->
            {:error, reason}
        end
    end
  end

  @doc """
  Appends an already-authenticated (active) user to the session stack and makes
  them the active account. Shares all invariants with `add_account/3`:

  - Stack-limit check (`:stack_full`)
  - Dedup check — returns `{:error, :already_in_stack}` if the user is already present
  - Session-fixation protection via `renew_and_put_active_token/2`

  Used by the OAuth add-account callback so the same logic applies whether the
  user was authenticated via password or via OAuth.

  ## Options

    * `:event` — the activity-feed action written on success (default
      `"session.account_added"`). It exists so `impersonate/2` can record what
      actually happened instead of a second row saying `session.account_added` —
      in the feed those two are the same sentence, and one of them is a user
      adding an account of their own.
    * `:persist` — whether the account joins this browser's durable stack
      (default `true`). `impersonate/2` passes `false`; see its docstring. It also says whether
      the account is the user's own (`impersonated?/1`): what joins the durable stack is only
      ever what the user added themselves, so the two cannot disagree.
  """
  def add_authenticated_user(conn, user, opts \\ [])

  # A service user (`api_only`) falls through to the last clause with a deactivated one:
  # neither can be added to a browser session, by password, OAuth or impersonation.
  def add_authenticated_user(
        conn,
        %Auth.User{is_active: true, api_only: false, managed_by_members: false} = user,
        opts
      ) do
    session = get_session(conn)
    stack = stack_tokens(session)

    cond do
      acting?(session) ->
        {:error, :acting_organization}

      length(stack) >= @max_accounts ->
        {:error, :stack_full}

      already_in_stack?(stack, user) ->
        {:error, :already_in_stack}

      true ->
        token = Auth.generate_user_session_token(user)

        own? = Keyword.get(opts, :persist, true)

        conn =
          conn
          |> put_session(@stack_key, stack ++ [token])
          |> then(&if(own?, do: put_own(&1, token), else: &1))
          |> renew_and_put_active_token(token)
          |> maybe_persist_account(token, own?)

        log_event(
          Keyword.get(opts, :event, "session.account_added"),
          if(own?, do: root_user(session), else: own_user(session)),
          user
        )

        {:ok, conn}
    end
  end

  def add_authenticated_user(_conn, %Auth.User{}, _opts), do: {:error, :inactive}

  # Not mirrored, but it IS now the active account — clear the remembered one so
  # a lost session does not resume inside the borrowed account's predecessor
  # looking like a choice the user made after the impersonation ended.
  defp maybe_persist_account(conn, _token, false), do: remember_active(conn, nil)
  defp maybe_persist_account(conn, token, true), do: persist_account(conn, token)

  @doc """
  Adds `target` to the session stack on an administrator's authority, without
  their password — "log in as this user".

  Shares every invariant of `add_authenticated_user/2` and adds the authority
  checks that separate support access from account takeover:

  - the person's **own** account decides: the one shown when it is the root or
    one they added with its password, else the root — never a borrowed one.
    Otherwise an administrator could impersonate a user and, from inside that
    session, impersonate someone the user could never reach;
  - the root must hold the Owner or Admin **role**. Deliberately not
    `can_access_admin_area?/1`: that is true for *any* permission holder, so a
    customer granted one self-service permission would qualify — and could then
    borrow another customer's account;
  - an Owner is never a target. The one account that can undo anything must not
    be reachable by borrowing it;
  - an Admin may take another Admin (2026-11-09: staff check what a colleague
    sees too); nothing an Admin holds is above another Admin's.

  A success is logged as `session.impersonated` — one row, written in place of
  the `session.account_added` the stack append would otherwise have written. A
  refusal is logged as `session.impersonation_refused` with the deciding rule in
  `metadata["reason"]`: an impersonation nobody can see afterwards is the thing
  that makes this feature dangerous, and a *rejected* attempt to borrow the
  owner's account is the entry whoever watches the feed most wants to find.

  Refusal rows carry no `target_uuid` on purpose. `Activity.log/1` fans a row
  with one out to that user's notification inbox, and a refused attempt is a
  signal for the feed, not a message to the person it named.
  """
  @spec impersonate(Plug.Conn.t(), Auth.User.t()) ::
          {:ok, Plug.Conn.t()}
          | {:error,
             :not_allowed
             | :target_is_owner
             | :stack_full
             | :already_in_stack
             | :inactive
             | :acting_organization
             | :self}
  def impersonate(conn, %Auth.User{} = target) do
    session = get_session(conn)
    actor = own_user(session)

    decision =
      if acting?(session),
        do: {:error, :acting_organization},
        else: authorize_impersonation(actor, target)

    case decision do
      :ok ->
        case add_authenticated_user(conn, target, event: "session.impersonated", persist: false) do
          {:ok, conn} ->
            {:ok,
             remember_impersonator(
               conn,
               get_session(conn, :user_token),
               own_account_token(session),
               actor
             )}

          {:error, reason} = error ->
            log_impersonation_refused(actor, target, reason)
            error
        end

      {:error, reason} = error ->
        log_impersonation_refused(actor, target, reason)
        error
    end
  end

  @doc """
  True when the session's own account (see `impersonate/2`) holds the authority `impersonate/2`
  requires before it will look at a target at all.

  Exposed so the controller can refuse an unauthorized actor *before* it resolves
  the uuid: resolving first answers "does this account exist?" with a distinct
  message, and this endpoint is reachable by every signed-in user, not only by
  staff. Shares `staff?/1` with `authorize_impersonation/2` so the two rules
  cannot drift apart.
  """
  @spec may_impersonate?(map()) :: boolean()
  def may_impersonate?(session) when is_map(session) do
    case if(!acting?(session), do: own_user(session)) do
      %Auth.User{} = actor -> staff?(actor)
      _ -> false
    end
  end

  @doc """
  The account an impersonation would be judged against — the person's own
  account shown (the root, or one added with its password), never a borrowed one.

  Returns `nil` when `gate_allowed?/1` is false, which makes `impersonable?/2`
  answer false for every target and takes the offer off the menu. That check
  belongs here rather than at the call sites: the controller opens with the
  same gate (`with_gate`), so without it a menu could offer impersonation while
  `multi_session_enabled` is off and the POST would bounce to the home page
  with "Multi-account switching is not available." The authority rules in
  `authorize_impersonation/2` never see the setting, so asking them alone is
  not enough to predict the outcome.

  Pair with `impersonable?/2` to offer the action only where it would succeed.
  A LiveView can hold the result across a mount safely: it is a `User` struct,
  so nothing keeps a session token in the socket.
  """
  @spec impersonation_actor(map()) :: Auth.User.t() | nil
  def impersonation_actor(session) when is_map(session) do
    if not acting?(session) and gate_allowed?(session), do: own_user(session)
  end

  @doc """
  True when `actor` may borrow `target`'s account.

  Answers with the same rules `impersonate/2` enforces — it calls the very same
  private predicate — so a menu built on this cannot offer an action the
  request would then refuse, and cannot hide one it would have allowed.

  A deactivated target answers false. That refusal (`:inactive`) is raised by
  `add_authenticated_user/2` rather than by the authority rules, so asking the
  rules alone would put the offer on every deactivated row in the admin list —
  where the status is displayed next to it — and every click would come back
  "That account is deactivated."

  The remaining reasons `impersonate/2` may still decline (the stack being
  full, or the target already sitting in it) depend on session state at request
  time, are recoverable, and report themselves through the controller's flash
  rather than by silently removing the option.

  Target roles come from the `:roles` preload when the caller has one — the
  user detail page loads its user through `get_user_with_roles/1` — and from a
  lookup otherwise.
  """
  @spec impersonable?(Auth.User.t() | nil, Auth.User.t()) :: boolean()
  def impersonable?(actor, target)

  def impersonable?(nil, %Auth.User{}), do: false

  def impersonable?(
        %Auth.User{managed_by_members: false} = actor,
        %Auth.User{is_active: true, api_only: false, managed_by_members: false} = target
      ) do
    decide_impersonation(
      actor.uuid,
      actor_roles(actor),
      target.uuid,
      role_names(target)
    ) == :ok
  end

  def impersonable?(%Auth.User{}, %Auth.User{}), do: false

  @doc """
  The subset of `users` the actor may sign in as, as a `MapSet` of uuids.

  `impersonable?/2` reads roles from the database — three lookups per call, once
  the `staff?/1` check is counted — which is fine for one user but is an N+1 per
  row in a list. This reads the actor's roles once and each target's from the
  `:roles` preload the caller already has, falling back to a lookup only for a
  row that arrives without one. Decisions come from the same private predicate
  `impersonate/2` uses, so the two cannot diverge.

  Deactivated rows are left out for the reason given on `impersonable?/2`.

      assign(socket, :impersonable_uuids, MultiSession.impersonable_uuids(actor, users))

  and in the template `:if={user.uuid in @impersonable_uuids}`.
  """
  @spec impersonable_uuids(Auth.User.t() | nil, [Auth.User.t()]) :: MapSet.t()
  def impersonable_uuids(actor, users)

  def impersonable_uuids(nil, _users), do: MapSet.new()
  def impersonable_uuids(%Auth.User{managed_by_members: true}, _users), do: MapSet.new()

  def impersonable_uuids(%Auth.User{} = actor, users) when is_list(users) do
    actor_roles = actor_roles(actor)

    for %Auth.User{is_active: true, api_only: false, managed_by_members: false} = user <- users,
        decide_impersonation(actor.uuid, actor_roles, user.uuid, role_names(user)) == :ok,
        into: MapSet.new(),
        do: user.uuid
  end

  defp role_names(%Auth.User{roles: roles}) when is_list(roles), do: Enum.map(roles, & &1.name)
  defp role_names(%Auth.User{} = user), do: Auth.User.get_roles(user)

  @doc """
  Records an impersonation attempt refused before a target was resolved, so the
  controller's authority-first ordering does not cost the feed an entry.
  """
  @spec log_impersonation_refusal(Plug.Conn.t(), String.t()) :: :ok
  def log_impersonation_refusal(conn, target_uuid) do
    conn
    |> get_session()
    |> own_user()
    |> log_impersonation_refused(target_uuid, :not_allowed)
  end

  defp authorize_impersonation(nil, _target), do: {:error, :not_allowed}

  defp authorize_impersonation(_actor, %Auth.User{managed_by_members: true}),
    do: {:error, :inactive}

  defp authorize_impersonation(%Auth.User{} = actor, %Auth.User{} = target) do
    decide_impersonation(
      actor.uuid,
      actor_roles(actor),
      target.uuid,
      Auth.User.get_roles(target)
    )
  end

  # The ACTOR's roles in effect, narrowed to the role the ROOT SESSION is acting
  # as (`PhoenixKit.Users.ActiveRole` — `root_user/1` loads the root account
  # through its own token, which carries the role): an Admin acting as
  # "Seller" holds no impersonation authority, not even by crafting the POST.
  # Targets keep their REAL roles (`role_names/1`, `get_roles/1`) — an Admin
  # acting as a custom role is still an administrator to be protected from
  # being borrowed.
  defp actor_roles(%Auth.User{} = actor), do: ActiveRole.effective_role_names(actor)

  # The rule itself, over role names already in hand. Separated from the lookups
  # so a list render can decide many targets against one actor read; every
  # caller — the request path and the menus — funnels through here.
  defp decide_impersonation(actor_uuid, actor_roles, target_uuid, target_roles) do
    system = Role.system_roles()

    cond do
      actor_uuid == target_uuid ->
        {:error, :self}

      not staff_roles?(actor_roles) ->
        {:error, :not_allowed}

      system.owner in target_roles ->
        {:error, :target_is_owner}

      true ->
        :ok
    end
  end

  # Owner or Admin by ROLE. Deliberately not `can_access_admin_area?/1` — see
  # `impersonate/2`'s docstring for why a permission check opens the door to
  # any customer holding one self-service permission.
  defp staff?(%Auth.User{} = user), do: user |> actor_roles() |> staff_roles?()

  defp staff_roles?(roles) when is_list(roles) do
    system = Role.system_roles()
    system.owner in roles or system.admin in roles
  end

  @doc false
  # The browser's push id (`PhoenixKit.Notifications.Push`), from the cookie
  # the settings page set when push was turned on here.
  def push_browser_id(conn) do
    conn |> Plug.Conn.fetch_cookies() |> Map.get(:req_cookies, %{}) |> Map.get("pk_push_browser")
  rescue
    _ -> nil
  end

  defp forget_push(conn, token) do
    case Auth.get_user_by_session_token(token) do
      %Auth.User{uuid: uuid} ->
        Push.forget_browser(uuid, push_browser_id(conn))

      _ ->
        :ok
    end
  rescue
    _ -> :ok
  end

  @doc "Activates a token already present in the stack, identified by `ref`."
  def switch_to(conn, ref) do
    session = get_session(conn)
    stack = stack_tokens(session)

    ordinary = Enum.reject(stack, &(&1 == organization_token(session)))

    case find_token_by_ref(ordinary, ref) do
      nil ->
        {:error, :not_in_stack}

      token ->
        case Auth.ensure_active_user(Auth.get_user_by_session_token(token)) do
          nil ->
            {:error, :inactive}

          user ->
            conn = if acting?(session), do: end_organization!(conn), else: conn
            conn = conn |> renew_and_put_active_token(token) |> remember_active(token)
            log_event("session.switched", root_user(session), user, notify: false)
            {:ok, conn, user}
        end
    end
  end

  @doc "Removes a non-root token from the stack and deletes it from the DB."
  def remove_account(conn, ref) do
    session = get_session(conn)
    stack = stack_tokens(session)
    root_token = List.first(stack)

    case find_token_by_ref(stack, ref) do
      nil ->
        {:error, :not_in_stack}

      ^root_token ->
        {:error, :cannot_remove_root}

      token ->
        # The account leaves this browser: so do its push notifications here.
        forget_push(conn, token)
        organization = organization_token(session)

        cond do
          token == organization ->
            case leave_organization(conn) do
              {:ok, conn, _user} -> {:ok, conn}
              error -> error
            end

          # The organization slot was entered from this account: its session goes
          # with this one (`OrganizationSessions.leave/2`), and the root takes over.
          is_binary(organization) and bound_person_token(organization, stack) == token ->
            {:ok, :ok} = OrganizationSessions.leave(token, organization)
            Auth.delete_user_session_token(token)

            conn =
              conn
              |> put_session(@stack_key, stack -- [token, organization])
              |> delete_session(@organization_key)
              |> drop_own(token)
              |> forget_account(token)
              |> forget_organization()
              |> put_active_token(root_token)

            {:ok, conn}

          true ->
            Auth.delete_user_session_token(token)
            new_stack = List.delete(stack, token)

            conn =
              conn
              |> put_session(@stack_key, new_stack)
              |> drop_own(token)
              |> forget_account(token)

            conn =
              if session["user_token"] == token,
                do: put_active_token(conn, root_token),
                else: conn

            {:ok, conn}
        end
    end
  end

  @doc """
  Logs out the active account. When a non-root account is active, deletes it and
  switches back to root (`{:switched, conn, root_user}`). When the root account is
  active, signals a full logout (`{:full, conn}`) for the caller to run.
  """
  def log_out_active(conn) do
    session = get_session(conn)
    stack = stack_tokens(session)
    active = session["user_token"]

    case stack do
      # No session at all (expired, stale tab, double-click on logout): the
      # route is on the unauthenticated scope, so this is a full logout, not a
      # MatchError.
      [] -> {:full, conn}
      [root_token | _] when active == root_token -> {:full, conn}
      [_] -> {:full, conn}
      [root_token | _] -> log_out_to_root(conn, session, stack, active, root_token)
    end
  end

  defp log_out_to_root(conn, session, stack, active, root_token) do
    root_user = Auth.get_user_by_session_token(root_token)

    cond do
      is_nil(root_user) ->
        # The root token no longer resolves (revoked by an admin, role change,
        # expiry) — nothing to switch back to, so drain everything.
        {:full, conn}

      acting?(session) ->
        case leave_organization(conn) do
          {:ok, conn, user} -> {:switched, conn, user}
          _ -> {:full, conn}
        end

      true ->
        if live_socket_id = session["live_socket_id"] do
          PhoenixKitWeb.Users.Auth.broadcast_disconnect_for_socket(live_socket_id)
        end

        # The account leaves this browser: so do its push notifications here.
        forget_push(conn, active)
        Auth.delete_user_session_token(active)
        new_stack = List.delete(stack, active)

        conn =
          conn
          |> put_session(@stack_key, new_stack)
          |> drop_own(active)
          |> put_active_token(root_token)
          |> forget_account(active)

        {:switched, conn, root_user}
    end
  end

  defp end_organization!(conn) do
    {:ok, conn, _user} = leave_organization(conn)
    conn
  end

  @doc "Deletes every stack token from the DB (used by 'Log out all')."
  def delete_all_stack_tokens(conn) do
    conn |> get_session() |> stack_tokens() |> Enum.each(&Auth.delete_user_session_token/1)
    conn
  end

  # --- durable stack (see "Surviving a lost session" above) ---

  @doc "Mirrors an added account only while this browser remembers its root identity."
  def persist_account(conn, token) do
    case remembered_root(conn) do
      nil ->
        conn

      root ->
        {tokens, organization, _active} = read_state(conn, root)
        write_persisted(conn, root, tokens ++ [token], organization, token)
    end
  end

  defp persist_organization(conn, token) do
    case remembered_root(conn) do
      nil ->
        conn

      root ->
        {tokens, _organization, _active} = read_state(conn, root)
        write_persisted(conn, root, tokens, token, token)
    end
  end

  defp remember_active(conn, token) do
    case remembered_root(conn) do
      nil ->
        conn

      root ->
        {tokens, organization, current} = read_state(conn, root)
        active = if token in tokens or token == organization, do: token

        if active == current,
          do: conn,
          else: write_persisted(conn, root, tokens, organization, active)
    end
  end

  @doc "Stops mirroring one account, including after remember-me has been disabled."
  def forget_account(conn, token) do
    case WebAuth.remembered_token(conn) do
      nil ->
        conn

      root ->
        {tokens, organization, active} = read_state(conn, root)

        if token in tokens or token == organization do
          write_persisted(
            conn,
            root,
            List.delete(tokens, token),
            if(organization != token, do: organization),
            if(active != token, do: active)
          )
        else
          conn
        end
    end
  end

  defp forget_organization(conn) do
    case WebAuth.remembered_token(conn) do
      nil ->
        conn

      root ->
        {tokens, _organization, _active} = read_state(conn, root)
        write_persisted(conn, root, tokens, nil, nil)
    end
  end

  @doc """
  Re-issues the durable mirror bound to `root` unchanged, with a fresh lifetime, so it lasts
  as long as the remember-me cookie that was just re-issued with it. Nothing to re-issue (no
  mirror, or one bound to another root) leaves `conn` as it is.
  """
  @spec renew_persisted_accounts(Plug.Conn.t(), binary()) :: Plug.Conn.t()
  def renew_persisted_accounts(conn, root) when is_binary(root) do
    case read_state(conn, root) do
      {[], nil, _active} -> conn
      {tokens, organization, active} -> write_persisted(conn, root, tokens, organization, active)
    end
  end

  @doc "Drops the durable mirror when its remembered identity ends or is replaced."
  def forget_persisted_accounts(conn) do
    conn = put_private(conn, :pk_persisted_accounts, :cleared)

    if Map.has_key?(fetch_cookies(conn).req_cookies, @accounts_cookie) or
         Map.has_key?(conn.resp_cookies, @accounts_cookie),
       do: delete_resp_cookie(conn, @accounts_cookie, accounts_cookie_delete_options()),
       else: conn
  end

  @doc """
  Restores added accounts and the separate organization slot around the remembered
  root. Ordinary accounts require multi-session; a bound organization survives
  independently of that switch. Old mirrors without an organization key work.
  """
  def restore_persisted_accounts(conn, root_token) do
    {tokens, organization, active} = original = read_state(conn, root_token)
    multi = Settings.get_boolean_setting("multi_session_enabled", false)
    root_live = resolves_to_active_user?(root_token)
    accounts = if multi and root_live, do: Enum.filter(tokens, &ordinary_token?/1), else: []

    organization =
      if root_live and active == organization and
           Enum.any?([root_token | accounts], &bound_organization?(organization, &1)),
         do: organization

    live = accounts ++ List.wrap(organization)
    active = if active in live, do: active

    # The mirror holds only accounts the user added themselves (an impersonation is never
    # written there), so the ordinary ones come back as their own; an organization does not.
    conn =
      conn
      |> restore_stack(root_token, live)
      |> put_session(@own_key, accounts)
      |> restore_active(active)

    conn =
      if organization,
        do: put_session(conn, @organization_key, organization),
        else: delete_session(conn, @organization_key)

    cond do
      live == [] -> forget_persisted_accounts(conn)
      original == {accounts, organization, active} -> conn
      true -> write_persisted(conn, root_token, accounts, organization, active)
    end
  end

  defp ordinary_token?(token),
    do: match?(%Auth.User{managed_by_members: false}, root_user_from_token(token))

  defp bound_organization?(token, root_token) when is_binary(token) and is_binary(root_token) do
    case {Auth.get_user_by_session_token(token), Auth.get_session_token_record(root_token)} do
      {%Auth.User{managed_by_members: true, acting_session_uuid: parent, is_active: true},
       %{uuid: parent}} ->
        true

      _ ->
        false
    end
  end

  defp bound_organization?(_, _), do: false

  # The token of the stack (not the slot itself) whose session row the organization's
  # session is bound to, or nil.
  defp bound_person_token(organization, stack) when is_binary(organization) do
    case Auth.get_user_by_session_token(organization) do
      %Auth.User{managed_by_members: true, acting_session_uuid: parent, is_active: true}
      when is_binary(parent) ->
        stack |> List.delete(organization) |> find_token_by_ref(parent)

      _ ->
        nil
    end
  end

  defp bound_person_token(_organization, _stack), do: nil

  defp person_user(token) when is_binary(token), do: root_user_from_token(token)
  defp person_user(_token), do: nil

  defp restore_active(conn, nil), do: conn
  defp restore_active(conn, token), do: put_active_token(conn, token)
  defp restore_stack(conn, _root, []), do: conn
  defp restore_stack(conn, root, tokens), do: put_session(conn, @stack_key, [root | tokens])

  defp remembered_root(conn),
    do: if(WebAuth.remember_me_enabled?(), do: WebAuth.remembered_token(conn))

  defp resolves_to_active_user?(token), do: match?(%Auth.User{}, root_user_from_token(token))

  defp read_state(conn, expected_root) do
    case conn.private[:pk_persisted_accounts] do
      {^expected_root, tokens, organization, active} -> {tokens, organization, active}
      :cleared -> {[], nil, nil}
      _ -> read_cookie_state(conn, expected_root)
    end
  end

  defp read_cookie_state(conn, expected_root) do
    conn = fetch_cookies(conn, signed: [@accounts_cookie])

    case conn.cookies[@accounts_cookie] do
      %{root: ^expected_root, accounts: tokens} = value when is_list(tokens) ->
        tokens = Enum.filter(tokens, &is_binary/1)

        organization =
          case Map.get(value, :organization) do
            token when is_binary(token) -> token
            _ -> nil
          end

        active = Map.get(value, :active)
        {tokens, organization, if(active in tokens or active == organization, do: active)}

      _ ->
        {[], nil, nil}
    end
  end

  defp write_persisted(conn, _root, [], nil, _active), do: forget_persisted_accounts(conn)

  defp write_persisted(conn, root, tokens, organization, active) do
    kept = tokens |> Enum.uniq() |> Enum.take(-(@max_accounts - 1))
    active = if active in kept or active == organization, do: active
    value = %{root: root, accounts: kept, organization: organization, active: active}

    conn
    |> put_private(:pk_persisted_accounts, {root, kept, organization, active})
    |> put_resp_cookie(@accounts_cookie, value, accounts_cookie_options())
  end

  # Shares the remember-me lifetime deliberately: the mirror exists to last
  # exactly as long as the identity it hangs off, never a day longer.
  defp accounts_cookie_options do
    [
      sign: true,
      max_age: WebAuth.remember_me_max_age(),
      same_site: "Lax",
      http_only: true,
      secure: true
    ]
  end

  defp accounts_cookie_delete_options do
    Keyword.take(accounts_cookie_options(), [:same_site, :http_only, :secure])
  end

  # --- internal ---

  # Used for account-switching operations (add/switch): rotates the session ID
  # and drops the CSRF token to prevent session fixation attacks, while
  # preserving all existing session data (configure_session(renew: true) only
  # rotates the id — it does not clear conn.private[:plug_session]).
  defp renew_and_put_active_token(conn, token) do
    Plug.CSRFProtection.delete_csrf_token()

    conn
    |> configure_session(renew: true)
    |> put_active_token(token)
  end

  defp put_active_token(conn, token) do
    conn
    |> put_session(:user_token, token)
    |> put_session(:live_socket_id, Sessions.live_socket_id(token))
  end

  defp already_in_stack?(stack, %Auth.User{} = user) do
    Enum.any?(stack, fn token ->
      case Auth.get_user_by_session_token(token) do
        %Auth.User{uuid: uuid} -> uuid == user.uuid
        _ -> false
      end
    end)
  end

  defp find_token_by_ref(stack, ref) do
    Enum.find(stack, fn token ->
      match?(%{uuid: ^ref}, Auth.get_session_token_record(token))
    end)
  end

  defp root_user(session) do
    case stack_tokens(session) do
      [root_token | _] -> root_user_from_token(root_token)
      _ -> nil
    end
  end

  # The root account decides both whether the switcher is offered and who may
  # impersonate, so it must be resolved through the SAME active-user filter the
  # plugs and `switch_to/2` apply. Resolving it with a bare token lookup left
  # a deactivated Owner/Admin — a principal the system has explicitly cut off —
  # holding a still-valid cookie that these two entry points accepted, letting
  # them mint a fresh session as another live user.
  defp root_user_from_token(root_token) do
    case root_token |> Auth.get_user_by_session_token() |> Auth.ensure_active_user() do
      %Auth.User{managed_by_members: false} = user -> user
      _ -> nil
    end
  end

  # `notify: false` leaves `target_uuid` empty, which is what decides a
  # notification: switching between two accounts signed in in the same browser
  # is the person's own doing, and nobody else is affected.
  defp log_event(action, actor, target, opts \\ [])

  defp log_event(action, %Auth.User{} = actor, %Auth.User{} = target, opts) do
    PhoenixKit.Activity.log(%{
      action: action,
      module: "users",
      mode: "auto",
      actor_uuid: actor.uuid,
      resource_type: "user",
      resource_uuid: target.uuid,
      target_uuid: if(Keyword.get(opts, :notify, true), do: target.uuid),
      metadata: %{"email" => target.email, "actor_role" => "admin"}
    })
  rescue
    _ -> :ok
  end

  defp log_event(_action, _actor, _target, _opts), do: :ok

  # A refused impersonation. `target` is a `%User{}` when one was resolved and a
  # bare uuid when the actor was turned away before the lookup; either way the
  # row names what was reached for. No `target_uuid` — see `impersonate/2`.
  defp log_impersonation_refused(%Auth.User{} = actor, target, reason) do
    {target_uuid, target_email} = refusal_target(target)

    PhoenixKit.Activity.log(%{
      action: "session.impersonation_refused",
      module: "users",
      mode: "auto",
      actor_uuid: actor.uuid,
      resource_type: "user",
      resource_uuid: target_uuid,
      target_uuid: nil,
      metadata:
        %{"reason" => to_string(reason), "email" => target_email}
        |> Enum.reject(fn {_k, v} -> is_nil(v) end)
        |> Map.new()
    })
  rescue
    _ -> :ok
  end

  defp log_impersonation_refused(_actor, _target, _reason), do: :ok

  defp refusal_target(%Auth.User{uuid: uuid, email: email}), do: {uuid, email}
  defp refusal_target(uuid) when is_binary(uuid), do: {uuid, nil}
  defp refusal_target(_target), do: {nil, nil}
end
