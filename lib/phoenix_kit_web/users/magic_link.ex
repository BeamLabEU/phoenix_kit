defmodule PhoenixKitWeb.Users.MagicLink do
  @moduledoc """
  LiveView for magic link authentication.

  This LiveView handles the magic link authentication flow:
  1. User enters their email address
  2. System sends magic link to their email
  3. User clicks link to authenticate

  The magic link verification is handled by the controller, this LiveView
  handles the email input and confirmation flow.

  ## Following the link from another tab

  The page waiting for the link follows along when the link is opened
  elsewhere. Every request (a real one or not: the page must not tell whether
  the address has an account) gets a request id — the stored token row's
  uuid, or a random one of the same kind — which the page keeps in its state
  and puts in its address only encrypted (`?request=`, `Phoenix.Token.encrypt/4`),
  so a reload or reconnect subscribes again. `PhoenixKitWeb.Users.MagicLinkVerify`
  broadcasts `{:magic_link_redeemed, return_to}` on that request's topic
  (`PhoenixKit.Users.MagicLink.request_topic/1`) when the link signs someone
  in. The page then reloads itself (a full page load, so the browser's cookie
  is read) with `&redeemed=1`:

  - opened in this browser: the visitor is signed in now, and
    `Auth.maybe_redirect_authenticated/3` sends them to the page's
    `return_to`, where the link went too;
  - opened on another device or browser: this browser has no session, and
    gets none — the page says so and offers a new link.

  A newer request revokes the older links, so only the latest request is ever
  told. The waiting state ends when the link expires.
  """
  use PhoenixKitWeb, :live_view

  alias PhoenixKit.Admin.Presence
  alias PhoenixKit.Mailer
  alias PhoenixKit.Users.MagicLink
  alias PhoenixKit.Utils.Date, as: UtilsDate
  alias PhoenixKit.Utils.IpAddress
  alias PhoenixKit.Utils.RecipientLocale
  alias PhoenixKit.Utils.Routes
  alias PhoenixKitWeb.Users.Auth
  alias PhoenixKitWeb.Users.BotCheck
  alias PhoenixKitWeb.Users.EmailCarry

  @request_salt "phoenix_kit magic-link request"
  # A handle older than this no longer decrypts; the link itself is long dead.
  @request_handle_max_age 86_400

  @impl true
  def mount(params, session, socket) do
    case Auth.maybe_redirect_authenticated(socket, params, session) do
      {:redirect, socket} ->
        {:ok, socket}

      :cont ->
        # `magic_link_login_enabled` used to hide the button on the login page
        # and nothing else, so this route stayed open to anyone holding the URL.
        # Turning passwordless sign-in off is a security-posture decision, so it
        # has to close the route.
        if Auth.magic_link_login_enabled?() do
          mount_request_form(params, session, socket)
        else
          {:ok,
           socket
           |> put_flash(:error, gettext("Magic link sign-in is currently disabled."))
           |> redirect(to: Routes.path("/users/log-in"))}
        end
    end
  end

  defp mount_request_form(params, session, socket) do
    # Track anonymous visitor session
    if connected?(socket) do
      session_id = session["live_socket_id"] || generate_session_id()

      Presence.track_anonymous(session_id, %{
        connected_at: UtilsDate.utc_now(),
        ip_address: IpAddress.extract_from_socket(socket),
        user_agent: get_connect_info(socket, :user_agent),
        current_page: Routes.path("/users/magic-link")
      })
    end

    # An address another sign-in page carried over (`?email=`, see
    # `EmailCarry`). It stays out of this page's own address: `request_path/3`
    # builds that from `return_to` and the request handle only.
    form = to_form(%{"email" => EmailCarry.from_param(params) || ""}, as: "magic_link")

    # Carried into the emailed link so a user sent here from a protected
    # page still lands there after clicking it. Sanitized on the way in and
    # again on the way out.
    return_to = if Routes.local_path?(params["return_to"]), do: params["return_to"]

    {:ok,
     socket
     |> assign(:page_title, gettext("Magic Link Login"))
     |> assign(:form, form)
     |> assign(:sent, false)
     |> assign(:loading, false)
     |> assign(:error, nil)
     |> assign(:return_to, return_to)
     |> assign(:request_id, nil)
     |> assign(:request_handle, nil)
     |> assign(:request_notice, nil)
     # Connect info is readable during mount and nowhere else, so the address
     # the per-IP bucket needs at submit time has to be captured here.
     |> assign(:ip_address, IpAddress.client_address_from_socket(socket))
     |> resume_request(params)}
  end

  # A request this page made before a reload or reconnect (`?request=`). Only
  # a handle this server encrypted is honoured; anything else is ignored and
  # the page shows the plain form.
  defp resume_request(socket, %{"request" => handle} = params) when is_binary(handle) do
    case decrypt_request(socket, handle) do
      {:ok, request_id, issued_at} ->
        cond do
          # The link was used and this page reloaded to pick up the session,
          # but this browser has none: it was opened on another device or
          # browser. Nothing more to wait for.
          params["redeemed"] == "1" ->
            assign(socket, :request_notice, :elsewhere)

          seconds_left(issued_at) <= 0 ->
            assign(socket, :request_notice, :expired)

          true ->
            wait_for_request(socket, request_id, handle, issued_at)
        end

      :error ->
        socket
    end
  end

  defp resume_request(socket, _params), do: socket

  # Show "check your email" and listen for the link to be used, until it
  # expires. Subscribing only on the connected mount: the dead render has no
  # process to keep.
  defp wait_for_request(socket, request_id, handle, issued_at) do
    if connected?(socket) do
      if socket.assigns.request_id && socket.assigns.request_id != request_id,
        do: MagicLink.unsubscribe_request(socket.assigns.request_id)

      MagicLink.subscribe_request(request_id)

      Process.send_after(
        self(),
        {:magic_link_request_expired, request_id},
        seconds_left(issued_at) * 1000
      )
    end

    socket
    |> assign(:sent, true)
    |> assign(:request_id, request_id)
    |> assign(:request_handle, handle)
    |> assign(:request_notice, nil)
  end

  defp encrypt_request(socket, request_id, issued_at) do
    Phoenix.Token.encrypt(socket, @request_salt, %{"r" => request_id, "at" => issued_at})
  end

  defp decrypt_request(socket, handle) do
    case Phoenix.Token.decrypt(socket, @request_salt, handle, max_age: @request_handle_max_age) do
      {:ok, %{"r" => request_id, "at" => issued_at}}
      when is_binary(request_id) and is_integer(issued_at) ->
        {:ok, request_id, issued_at}

      _ ->
        :error
    end
  end

  defp seconds_left(issued_at) do
    issued_at + MagicLink.expiry_minutes() * 60 - System.system_time(:second)
  end

  # This page's own address (its locale segment and prefix as served) with a
  # new query. `page_path` is the path the page was reached at
  # (`handle_params/3`), so a patch or reload never changes the language.
  defp request_path(socket, return_to, extra) do
    base =
      case socket.assigns[:page_path] do
        path when is_binary(path) -> if Routes.local_path?(path), do: path
        _ -> nil
      end || Routes.path("/users/magic-link")

    query =
      [{"return_to", if(Routes.local_path?(return_to), do: return_to)} | extra]
      |> Enum.reject(fn {_key, value} -> is_nil(value) end)

    case query do
      [] -> base
      query -> base <> "?" <> URI.encode_query(query)
    end
  end

  @impl true
  def handle_params(_params, uri, socket) do
    {:noreply, assign(socket, :page_path, URI.parse(uri).path)}
  end

  @impl true
  def handle_event("validate", %{"magic_link" => magic_link_params}, socket) do
    form = to_form(magic_link_params, as: "magic_link")
    {:noreply, assign(socket, form: form)}
  end

  @impl true
  def handle_event("send_magic_link", %{"magic_link" => %{"email" => _}} = params, socket) do
    case BotCheck.run(socket, params, socket.assigns[:ip_address], "magic_link") do
      {:ok, socket} -> request_magic_link(params, socket)
      {:error, socket} -> {:noreply, socket}
    end
  end

  defp request_magic_link(%{"magic_link" => %{"email" => email}}, socket) do
    if valid_email?(email) do
      form = to_form(%{"email" => email}, as: "magic_link")

      {:noreply,
       socket
       |> assign(:form, form)
       |> assign(:loading, true)
       |> assign(:error, nil)
       |> send_magic_link_async(email, socket.assigns[:return_to], socket.assigns[:ip_address])}
    else
      form = to_form(%{"email" => email}, as: "magic_link")

      {:noreply,
       socket
       |> assign(:form, form)
       |> assign(:error, gettext("Please enter a valid email address"))}
    end
  end

  # Same sentence and the same request handle whatever the outcome: a
  # distinct "sent!" message for registered addresses turned this page into
  # an account-existence oracle despite the rate limit. The request id of an
  # address with no link is a random UUIDv7, like a real token row's, and
  # the handle is encrypted, so the address bar tells nothing either.
  @impl true
  def handle_async(:send_magic_link, {:ok, result}, socket) do
    request_id =
      case result do
        {:ok, _user, request_id} -> request_id
        _no_link -> UUIDv7.generate()
      end

    issued_at = System.system_time(:second)
    handle = encrypt_request(socket, request_id, issued_at)

    {:noreply,
     socket
     |> assign(:loading, false)
     |> wait_for_request(request_id, handle, issued_at)
     |> put_flash(:info, gettext("If that email address exists, a magic link has been sent."))
     # Into the address, so a reload or a reconnect keeps waiting. A patch:
     # same LiveView, no remount.
     |> push_patch(to: request_path(socket, socket.assigns.return_to, [{"request", handle}]))}
  end

  @impl true
  def handle_async(:send_magic_link, {:exit, _reason}, socket) do
    {:noreply,
     socket
     |> assign(:loading, false)
     |> assign(:error, gettext("Failed to send magic link. Please try again."))}
  end

  # The link was used. Reload this page — a full page load, so the browser's
  # cookie is read: signed in here, the mount sends the visitor on to
  # `return_to`; not signed in here (the link was opened on another device or
  # browser), the page says so. This page gets no session from the message.
  @impl true
  def handle_info({:magic_link_redeemed, return_to}, socket) do
    if socket.assigns.request_id, do: MagicLink.unsubscribe_request(socket.assigns.request_id)

    return_to = if Routes.local_path?(return_to), do: return_to, else: socket.assigns.return_to

    {:noreply,
     redirect(socket,
       to:
         request_path(socket, return_to, [
           {"request", socket.assigns.request_handle},
           {"redeemed", "1"}
         ])
     )}
  end

  def handle_info({:magic_link_request_expired, request_id}, socket) do
    if socket.assigns.request_id == request_id do
      MagicLink.unsubscribe_request(request_id)

      {:noreply,
       socket
       |> assign(:sent, false)
       |> assign(:request_id, nil)
       |> assign(:request_notice, :expired)}
    else
      {:noreply, socket}
    end
  end

  def handle_info(_msg, socket), do: {:noreply, socket}

  # Send magic link email to user and handle response
  # The text and the link in one language: the person's saved one, else the
  # page's they asked from.
  defp send_magic_link_email_to_user(user, token, request_id, return_to, page_locale) do
    locale = RecipientLocale.for_mail(user, page_locale)

    magic_link_url =
      RecipientLocale.in_locale(locale, fn -> MagicLink.magic_link_url(token) end) <>
        Routes.return_to_query(return_to)

    case Mailer.send_magic_link_email(user, magic_link_url, locale: locale) do
      {:ok, _} -> {:ok, user, request_id}
      {:error, reason} -> {:error, reason}
    end
  end

  # Process the magic link sending in the background
  defp send_magic_link_async(socket, email, return_to, ip_address) do
    # Read here: the task below is another process, with no page language.
    page_locale = socket.assigns[:current_locale]

    Phoenix.LiveView.start_async(socket, :send_magic_link, fn ->
      case MagicLink.request_magic_link(email, ip_address) do
        {:ok, user, token, request_id} ->
          send_magic_link_email_to_user(user, token, request_id, return_to, page_locale)

        {:error, :user_not_found} ->
          # For security, we simulate the same delay as successful case
          Process.sleep(100)
          {:error, :user_not_found}

        {:error, reason} ->
          {:error, reason}
      end
    end)
  end

  # Simple email validation
  defp valid_email?(email) when is_binary(email) do
    String.match?(email, ~r/^[^\s]+@[^\s]+\.[^\s]+$/)
  end

  defp generate_session_id do
    :crypto.strong_rand_bytes(16) |> Base.encode64()
  end
end
