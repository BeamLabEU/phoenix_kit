if Code.ensure_loaded?(Ueberauth) do
  defmodule PhoenixKitWeb.Users.OAuth do
    @moduledoc """
    The sign-in by provider at `/users/auth/:provider`.

    The provider is looked up in `PhoenixKit.SignInProvider`: PhoenixKit's own handler or a
    module's talks to it. Everything that decides who gets in is here and in
    `PhoenixKit.Users.OAuth`. The keys are read from the database on each request.

    This controller requires the following optional dependencies to be installed:
    - ueberauth
    - ueberauth_google (for Google Sign-In)
    - ueberauth_github (for GitHub Sign-In)
    - ueberauth_facebook (for Facebook Sign-In)

    If these dependencies are not installed, a fallback controller will be used instead.

    ## Add-account via OAuth

    When the request action receives `add_account=1` as a query parameter it sets a
    short-lived session key `:oauth_add_account_intent` to `"add_account"`. The callback
    reads and immediately clears this key. When it is present AND there is a valid root
    user AND `MultiSession.gate_allowed?/1` is true, the callback adds the OAuth-
    authenticated user to the multi-session stack via `MultiSession.add_authenticated_user/2`
    instead of performing a full login.

    The marker is distinct from `:oauth_return_to` and `:oauth_referral_code` and does NOT
    interact with the existing settings-page provider-link flow (which has no session marker
    at all and is handled by a separate LiveView).
    """

    use PhoenixKitWeb, :controller

    plug PhoenixKitWeb.Plugs.EnsureOAuthScheme
    plug PhoenixKitWeb.Plugs.EnsureOAuthConfig
    # NOTE: No `plug Ueberauth` - the handlers run their strategies dynamically

    alias PhoenixKit.Settings
    alias PhoenixKit.SignInProvider
    alias PhoenixKit.SignInProvider.Context
    alias PhoenixKit.Users.Auth
    alias PhoenixKit.Users.Auth.Scope
    alias PhoenixKit.Users.OAuth
    alias PhoenixKit.Users.Setup
    alias PhoenixKit.Utils.IpAddress
    alias PhoenixKit.Utils.Routes
    alias PhoenixKitWeb.Users.Auth, as: UserAuth
    alias PhoenixKitWeb.Users.MultiSession

    require Logger

    # Session key used to signal that an OAuth flow was started from the
    # "Add account" modal. Distinct from :oauth_return_to and the settings
    # provider-link flow. Value is "add_account" when set.
    @add_account_intent_key :oauth_add_account_intent

    @doc """
    Sends the browser to the provider.
    """
    def request(conn, %{"add_account" => "1"} = params) do
      if MultiSession.acting?(get_session(conn)) do
        conn
        |> put_flash(:error, return_to_own_account())
        |> redirect(to: Routes.safe_destination(conn, scope: conn_scope(conn)))
      else
        request_provider(conn, params)
      end
    end

    def request(conn, params), do: request_provider(conn, params)

    defp request_provider(conn, %{"provider" => name} = params) do
      Logger.debug("PhoenixKit OAuth request for provider: #{inspect(name)}")

      case available_provider(name) do
        {:ok, provider} -> start_sign_in(conn, provider, params)
        {:error, refusal} -> refuse(conn, name, refusal)
      end
    end

    # The checks of both phases, in this order. A refusal is answered the same in both.
    defp available_provider(name) do
      with :ok <- check(Settings.get_boolean_setting("oauth_enabled", false), :oauth_disabled),
           {:ok, provider} <- fetch_provider(name),
           :ok <- check(provider_enabled?(provider), :provider_disabled),
           :ok <- check(Settings.has_oauth_credentials_direct?(provider.id), :no_credentials) do
        {:ok, provider}
      end
    end

    defp check(true, _refusal), do: :ok
    defp check(_, refusal), do: {:error, refusal}

    # A name that is not a provider and a provider nobody serves get one answer.
    defp fetch_provider(name) do
      with :error <- SignInProvider.fetch(name), do: {:error, :unavailable}
    end

    defp provider_enabled?(provider),
      do: Settings.get_boolean_setting("oauth_#{provider.id}_enabled", false)

    defp refuse(conn, name, refusal) do
      Logger.warning("PhoenixKit OAuth: sign-in with #{inspect(name)} refused: #{refusal}")

      to_log_in(conn, :error, refusal_message(refusal, name))
    end

    defp refusal_message(:oauth_disabled, _name) do
      gettext(
        "OAuth authentication is currently disabled. Please contact your administrator to enable it."
      )
    end

    defp refusal_message(:unavailable, _name),
      do: gettext("Sign-in with this provider is not available.")

    defp refusal_message(:provider_disabled, name),
      do: gettext("OAuth provider '%{provider}' is currently disabled.", provider: name)

    defp refusal_message(:no_credentials, name) do
      gettext(
        "OAuth provider '%{provider}' is not configured. Please contact your administrator.",
        provider: name
      )
    end

    defp start_sign_in(conn, provider, params) do
      # Set or cleared: the referral code, the return address and the add-account
      # mark of an earlier attempt must not ride along with this one.
      conn =
        conn
        |> maybe_put_session(:oauth_referral_code, params["referral_code"])
        |> maybe_put_session(:oauth_return_to, params["return_to"])
        |> maybe_set_add_account_intent(params)

      case SignInProvider.request(provider, conn, Context.new(conn, provider)) do
        {:ok, conn} -> deliver(conn)
        {:error, conn, _failure} -> failed(conn)
      end
    end

    # A redirect the handler prepared and did not send.
    defp deliver(%Plug.Conn{state: state} = conn) when state in [:unset, :set],
      do: send_resp(conn, conn.status, conn.resp_body || "")

    defp deliver(conn), do: conn

    # One message whatever went wrong: what a provider or a strategy says can hold a token.
    # A response the handler sent itself cannot be taken back.
    defp failed(%Plug.Conn{state: state} = conn)
         when state in [:unset, :set, :set_chunked, :set_file] do
      conn
      |> clear_oauth_session_keys()
      |> to_log_in(:error, gettext("Authentication failed. Please try again."))
    end

    defp failed(conn), do: conn

    defp to_log_in(conn, kind, message) do
      conn
      |> put_flash(kind, message)
      |> redirect(to: Routes.path("/users/log-in"))
    end

    # Set-or-CLEAR, never leave the previous attempt's value behind. A no-op on
    # nil meant an abandoned OAuth attempt handed its stale return_to or
    # referral attribution to whatever login came next.
    defp maybe_put_session(conn, key, nil), do: delete_session(conn, key)
    defp maybe_put_session(conn, key, value), do: put_session(conn, key, value)

    defp maybe_set_add_account_intent(conn, %{"add_account" => "1"}) do
      put_session(conn, @add_account_intent_key, "add_account")
    end

    defp maybe_set_add_account_intent(conn, _params),
      do: delete_session(conn, @add_account_intent_key)

    defp clear_oauth_session_keys(conn) do
      conn
      |> delete_session(:oauth_referral_code)
      |> delete_session(:oauth_return_to)
      |> delete_session(@add_account_intent_key)
    end

    # What the first phase kept, taken out of the session whatever comes of the return.
    defp take_attempt(conn) do
      attempt = %{
        referral_code: get_session(conn, :oauth_referral_code),
        return_to: get_session(conn, :oauth_return_to),
        add_account?: get_session(conn, @add_account_intent_key) == "add_account"
      }

      {clear_oauth_session_keys(conn), attempt}
    end

    @doc """
    Takes the browser back from the provider.
    """
    def callback(conn, %{"provider" => name} = _params) do
      Logger.debug("PhoenixKit OAuth callback for provider: #{inspect(name)}")

      {conn, attempt} = take_attempt(conn)

      # Asked again: a provider switched off, or its keys removed, while the person was
      # away signs nobody in.
      case available_provider(name) do
        {:ok, provider} -> finish(conn, provider, attempt)
        {:error, refusal} -> refuse(conn, name, refusal)
      end
    end

    # Nothing of the account side runs unless the handler came back with an identity.
    defp finish(conn, provider, attempt) do
      case SignInProvider.callback(provider, conn, Context.new(conn, provider)) do
        {:ok, conn, identity} ->
          sign_in(conn, provider, identity, attempt)

        {:error, conn, failure} ->
          Logger.warning(
            "PhoenixKit: OAuth authentication failure via #{provider.id}: " <>
              failure_code(failure)
          )

          failed(conn)
      end
    end

    defp failure_code(:cancelled), do: "cancelled"
    defp failure_code({:failed, code}), do: code

    # The log names the account, the provider and the reason, never an address.
    defp sign_in(conn, provider, identity, attempt) do
      name = Atom.to_string(provider.id)

      opts = [
        track_geolocation: Settings.get_boolean_setting("track_registration_geolocation", false),
        ip_address: IpAddress.extract_from_conn(conn),
        referral_code: attempt.referral_code,
        first_owner: Setup.claim_from_conn(conn)
      ]

      case OAuth.sign_in(name, identity, opts) do
        {:ok, user} ->
          Logger.info("PhoenixKit: User #{user.uuid} authenticated via OAuth (#{name})")
          signed_in(conn, user, provider, attempt)

        {:error, %Ecto.Changeset{} = changeset} ->
          Logger.warning(
            "PhoenixKit: OAuth authentication failed via #{name}: " <>
              "refused fields #{inspect(Keyword.keys(changeset.errors))}"
          )

          to_log_in(
            conn,
            :error,
            gettext("Authentication failed: %{errors}",
              errors: format_changeset_errors(changeset)
            )
          )

        {:error, :provider_email_unverified} ->
          # An account with this address already exists locally and the provider
          # did not assert that it verified the address, so attaching would be a
          # takeover. Say what happened — a legitimate owner needs to know that
          # signing in with a password is the way through, and that nothing is
          # broken on their side.
          Logger.warning(
            "PhoenixKit: OAuth link refused via #{name} — provider did not assert the " <>
              "address is verified and a local account already exists"
          )

          to_log_in(
            conn,
            :error,
            gettext(
              "An account already exists for that email address. Sign in with your password first, then connect this provider from your account settings."
            )
          )

        {:error, :provider_email_missing} ->
          # The provider gave no address to find or create an account by.
          # ueberauth_github 0.9 and ueberauth_google 0.14 report only an
          # address the provider verified, so this is also what an unverified
          # GitHub address looks like. Retrying will not help, so say what will.
          Logger.info(
            "PhoenixKit: OAuth sign-in refused via #{name} — " <>
              "the provider shared no verified email address"
          )

          to_log_in(
            conn,
            :error,
            gettext(
              "%{provider} did not share a verified email address for your account. Verify your email address with %{provider}, or use a different sign-in method.",
              provider: provider.name
            )
          )

        {:error, :registration_disabled} ->
          # No new accounts anywhere while `allow_registration` is off. Said
          # plainly, because "authentication failed" would send someone to
          # retry a provider that is working perfectly well.
          Logger.info(
            "PhoenixKit: OAuth registration refused via #{name} — registration is disabled"
          )

          to_log_in(
            conn,
            :error,
            gettext("Registration is currently disabled. Contact an administrator for access.")
          )

        {:error, reason} ->
          reason = if is_atom(reason), do: reason, else: :unexpected
          Logger.error("PhoenixKit: OAuth authentication error via #{name}: #{inspect(reason)}")

          to_log_in(
            conn,
            :error,
            gettext("Authentication failed. Please try again or use a different sign-in method.")
          )
      end
    end

    # When the add-account intent is present AND the root session is still valid AND
    # the multi-session gate allows it, add the OAuth user to the stack instead of
    # performing a full login. This mirrors the password add_account/3 path.
    defp signed_in(conn, user, provider, %{return_to: return_to} = attempt) do
      cond do
        attempt.add_account? and MultiSession.gate_allowed?(get_session(conn)) ->
          handle_oauth_add_account(conn, user, return_to)

        # Intent was set but the gate is now closed (setting toggled off, or the
        # root token expired). Don't silently replace the primary session with a
        # full login — surface it and return home.
        attempt.add_account? ->
          conn
          |> put_flash(:error, gettext("Account switching is currently disabled."))
          |> redirect(to: Routes.safe_destination(conn, scope: conn_scope(conn)))

        true ->
          flash_message =
            gettext("Successfully signed in with %{provider}!", provider: provider.name)

          # No checkbox in an OAuth round-trip, so persistence follows the
          # site-wide policy setting.
          login_params = Map.put(UserAuth.remember_me_params(), "return_to", return_to)

          conn
          |> put_flash(:info, flash_message)
          |> UserAuth.log_in_user(user, login_params)
      end
    end

    # Adds an OAuth-authenticated user to the multi-session stack.
    # Mirrors the error handling of Session.add_account/2.
    defp handle_oauth_add_account(conn, user, return_to) do
      case MultiSession.add_authenticated_user(conn, user) do
        {:ok, conn} ->
          conn
          |> put_flash(:info, gettext("Account added."))
          |> redirect_back(return_to)

        {:error, :stack_full} ->
          conn
          |> put_flash(:error, gettext("Maximum number of accounts reached."))
          |> redirect_back(return_to)

        {:error, :already_in_stack} ->
          conn
          |> put_flash(:error, gettext("That account is already in your session."))
          |> redirect_back(return_to)

        {:error, :inactive} ->
          conn
          |> put_flash(:error, gettext("That account is inactive."))
          |> redirect_back(return_to)

        # The person entered an organization while they were at the provider.
        {:error, :acting_organization} ->
          conn
          |> put_flash(:error, return_to_own_account())
          |> redirect_back(return_to)
      end
    end

    defp return_to_own_account,
      do: gettext("Return to your own account before adding another account.")

    defp redirect_back(conn, return_to) do
      redirect(conn,
        to: Routes.safe_destination(conn, scope: conn_scope(conn), return_to: return_to)
      )
    end

    # Read from the SESSION, not from assigns: `handle_oauth_add_account/3` has
    # already activated the newly added account by the time `redirect_back/2`
    # runs, while `conn.assigns[:phoenix_kit_current_user]` still describes the
    # account that started the OAuth round-trip. (This controller also runs on
    # the `phoenix_kit_auto_setup` pipeline, which never assigns a scope at
    # all.) `Scope.for_user(nil)` is anonymous — the right answer when the
    # session carries no valid token.
    defp conn_scope(conn) do
      conn
      |> get_session(:user_token)
      |> case do
        token when is_binary(token) -> Auth.get_user_by_session_token(token)
        _ -> nil
      end
      # Same reason as the twin in `PhoenixKitWeb.Users.Session`: a deactivated
      # account resolves to anonymous, not to itself.
      |> Auth.ensure_active_user()
      |> Scope.for_user()
    end

    defp format_changeset_errors(changeset) do
      Ecto.Changeset.traverse_errors(changeset, fn {msg, opts} ->
        Enum.reduce(opts, msg, fn {key, value}, acc ->
          String.replace(acc, "%{#{key}}", to_string(value))
        end)
      end)
      |> Enum.map_join("; ", fn {field, errors} ->
        "#{field}: #{Enum.join(errors, ", ")}"
      end)
    end
  end
