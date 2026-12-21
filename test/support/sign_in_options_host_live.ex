defmodule PhoenixKitWeb.Test.SignInOptionsHostLive do
  @moduledoc """
  Stand-in for a host's own page that offers sign-in (a checkout, say), backing
  `PhoenixKitWeb.SignInOptionsTest`.

  It asks `PhoenixKit.SignInOptions.for_page/2` in `mount/3` and draws
  `sign_in_options/1`, and **defines no `handle_event`**: the passkey ceremony
  has to complete through the component alone. The session names the page
  (`"page"`, default `"login"`) and the `"return_to"` it passes; `"late"` asks
  for the options after `mount/3` instead of in it. Not routed;
  rendered with `Phoenix.LiveViewTest.live_isolated/3`.
  """
  use Phoenix.LiveView

  alias PhoenixKit.SignInOptions

  @impl true
  def mount(_params, session, socket) do
    page = if session["page"] == "register", do: :register, else: :login

    socket = assign(socket, return_to: session["return_to"], page: page)

    # `"late"`: asked after `mount/3`, where the visitor's address cannot be read.
    if session["late"] && connected?(socket) do
      send(self(), :ask_late)
      {:ok, assign(socket, options: SignInOptions.for_page(page))}
    else
      {:ok, assign(socket, options: SignInOptions.for_page(page, socket: socket))}
    end
  end

  @impl true
  def handle_info(:ask_late, socket) do
    {:noreply,
     assign(socket, options: SignInOptions.for_page(socket.assigns.page, socket: socket))}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <main id="host-page">
      <PhoenixKitWeb.Components.SignInOptions.sign_in_options
        options={@options}
        return_to={@return_to}
      />
    </main>
    """
  end
end
