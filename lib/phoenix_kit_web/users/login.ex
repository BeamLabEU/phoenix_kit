defmodule PhoenixKitWeb.Users.Login do
  @moduledoc """
  LiveView for user authentication.

  Provides login functionality with support for both traditional password-based
  authentication and the other ways in the site has on (the block drawn by
  `PhoenixKitWeb.Components.SignInOptions` from `PhoenixKit.SignInOptions`; the
  passkey ceremony belongs to `PhoenixKitWeb.Live.Components.PasskeySignIn`).
  Tracks anonymous visitor sessions and respects system authentication settings.
  """
  use PhoenixKitWeb, :live_view

  alias PhoenixKit.Admin.Presence
  alias PhoenixKit.Settings
  alias PhoenixKit.SignInOptions
  alias PhoenixKit.Utils.Date, as: UtilsDate
  alias PhoenixKit.Utils.IpAddress
  alias PhoenixKit.Utils.Routes
  alias PhoenixKitWeb.Users.Auth
  alias PhoenixKitWeb.Users.AuthSEO
  alias PhoenixKitWeb.Users.EmailCarry

  def mount(params, session, socket) do
    socket = assign(socket, :page_title, gettext("Log in"))

    case Auth.maybe_redirect_authenticated(socket, params, session) do
      {:redirect, socket} ->
        {:ok, socket}

      :cont ->
        # Track anonymous visitor session
        if connected?(socket) do
          session_id = session["live_socket_id"] || generate_session_id()

          Presence.track_anonymous(session_id, %{
            connected_at: UtilsDate.utc_now(),
            ip_address: IpAddress.extract_from_socket(socket),
            user_agent: get_connect_info(socket, :user_agent),
            current_page: Routes.path("/users/log-in")
          })
        end

        # Get project title from settings (with Config fallback)
        project_title = PhoenixKit.Settings.get_project_title()
        allow_registration = Settings.get_boolean_setting("allow_registration", true)
        # The other ways in, from the one place that decides them (also read
        # from `mount/3`: the visitor's address, for the passkey rate limit,
        # is readable there only).
        sign_in_options = SignInOptions.for_page(:login, socket: socket)

        # Support both old :email flash and new :email_or_username flash for backwards compatibility
        # Then an address another sign-in page carried over (`?email=`):
        # see `EmailCarry`.
        email_or_username =
          Phoenix.Flash.get(socket.assigns.flash, :email_or_username) ||
            Phoenix.Flash.get(socket.assigns.flash, :email) ||
            EmailCarry.from_param(params)

        form = to_form(%{"email_or_username" => email_or_username}, as: "user")

        # Support return_to query param for post-login redirect (e.g., from guest checkout)
        return_to = sanitize_return_to(params["return_to"])

        seo = AuthSEO.seo_assigns("/users/log-in")

        socket =
          assign(socket,
            form: form,
            project_title: project_title,
            allow_registration: allow_registration,
            sign_in_options: sign_in_options,
            passkey_enabled: sign_in_options.passkey?,
            remember_me_available: Auth.remember_me_enabled?(),
            remember_me: Auth.remember_me_default?(),
            return_to: return_to,
            # What the "Email or Username" field holds, when it is an email
            # address: the Magic link and Create an account links carry it.
            carried_email: EmailCarry.carry(email_or_username),
            canonical_url: seo.canonical_url,
            hreflang_links: seo.hreflang_links
          )

        {:ok, EmailCarry.drop_from_address(socket), temporary_assigns: [form: form]}
    end
  end

  # The "Email or Username" field reports its value (that field alone: its own
  # `phx-change`, so the password never leaves the browser before the POST).
  def handle_event("email_typed", %{"user" => %{"email_or_username" => value}}, socket) do
    {:noreply, assign(socket, :carried_email, EmailCarry.carry(value))}
  end

  def handle_event("email_typed", _params, socket), do: {:noreply, socket}

  # A tab opened before an upgrade still runs the old bundle, whose passkey hook
  # sent its events to this page; since the button became a component of its
  # own they go there. Answer them with nothing rather than crash the page: the
  # old hook then has no options and does nothing, and a reload brings the new one.
  def handle_event("passkey_options", _params, socket), do: {:reply, %{}, socket}
  def handle_event("passkey_" <> _event, _params, socket), do: {:noreply, socket}

  defp generate_session_id do
    :crypto.strong_rand_bytes(16) |> Base.encode64()
  end

  # Only allow relative paths to prevent open redirect attacks
  defp sanitize_return_to(path) do
    if Routes.local_path?(path), do: path, else: nil
  end
end
