defmodule PhoenixKitWeb.Live.Settings.IntegrationFormSetupInstructionsTest do
  @moduledoc """
  The website-wide connection form shows a provider's setup instructions through
  the shared `setup_instructions/1` component, as the personal form does: open on
  a new connection, folded on a saved one, the redirect URI filled in, and the
  panel's id kept.
  """
  use PhoenixKitWeb.ConnCase, async: true

  alias PhoenixKit.Integrations
  alias PhoenixKit.Users.Permissions
  alias PhoenixKit.Utils.Routes

  @panel "details#integration-setup-instructions"

  setup %{conn: conn} do
    {user, _token} = create_admin_user()

    admin_role = Roles.get_role_by_name("Admin")
    {:ok, _} = Permissions.grant_permission(admin_role.uuid, "integrations_system")

    %{conn: log_in_user(conn, user)}
  end

  test "a new connection opens the instructions of its provider", %{conn: conn} do
    {:ok, view, _html} = live(conn, Routes.path("/admin/settings/integrations/new"))
    view |> element(~s(button[phx-value-provider="cloudflare_turnstile"])) |> render_click()

    assert has_element?(view, "#{@panel}[open]")
    assert has_element?(view, @panel, "Create a Turnstile widget")
    assert has_element?(view, @panel, "Cloudflare dashboard")
  end

  test "a step with {redirect_uri} gets the address of this page, not the placeholder", %{
    conn: conn
  } do
    {:ok, view, _html} = live(conn, Routes.path("/admin/settings/integrations/new"))
    view |> element(~s(button[phx-value-provider="google"])) |> render_click()

    assert has_element?(view, @panel, "Authorized redirect URIs")
    assert has_element?(view, "#{@panel} code", "/admin/settings/integrations/new")
    refute has_element?(view, @panel, "{redirect_uri}")
  end

  test "a saved connection folds them", %{conn: conn} do
    {:ok, %{uuid: uuid}} = Integrations.add_connection("cloudflare_turnstile", "site widget")

    {:ok, view, _html} = live(conn, Routes.path("/admin/settings/integrations/#{uuid}"))

    assert has_element?(view, @panel)
    refute has_element?(view, "#{@panel}[open]")
    assert has_element?(view, "#{@panel}[phx-mounted]")
  end
end
