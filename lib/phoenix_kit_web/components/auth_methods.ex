defmodule PhoenixKitWeb.Components.AuthMethods do
  @moduledoc """
  The other ways in, at the top of the sign-in and sign-up pages: passkey,
  magic link, QR code, the OAuth providers and the sign-in methods modules add
  (`sign_in_method_links/1`), two short buttons to a row, then an "or" divider
  before the email form.

  At the top, because a site with several providers grows a long list, and at
  the bottom of the page that list ended up off the screen. Each button is named
  by the method alone ("Magic link", "Google"): the page's heading already says
  whether it signs in or creates an account.

      <.auth_methods :if={@any_method?}>
        <.link navigate={...} class="btn btn-outline w-full">Magic link</.link>
        <OAuthButtons.provider_links providers={@oauth_providers} />
      </.auth_methods>

  A page does not build this by hand: `PhoenixKit.SignInOptions.for_page/2`
  decides which methods are on and
  `PhoenixKitWeb.Components.SignInOptions.sign_in_options/1` draws them in this
  block, for the log-in page and for any other page alike.

  The children are the grid's cells: give each one `w-full`. An odd last cell
  spans both columns. Render the component only when at least one method is
  on, or the divider stands alone.
  """
  use Phoenix.Component
  use Gettext, backend: PhoenixKitWeb.Gettext

  alias PhoenixKit.SignInMethod
  alias PhoenixKit.Utils.Routes
  alias PhoenixKitWeb.Components.Core.Icon

  attr :id, :string, default: "auth-methods"
  slot :inner_block, required: true

  def auth_methods(assigns) do
    ~H"""
    <div id={@id}>
      <div class="grid grid-cols-2 gap-2 [&>*:last-child:nth-child(odd)]:col-span-2">
        {render_slot(@inner_block)}
      </div>
      <%!-- mb-1: the form below adds its fieldset's and the first label's own
           padding, so this evens the space on both sides of the line. --%>
      <div class="divider mt-3 mb-1 text-sm text-base-content/60">{gettext("or")}</div>
    </div>
    """
  end

  @doc """
  One button per sign-in method a module adds (`PhoenixKit.SignInMethod`), for the
  end of the grid, after the built-in methods. Renders the links only, with no
  wrapper, so each one is a cell of the caller's grid. Each is a plain link
  (the target is a controller) to the method's path without a locale, carrying
  the page's `return_to`.
  """
  attr :methods, :list,
    required: true,
    doc:
      "structs from `PhoenixKit.SignInMethod.for_socket/2` (or `list/1`); one whose label function gives no usable text is skipped"

  attr :return_to, :string, default: nil

  def sign_in_method_links(assigns) do
    ~H"""
    <.link
      :for={{method, label} <- labelled(@methods)}
      id={"sign-in-method-#{method.id}"}
      href={Routes.path(method.path, locale: :none) <> Routes.return_to_query(@return_to)}
      class="btn btn-outline w-full gap-2"
    >
      <Icon.icon :if={method.icon} name={method.icon} class="w-5 h-5" />
      <span>{label}</span>
    </.link>
    """
  end

  # The pages hand over methods whose labels are already resolved; a method
  # that still carries a label function is resolved here, and one with no
  # usable label is left out.
  defp labelled(methods) do
    for method <- methods, label = SignInMethod.label(method), do: {method, label}
  end
end