else
  # Fallback controller when Ueberauth is not loaded
  defmodule PhoenixKitWeb.Users.OAuth do
    @moduledoc """
    Fallback OAuth controller when Ueberauth dependencies are not installed.

    This controller provides user-friendly error messages when OAuth authentication
    is attempted but the required dependencies are not installed.

    To enable OAuth authentication, add the following dependencies to your mix.exs:

        {:ueberauth, "~> 0.12"},
        {:ueberauth_google, "~> 0.14"}   # For Google Sign-In

    Then configure the providers in your config.exs as described in the PhoenixKit documentation.
    """

    use PhoenixKitWeb, :controller

    alias PhoenixKit.Utils.Routes

    require Logger

    @doc """
    Handles OAuth request when Ueberauth is not available.
    """
    def request(conn, %{"provider" => provider}) do
      Logger.warning(
        "PhoenixKit OAuth: Attempted to use #{provider} authentication but Ueberauth dependencies are not installed"
      )

      conn
      |> put_flash(
        :error,
        gettext(
          "OAuth authentication is not available. Please install the required dependencies (ueberauth, ueberauth_%{provider}) and configure your application. See PhoenixKit documentation for details.",
          provider: provider
        )
      )
      |> redirect(to: Routes.path("/users/log-in"))
    end

    @doc """
    Handles OAuth callback when Ueberauth is not available.
    """
    def callback(conn, _params) do
      Logger.error(
        "PhoenixKit OAuth: Received OAuth callback but Ueberauth dependencies are not installed"
      )

      conn
      |> put_flash(
        :error,
        gettext("OAuth authentication is not configured. Please contact your administrator.")
      )
      |> redirect(to: Routes.path("/users/log-in"))
    end
  end
end
