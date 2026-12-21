defmodule PhoenixKitWeb.Components.SignInOptions do
  @moduledoc """
  The block of other ways in that the log-in and registration pages show, for any
  page: passkey, magic link, QR code, the OAuth providers and the methods
  modules add, in two columns, then an "or" divider.

  What it draws is decided by `PhoenixKit.SignInOptions.for_page/2` and nothing
  else, so the block on your page is always the one on the log-in page: a method
  the site turns off disappears, one core or a module adds appears, with no
  change on your side. Renders nothing while no method is on.

      # mount/3 of a LiveView
      assign(socket, :sign_in_options, PhoenixKit.SignInOptions.for_page(:login, socket: socket))

      <PhoenixKitWeb.Components.SignInOptions.sign_in_options
        options={@sign_in_options}
        return_to={~p"/checkout"}
      />

  Every link carries `return_to` (only a local path travels, checked with
  `PhoenixKit.Utils.Routes.local_path?/1`); the passkey carries it through its
  one-time token. The links are plain `href`s, so the component works in a
  controller page as well; the log-in and registration pages pass
  `links={:navigate}` to keep their LiveView navigation.

  ## Passkey on any LiveView

  The passkey button is `PhoenixKitWeb.Live.Components.PasskeySignIn`, a
  LiveComponent that owns the challenge and answers the hook's events itself, so
  the host LiveView defines no `handle_event`. It appears only when
  `for_page/2` was given the LiveView's `socket:`, and needs the bundle's
  `PasskeySignInComponent` hook (`phoenix_kit.js`) on the page, as any kit LiveView
  component does.
  """
  use Phoenix.Component
  use Gettext, backend: PhoenixKitWeb.Gettext

  alias PhoenixKit.SignInOptions
  alias PhoenixKit.Utils.Routes
  alias PhoenixKitWeb.Components.AuthMethods
  alias PhoenixKitWeb.Components.Core.Icons
  alias PhoenixKitWeb.Components.OAuthButtons
  alias PhoenixKitWeb.Live.Components.PasskeySignIn
  alias PhoenixKitWeb.Users.EmailCarry

  attr :options, SignInOptions,
    required: true,
    doc: "from `PhoenixKit.SignInOptions.for_page/2`"

  attr :return_to, :string,
    default: nil,
    doc: "where to land after signing in; a local path, anything else is dropped"

  attr :links, :atom,
    default: :href,
    values: [:href, :navigate],
    doc: "`:navigate` for a LiveView page that links to the kit's own LiveViews"

  attr :carried_email, :string,
    default: nil,
    doc: "an address the visitor typed, carried to the magic-link page (`EmailCarry`)"

  attr :id, :string,
    default: "auth-methods",
    doc: "the wrapper's DOM id; the passkey button's is `<id>-passkey`"

  attr :remember_me_selector, :string,
    default: nil,
    doc: "selector of the page's \"Keep me logged in\" checkbox, if it has one"

  attr :suggestions, :boolean,
    default: false,
    doc: "the page has an `autocomplete=\"username webauthn\"` field (the log-in page)"

  def sign_in_options(assigns) do
    assigns = assign(assigns, :any?, SignInOptions.any?(assigns.options))

    ~H"""
    <AuthMethods.auth_methods :if={@any?} id={@id}>
      <.live_component
        :if={@options.passkey?}
        module={PasskeySignIn}
        id={"#{@id}-passkey"}
        return_to={@return_to}
        client_ip={@options.client_ip}
        remember_me_selector={@remember_me_selector}
        suggestions={@suggestions}
      />
      <.kit_link
        :if={@options.magic_link?}
        id={magic_link_id(@options.page)}
        links={@links}
        to={EmailCarry.path(magic_link_path(@options.page), @return_to, @carried_email)}
      >
        <Icons.icon_email class="w-5 h-5" />
        {gettext("Magic link")}
      </.kit_link>
      <.kit_link
        :if={@options.qr_code?}
        links={@links}
        to={Routes.path("/users/qr-login") <> Routes.return_to_query(@return_to)}
      >
        <Icons.icon_qr_code class="w-5 h-5" />
        {gettext("QR code")}
      </.kit_link>
      <OAuthButtons.provider_links providers={@options.oauth_providers} return_to={@return_to} />
      <AuthMethods.sign_in_method_links methods={@options.module_methods} return_to={@return_to} />
    </AuthMethods.auth_methods>
    """
  end

  attr :id, :string, default: nil
  attr :links, :atom, required: true
  attr :to, :string, required: true
  slot :inner_block, required: true

  defp kit_link(%{links: :navigate} = assigns) do
    ~H"""
    <.link id={@id} navigate={@to} class="btn btn-outline w-full gap-2">
      {render_slot(@inner_block)}
    </.link>
    """
  end

  defp kit_link(assigns) do
    ~H"""
    <.link id={@id} href={@to} class="btn btn-outline w-full gap-2">
      {render_slot(@inner_block)}
    </.link>
    """
  end

  defp magic_link_path(:login), do: "/users/magic-link"
  defp magic_link_path(:register), do: "/users/register/magic-link"

  defp magic_link_id(:login), do: "login-magic-link"
  defp magic_link_id(:register), do: "register-magic-link"
end
