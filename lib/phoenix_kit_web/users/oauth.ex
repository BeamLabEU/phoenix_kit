if Code.ensure_loaded?(Ueberauth) do
  defmodule PhoenixKitWeb.Users.OAuth do
    @moduledoc """
    OAuth authentication controller using Ueberauth with dynamic provider configuration.

    This controller uses `Ueberauth.run_request/4` and `Ueberauth.run_callback/4` for
    dynamic OAuth invocation, eliminating compile-time configuration requirements.
    OAuth credentials are loaded from database at runtime.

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
    # NOTE: No `plug Ueberauth` - we call Ueberauth.run_request/4 and run_callback/4 dynamically

    alias PhoenixKit.Config
    alias PhoenixKit.Settings
    alias PhoenixKit.Users.Auth
    alias PhoenixKit.Users.Auth.Scope
    alias PhoenixKit.Users.OAuth
    alias PhoenixKit.Users.OAuthConfig
    alias PhoenixKit.Users.Setup
    alias PhoenixKit.Utils.IpAddress
    alias PhoenixKit.Utils.Routes
    alias PhoenixKitWeb.Plugs.EnsureOAuthScheme
    alias PhoenixKitWeb.Users.Auth, as: UserAuth
    alias PhoenixKitWeb.Users.MultiSession

    require Logger

    # Session key used to signal that an OAuth flow was started from the
    # "Add account" modal. Distinct from :oauth_return_to and the settings
    # provider-link flow. Value is "add_account" when set.
    @add_account_intent_key :oauth_add_account_intent

    # Map provider names (strings) to strategy modules
    @provider_strategies %{
      "google" => Ueberauth.Strategy.Google,
      "github" => Ueberauth.Strategy.Github,
      "facebook" => Ueberauth.Strategy.Facebook
    }

    @doc """
    Initiates OAuth authentication flow.

    Uses `Ueberauth.run_request/4` for dynamic OAuth invocation,
    reading credentials from database at runtime.
    """
    def request(conn, %{"add_account" => "1"} = params) do
      if MultiSession.acting?(get_session(conn)) do
        conn
        |> put_flash(:error, gettext("Return to your own account before adding another account."))
        |> redirect(to: Routes.safe_destination(conn, scope: conn_scope(conn)))
      else
        request_provider(conn, params)
      end
    end

    def request(conn, params), do: request_provider(conn, params)

    defp request_provider(conn, %{"provider" => provider} = params) do
      Logger.debug("PhoenixKit OAuth request for provider: #{provider}")

      # Check if OAuth is enabled in settings
      if oauth_enabled_in_settings?() do
        # Check if provider is supported and enabled
        case validate_provider(provider) do
          {:ok, strategy_module} ->
            handle_oauth_request(conn, provider, strategy_module, params)

          {:error, :unknown_provider} ->
            Logger.warning("PhoenixKit OAuth: Unknown provider '#{provider}'")

            conn
            |> put_flash(
              :error,
              gettext("Unknown OAuth provider: %{provider}", provider: provider)
            )
            |> redirect(to: Routes.path("/users/log-in"))

          {:error, :provider_disabled} ->
            Logger.warning("PhoenixKit OAuth: Provider '#{provider}' is disabled in settings")

            conn
            |> put_flash(
              :error,
              gettext("OAuth provider '%{provider}' is currently disabled.", provider: provider)
            )
            |> redirect(to: Routes.path("/users/log-in"))

          {:error, :no_credentials} ->
            Logger.warning(
              "PhoenixKit OAuth: No credentials configured for provider '#{provider}'"
            )

            conn
            |> put_flash(
              :error,
              gettext(
                "OAuth provider '%{provider}' is not configured. Please contact your administrator.",
                provider: provider
              )
            )
            |> redirect(to: Routes.path("/users/log-in"))
        end
      else
        Logger.warning("PhoenixKit OAuth: OAuth is disabled in settings")

        conn
        |> put_flash(
          :error,
          gettext(
            "OAuth authentication is currently disabled. Please contact your administrator to enable it."
          )
        )
        |> redirect(to: Routes.path("/users/log-in"))
      end
    end

    defp handle_oauth_request(conn, provider, strategy_module, params) do
      # Store referral_code, return_to, and add-account intent in session.
      # The add-account intent is set when the request comes from the "Add account"
      # modal (add_account=1 query param). It is consumed and cleared in the callback.
      conn =
        conn
        |> maybe_put_session(:oauth_referral_code, params["referral_code"])
        |> maybe_put_session(:oauth_return_to, params["return_to"])
        |> maybe_set_add_account_intent(params)

      # Dynamic Ueberauth call - reads credentials from Application env
      # (configured by EnsureOAuthConfig plug)
      Ueberauth.run_request(conn, provider, provider_config(conn, provider, strategy_module))
    end

    # The options of one dynamic Ueberauth call, the same for the request and
    # the callback phase (the provider compares the `redirect_uri` of the two).
    #
    # `run_request/4` and `run_callback/4` take the strategy options from this
    # tuple alone and never look at `config :ueberauth, Ueberauth, providers:`,
    # so the options PhoenixKit runs a provider with (GitHub's `user:email`
    # scope, Google's `allow_unverified_email`) have to be in it.
    #
    # `:callback_url` is the address `EnsureOAuthScheme` resolved. Without it
    # Ueberauth builds the URL from the raw `Host` header, which behind a proxy
    # that rewrites `Host` is the upstream's name (Ueberauth 0.12 stopped
    # reading `X-Forwarded-Host`).
    defp provider_config(conn, provider, strategy_module) do
      base_path = Config.UeberAuth.get_base_path()
      request_path = "#{base_path}/#{provider}"
      callback_path = "#{request_path}/callback"

      options =
        provider
        |> String.to_existing_atom()
        |> OAuthConfig.strategy_options()
        |> Keyword.merge(
          request_path: request_path,
          callback_path: callback_path,
          callback_url: EnsureOAuthScheme.callback_url(conn, mounted_path(conn, callback_path))
        )

      {strategy_module, options}
    end

    # As Ueberauth does for the callback path: below the router's mount point.
    defp mounted_path(conn, path), do: Path.join(["/" | conn.script_name] ++ [path])

    defp validate_provider(provider) do
      case Map.get(@provider_strategies, provider) do
        nil ->
          {:error, :unknown_provider}

        strategy_module ->
          # Check if provider is enabled in settings
          if Settings.get_boolean_setting("oauth_#{provider}_enabled", false) do
            # Check if credentials exist
            if Settings.has_oauth_credentials_direct?(String.to_existing_atom(provider)) do
              {:ok, strategy_module}
            else
              {:error, :no_credentials}
            end
          else
            {:error, :provider_disabled}
          end
      end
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

    defp oauth_enabled_in_settings? do
      Settings.get_boolean_setting("oauth_enabled", false)
    end

    @doc """
    Handles OAuth callback from provider.

    Uses `Ueberauth.run_callback/4` for dynamic OAuth invocation,
    then processes the result from conn.assigns.
    """
    def callback(conn, %{"provider" => provider} = _params) do
      Logger.debug("PhoenixKit OAuth callback for provider: #{provider}")

      case Map.get(@provider_strategies, provider) do
        nil ->
          Logger.error("PhoenixKit OAuth: Unknown provider in callback: #{provider}")

          conn
          |> put_flash(:error, gettext("Unknown OAuth provider: %{provider}", provider: provider))
          |> redirect(to: Routes.path("/users/log-in"))

        strategy_module ->
          # Dynamic Ueberauth callback - processes OAuth response
          conn =
            Ueberauth.run_callback(
              conn,
              provider,
              provider_config(conn, provider, strategy_module)
            )

          # Handle the result based on assigns set by Ueberauth
          handle_callback_result(conn)
      end
    end

    # Handle successful OAuth authentication
    defp handle_callback_result(%{assigns: %{ueberauth_auth: auth}} = conn) do
      track_geolocation = Settings.get_boolean_setting("track_registration_geolocation", false)
      ip_address = IpAddress.extract_from_conn(conn)
      referral_code = get_session(conn, :oauth_referral_code)
      return_to = get_session(conn, :oauth_return_to)
      # Consume the add-account marker immediately — regardless of outcome below.
      add_account_intent = get_session(conn, @add_account_intent_key)

      conn =
        conn
        |> delete_session(:oauth_referral_code)
        |> delete_session(:oauth_return_to)
        |> delete_session(@add_account_intent_key)

      opts = [
        track_geolocation: track_geolocation,
        ip_address: ip_address,
        referral_code: referral_code,
        first_owner: Setup.claim_from_conn(conn)
      ]

      case OAuth.handle_oauth_callback(auth, opts) do
        {:ok, user} ->
          Logger.info(
            "PhoenixKit: User #{user.uuid} (#{user.email}) authenticated via OAuth (#{auth.provider})"
          )

          # When the add-account intent is present AND the root session is still valid AND
          # the multi-session gate allows it, add the OAuth user to the stack instead of
          # performing a full login. This mirrors the password add_account/3 path.
          cond do
            add_account_intent == "add_account" and
                MultiSession.gate_allowed?(get_session(conn)) ->
              handle_oauth_add_account(conn, user, return_to)

            # Intent was set but the gate is now closed (setting toggled off, or the
            # root token expired). Don't silently replace the primary session with a
            # full login — surface it and return home.
            add_account_intent == "add_account" ->
              conn
              |> put_flash(:error, gettext("Account switching is currently disabled."))
              |> redirect(to: Routes.safe_destination(conn, scope: conn_scope(conn)))

            true ->
              flash_message =
                gettext("Successfully signed in with %{provider}!",
                  provider: format_provider_name(auth.provider)
                )

              # No checkbox in an OAuth round-trip, so persistence follows the
              # site-wide policy setting.
              login_params =
                Map.put(UserAuth.remember_me_params(), "return_to", return_to)

              conn
              |> put_flash(:info, flash_message)
              |> UserAuth.log_in_user(user, login_params)
          end

        {:error, %Ecto.Changeset{} = changeset} ->
          errors = format_changeset_errors(changeset)

          Logger.warning(
            "PhoenixKit: OAuth authentication failed for #{auth.info.email}: #{inspect(errors)}"
          )

          conn
          |> put_flash(:error, gettext("Authentication failed: %{errors}", errors: errors))
          |> redirect(to: Routes.path("/users/log-in"))

        {:error, :provider_email_unverified} ->
          # An account with this address already exists locally and the provider
          # did not assert that it verified the address, so attaching would be a
          # takeover. Say what happened — a legitimate owner needs to know that
          # signing in with a password is the way through, and that nothing is
          # broken on their side.
          Logger.warning(
            "PhoenixKit: OAuth link refused for #{auth.info.email} via #{auth.provider} — " <>
              "provider did not assert the address is verified and a local account already exists"
          )

          conn
          |> put_flash(
            :error,
            gettext(
              "An account already exists for that email address. Sign in with your password first, then connect this provider from your account settings."
            )
          )
          |> redirect(to: Routes.path("/users/log-in"))

        {:error, :provider_email_missing} ->
          # The provider gave no address to find or create an account by.
          # ueberauth_github 0.9 and ueberauth_google 0.14 report only an
          # address the provider verified, so this is also what an unverified
          # GitHub address looks like. Retrying will not help, so say what will.
          Logger.info(
            "PhoenixKit: OAuth sign-in refused via #{auth.provider} — " <>
              "the provider shared no verified email address"
          )

          conn
          |> put_flash(
            :error,
            gettext(
              "%{provider} did not share a verified email address for your account. Verify your email address with %{provider}, or use a different sign-in method.",
              provider: format_provider_name(auth.provider)
            )
          )
          |> redirect(to: Routes.path("/users/log-in"))

        {:error, :registration_disabled} ->
          # No new accounts anywhere while `allow_registration` is off. Said
          # plainly, because "authentication failed" would send someone to
          # retry a provider that is working perfectly well.
          Logger.info(
            "PhoenixKit: OAuth registration refused for #{auth.info.email} via " <>
              "#{auth.provider} — registration is disabled"
          )

          conn
          |> put_flash(
            :error,
            gettext("Registration is currently disabled. Contact an administrator for access.")
          )
          |> redirect(to: Routes.path("/users/log-in"))

        {:error, reason} ->
          Logger.error("PhoenixKit: OAuth authentication error: #{inspect(reason)}")

          conn
          |> put_flash(
            :error,
            gettext("Authentication failed. Please try again or use a different sign-in method.")
          )
          |> redirect(to: Routes.path("/users/log-in"))
      end
    end

    # Handle OAuth authentication failure
    defp handle_callback_result(%{assigns: %{ueberauth_failure: failure}} = conn) do
      error_message = format_ueberauth_failure(failure)
      Logger.warning("PhoenixKit: OAuth authentication failure: #{inspect(failure)}")

      conn
      # Clear every transient OAuth key so a later normal sign-in can't inherit
      # this abandoned attempt's redirect target or referral attribution.
      |> clear_oauth_session_keys()
      |> put_flash(:error, error_message)
      |> redirect(to: Routes.path("/users/log-in"))
    end

    # Handle unexpected callback without auth or failure
    defp handle_callback_result(conn) do
      Logger.error("PhoenixKit: Unexpected OAuth callback without auth or failure")

      conn
      # Clear every transient OAuth key so a later normal sign-in can't inherit
      # this abandoned attempt's redirect target or referral attribution.
      |> clear_oauth_session_keys()
      |> put_flash(:error, gettext("Authentication failed. Please try again."))
      |> redirect(to: Routes.path("/users/log-in"))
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
      end
    end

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

    # Private helper functions

    defp format_provider_name(provider) when is_atom(provider) do
      provider |> to_string() |> format_provider_name()
    end

    defp format_provider_name("google"), do: "Google"
    defp format_provider_name("github"), do: "GitHub"
    defp format_provider_name("facebook"), do: "Facebook"
    defp format_provider_name("twitter"), do: "Twitter"
    defp format_provider_name("microsoft"), do: "Microsoft"
    defp format_provider_name(provider), do: String.capitalize(provider)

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

    defp format_ueberauth_failure(%Ueberauth.Failure{errors: errors}) do
      case errors do
        [] ->
          gettext("Authentication failed. Please try again.")

        [%{message: message} | _] when is_binary(message) ->
          gettext("Authentication failed: %{message}", message: message)

        _ ->
          gettext("Authentication failed. Please try again.")
      end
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
