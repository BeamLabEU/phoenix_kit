defmodule PhoenixKit.SignInOptions do
  @moduledoc """
  The ways in this site offers on a page: which of passkey, magic link, QR code,
  the OAuth providers and the methods modules add (`PhoenixKit.SignInMethod`)
  are on right now.

  This is the one place that list is made. The log-in and registration pages ask
  it, and so can any other page that wants to offer sign-in (a checkout, a
  paywall, a comment form): it shows exactly what the site's settings and
  enabled modules say, so a method added later, by core or by a module, appears
  there without a change.

  Draw the result with `PhoenixKitWeb.Components.SignInOptions.sign_in_options/1`,
  which renders the same block as the log-in page and carries `return_to`. A page
  that draws its own buttons reads the fields below and must treat `return_to`
  as untrusted (`PhoenixKit.Utils.Routes.local_path?/1`).

      # in a LiveView
      def mount(_params, _session, socket) do
        {:ok, assign(socket, :sign_in_options, SignInOptions.for_page(:login, socket: socket))}
      end

      <PhoenixKitWeb.Components.SignInOptions.sign_in_options
        options={@sign_in_options}
        return_to={@current_path}
      />

  A visitor who is already signed in (an authenticated scope, an impersonating
  admin included) is offered nothing: every field is empty and `any?/1` is
  false. Signing in again would renew the session and drop the browser's other
  accounts, and it matches `PhoenixKit.SignInMethod`, whose `:visible` checks
  only ever see the anonymous scope. The log-in and registration pages redirect
  a signed-in visitor before they ask; a page of your own does not, so this is
  the guard.

  ## Fields

    * `:page` — `:login` or `:register`.
    * `:passkey?` — passkey sign-in is on **and** the page can run it: only for
      `:login`, only when called with a LiveView `socket:` (the passkey ceremony
      needs a connected LiveView, so a controller page never gets it), and not
      on a host other than the site's own (`site_url`): a passkey belongs to
      that host, so the button could only fail anywhere else.
    * `:magic_link?` — the magic-link page for this `page` is open (for
      `:register`, registration itself has to be open too).
    * `:qr_code?` — QR sign-in is on (`:login` only).
    * `:oauth_providers` — providers with credentials
      (`PhoenixKit.Users.OAuthAvailability.configured_providers_cached/0`).
    * `:module_methods` — the enabled modules' methods that list this page and
      whose `:visible` check passes, labels already resolved
      (`PhoenixKit.SignInMethod.list/1`).
    * `:client_ip` — the visitor's address when `for_page/2` ran in `mount/3`
      of a connected LiveView, else `nil`. The passkey component rate-limits on
      it; an unknown address is not limited, as everywhere else in the kit.
  """

  alias PhoenixKit.Settings
  alias PhoenixKit.SignInMethod
  alias PhoenixKit.Users.Auth.Scope
  alias PhoenixKit.Users.OAuthAvailability
  alias PhoenixKit.Users.Passkeys
  alias PhoenixKit.Users.QrLogin
  alias PhoenixKit.Utils.IpAddress
  alias PhoenixKitWeb.Users.Auth

  @type page :: :login | :register

  @type t :: %__MODULE__{
          page: page(),
          passkey?: boolean(),
          magic_link?: boolean(),
          qr_code?: boolean(),
          oauth_providers: [atom()],
          module_methods: [SignInMethod.t()],
          client_ip: String.t() | nil
        }

  @enforce_keys [:page]
  defstruct [
    :page,
    :client_ip,
    passkey?: false,
    magic_link?: false,
    qr_code?: false,
    oauth_providers: [],
    module_methods: []
  ]

  @doc """
  The sign-in methods to offer on `page` (`:login` or `:register`; any other
  page is offered nothing).

  Options:

    * `:socket` — the `Phoenix.LiveView.Socket` of the page. Gives the host and
      scope the modules' `:visible` checks receive, makes passkey available, and
      records the visitor's address. **Call it from `mount/3`**: the address is
      readable there only.
    * `:host`, `:scope` — what `:visible` receives when there is no socket (a
      controller). Next to `socket:`, `:scope` is the fallback for a page outside
      the kit's live sessions, whose socket carries no scope assign: the
      signed-in guard and the `:visible` checks read it all the same. Passkey is
      never offered without a socket.

  Nothing here is cached beyond what the settings and the OAuth list already
  cache, so call it once per mount rather than on every render.
  """
  @spec for_page(page() | term(), keyword()) :: t()
  def for_page(page, opts \\ [])

  def for_page(page, opts) when page in [:login, :register] do
    socket = live_socket(opts[:socket])

    if signed_in?(socket, opts), do: %__MODULE__{page: page}, else: build(page, socket, opts)
  end

  def for_page(page, _opts), do: %__MODULE__{page: page}

  defp build(page, socket, opts) do
    %__MODULE__{
      page: page,
      passkey?: page == :login and socket != nil and Passkeys.enabled?() and own_host?(socket),
      magic_link?: magic_link?(page),
      qr_code?: page == :login and QrLogin.enabled?(),
      oauth_providers: OAuthAvailability.configured_providers_cached(),
      module_methods: module_methods(page, socket, opts),
      client_ip: client_ip(socket)
    }
  end

  @doc "Whether at least one method is on, so the block (and its divider) is worth drawing."
  @spec any?(t()) :: boolean()
  def any?(%__MODULE__{} = options) do
    options.passkey? or options.magic_link? or options.qr_code? or
      options.oauth_providers != [] or options.module_methods != []
  end

  defp signed_in?(socket, opts) do
    scope = current_scope(socket, opts)
    scope != nil and Scope.authenticated?(scope)
  end

  # The visitor's scope: the socket's own assign, or the `scope:` option. A host
  # page outside the kit's live sessions has no scope assign, so a `scope:` given
  # next to `socket:` must still reach the signed-in guard and the modules'
  # `:visible` checks — otherwise the guard silently never fires on exactly the
  # pages this option is for.
  defp current_scope(%Phoenix.LiveView.Socket{assigns: assigns}, opts),
    do: assigns[:phoenix_kit_current_scope] || opts[:scope]

  defp current_scope(nil, opts), do: opts[:scope]

  # The page's host, when the socket knows it (not outside a router), against the
  # host the passkeys belong to.
  defp own_host?(%Phoenix.LiveView.Socket{host_uri: %URI{host: host}}) when is_binary(host),
    do: String.downcase(host) == String.downcase(Passkeys.relying_party().rp_id)

  defp own_host?(_socket), do: true

  defp magic_link?(:login), do: Auth.magic_link_login_enabled?()

  # Registration has to be open at all, and magic-link registration on: the
  # request page checks both, so a button to it is shown under the same rule.
  defp magic_link?(:register) do
    Settings.get_boolean_setting("allow_registration", true) and
      Auth.magic_link_registration_enabled?()
  end

  defp module_methods(page, %Phoenix.LiveView.Socket{} = socket, opts),
    do: SignInMethod.for_socket(page, socket, current_scope(socket, opts))

  defp module_methods(page, nil, opts) do
    SignInMethod.list(%{page: page, host: opts[:host], scope: opts[:scope]})
  end

  defp client_ip(%Phoenix.LiveView.Socket{} = socket) do
    if Phoenix.LiveView.connected?(socket), do: IpAddress.client_address_from_socket(socket)
  end

  defp client_ip(nil), do: nil

  defp live_socket(%Phoenix.LiveView.Socket{} = socket), do: socket
  defp live_socket(_other), do: nil
end
