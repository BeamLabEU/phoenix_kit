defmodule PhoenixKitWeb.Live.Components.PasskeySignIn do
  @moduledoc """
  The passkey button of the sign-in block, as a self-contained LiveComponent.

  It exists so the passkey ceremony works on **any** LiveView, not only the
  log-in page: the host page needs no `handle_event` of its own. The `PasskeySignInComponent`
  hook sits on this component's root element, which must stay the root, and talks
  to the closest component (`pushEventTo(this.el)`), so the three events (`passkey_options`, `passkey_sign_in`,
  `passkey_failed`) never reach the host.

  Rendered by `PhoenixKitWeb.Components.SignInOptions.sign_in_options/1` when
  the options say passkey is on; a page that places it by hand passes:

    * `id` — unique component id, also the root element's DOM id (the error
      line's is `<id>-error`)
    * `return_to` — a local post-sign-in path or `nil` (checked again here)
    * `client_ip` — `PhoenixKit.SignInOptions` field of the same name, for the
      rate limit. It is `nil` when `for_page/2` ran anywhere but `mount/3` of a
      connected LiveView (the address is readable there only), and an unknown
      address is not limited, as at every other door: the passkey still has to
      verify, the limit is a brake on load.
    * `remember_me_selector` — CSS selector of the page's "Keep me logged in"
      checkbox, or `nil` when the page has none (the site's default then applies,
      as for every flow with nothing to tick)
    * `suggestions` — `true` only when the page has a field with
      `autocomplete="username webauthn"`: the hook then also starts the browser's
      passkey suggestions in it. Elsewhere it would only hold a challenge open.

  ## What stays where

  The challenge lives in this component's assigns, in the LiveView's process,
  and dies with the first answer whatever the result: nothing can be replayed
  and the browser never holds it. A verified passkey does not sign anyone in
  here. It mints a one-time token (`PhoenixKit.Users.Passkeys.mint_login_token/1`)
  and the component redirects to `PhoenixKitWeb.Users.PasskeyLoginComplete`,
  the only place a session is written. The rate limit counts before any lookup.

  A failure is shown inside the component, under the button: a component cannot
  put a flash on the page that holds it.
  """
  use PhoenixKitWeb, :live_component

  alias PhoenixKit.Users.Passkeys
  alias PhoenixKit.Users.RateLimiter
  alias PhoenixKit.Utils.Routes
  alias PhoenixKitWeb.Users.Auth

  @impl true
  def mount(socket) do
    {:ok, assign(socket, challenge: nil, error: nil)}
  end

  @impl true
  def update(assigns, socket) do
    {:ok,
     socket
     |> assign(:id, assigns.id)
     |> assign(:return_to, local_or_nil(assigns[:return_to]))
     |> assign(:client_ip, assigns[:client_ip])
     |> assign(:remember_me_selector, assigns[:remember_me_selector])
     |> assign(:suggestions, assigns[:suggestions] == true)}
  end

  @impl true
  def handle_event("passkey_options", params, socket) do
    if Passkeys.enabled?() do
      {challenge, options} = Passkeys.authentication_options()
      # The button clears an earlier failure; the suggestions the hook restarts
      # after one must not, or the message goes within a round trip.
      error = if conditional?(params), do: socket.assigns.error
      {:reply, %{options: options}, assign(socket, challenge: challenge, error: error)}
    else
      {:reply, %{}, socket}
    end
  end

  def handle_event("passkey_sign_in", params, socket) when is_map(params) do
    challenge = socket.assigns.challenge
    socket = assign(socket, :challenge, nil)

    # Rate limit first, before any lookup, as every public sign-in endpoint does.
    with :ok <- RateLimiter.check_passkey_login_rate_limit(socket.assigns.client_ip),
         %Wax.Challenge{} <- challenge,
         {:ok, user} <- Passkeys.authenticate(challenge, params),
         {:ok, token} <- Passkeys.mint_login_token(user) do
      path = Routes.path("/users/passkey/finish/#{token}") <> finish_query(socket, params)
      {:noreply, redirect(socket, to: path)}
    else
      {:error, :rate_limit_exceeded} ->
        {:noreply,
         assign(socket, :error, gettext("Too many attempts. Wait a minute and try again."))}

      _ ->
        {:noreply, assign(socket, :error, failed_message())}
    end
  end

  def handle_event("passkey_sign_in", _params, socket),
    do: {:noreply, assign(socket, challenge: nil, error: failed_message())}

  def handle_event("passkey_failed", _params, socket) do
    {:noreply, assign(socket, :error, failed_message())}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <%!-- The browser sends the hook's events to the closest component, this
         root; `phx-target` is what routes `render_hook/3` in tests to it. --%>
    <div
      id={@id}
      class={@error && "col-span-2"}
      phx-hook="PasskeySignInComponent"
      phx-target={@myself}
      data-remember-me={@remember_me_selector}
      data-passkey-suggestions={@suggestions}
    >
      <button type="button" data-passkey-sign-in class="btn btn-outline w-full gap-2">
        <.icon name="hero-finger-print" class="w-5 h-5" />
        {gettext("Passkey")}
      </button>
      <p :if={@error} id={"#{@id}-error"} role="alert" class="text-error text-sm mt-1">
        {@error}
      </p>
    </div>
    """
  end

  defp conditional?(params), do: is_map(params) and params["conditional"] == true

  # The page's checkbox decides when there is one; with none, the site's
  # default does (`Auth.remember_me_params/0`), never a hardcoded "true".
  defp finish_query(socket, params) do
    remember? =
      if socket.assigns.remember_me_selector,
        do: params["remember_me"] == "true",
        else: Auth.remember_me_default?()

    query =
      [
        {"remember_me", if(remember?, do: "true")},
        {"return_to", socket.assigns.return_to}
      ]
      |> Enum.reject(fn {_key, value} -> is_nil(value) end)
      |> URI.encode_query()

    if query == "", do: "", else: "?" <> query
  end

  defp local_or_nil(path), do: if(Routes.local_path?(path), do: path)

  defp failed_message do
    gettext("That passkey did not work. Try again, or sign in another way.")
  end
end
