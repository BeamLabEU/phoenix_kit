defmodule PhoenixKitWeb.Live.Settings.IntegrationsAlertWatchersTest do
  @moduledoc """
  "Who is told when a connection stops working" on the website integrations
  page.
  """

  use PhoenixKitWeb.ConnCase, async: false

  alias PhoenixKit.Integrations.Watchers
  alias PhoenixKit.Test.ManagedOrganizationFixtures
  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Users.Permissions
  alias PhoenixKit.Utils.Routes

  @list_path Routes.path("/admin/settings/integrations")

  setup %{conn: conn} do
    {user, _token} = create_admin_user()
    admin_role = Roles.get_role_by_name("Admin")
    {:ok, _} = Permissions.grant_permission(admin_role.uuid, "integrations_system")

    %{conn: log_in_user(conn, user), user: user}
  end

  defp save(view, uuids) do
    view
    |> form("#integration-alert-watchers-form")
    |> render_submit(%{"watchers" => %{"uuids" => ["" | uuids]}})
  end

  test "says every Owner is told while nobody is chosen", %{conn: conn} do
    {:ok, view, _html} = live(conn, @list_path)

    assert has_element?(view, "#integration-alert-watchers-none")
  end

  test "saves the ticked people, and keeps them ticked", %{conn: conn, user: user} do
    {:ok, view, _html} = live(conn, @list_path)

    save(view, [user.uuid])

    assert Watchers.chosen() == [user.uuid]
    assert has_element?(view, "#integration-alert-watcher-#{user.uuid}[checked]")
    refute has_element?(view, "#integration-alert-watchers-none")
  end

  test "clearing every box goes back to the Owners", %{conn: conn, user: user} do
    {:ok, _} = Watchers.put([user.uuid])
    {:ok, view, _html} = live(conn, @list_path)

    save(view, [])

    assert Watchers.chosen() == []
    assert has_element?(view, "#integration-alert-watchers-none")
  end

  test "shows the contact address or name for a chosen managed organization", %{conn: conn} do
    org = ManagedOrganizationFixtures.organization()

    other =
      ManagedOrganizationFixtures.organization(%{contact_email: nil, organization_name: "Delta"})

    {:ok, _} = Watchers.put([org.uuid, other.uuid])

    {:ok, view, html} = live(conn, @list_path)

    assert has_element?(view, "#integration-alert-watchers-form", org.contact_email)
    assert has_element?(view, "#integration-alert-watchers-form", other.organization_name)
    refute html =~ org.email
    refute html =~ other.email
  end

  test "marks a chosen person who is no longer active", %{conn: conn, user: user} do
    {other, _token} = create_admin_user()
    {:ok, _} = Watchers.put([user.uuid, other.uuid])
    {:ok, _} = Auth.update_user_status(other, %{"is_active" => false})

    {:ok, view, _html} = live(conn, @list_path)

    assert has_element?(view, "#integration-alert-watcher-#{other.uuid}-inactive", "(inactive)")
    refute has_element?(view, "#integration-alert-watcher-#{user.uuid}-inactive")
    refute has_element?(view, "#integration-alert-watchers-inactive")
  end

  test "says the active Owners are told when nobody chosen is active", %{conn: conn, user: user} do
    {other, _token} = create_admin_user()
    {:ok, _} = Watchers.put([other.uuid])
    {:ok, _} = Auth.update_user_status(other, %{"is_active" => false})

    {:ok, view, _html} = live(conn, @list_path)

    assert has_element?(view, "#integration-alert-watchers-inactive", "every active Owner")
    refute has_element?(view, "#integration-alert-watchers-none")

    save(view, [other.uuid, user.uuid])

    refute has_element?(view, "#integration-alert-watchers-inactive")
  end

  test "refuses someone who stopped being a candidate while the page was open", %{conn: conn} do
    {other, _token} = create_admin_user()
    {:ok, view, _html} = live(conn, @list_path)
    assert has_element?(view, "#integration-alert-watcher-#{other.uuid}")
    {:ok, _} = Auth.update_user_status(other, %{"is_active" => false})

    html = save(view, [other.uuid])

    assert html =~ "Nothing was saved"
    assert Watchers.chosen() == []
  end

  test "refuses a payload of another shape and stays up", %{conn: conn} do
    {:ok, view, _html} = live(conn, @list_path)

    html = render_hook(view, "save_alert_watchers", %{"watchers" => "everybody"})

    assert html =~ "Nothing was saved"
    assert Watchers.chosen() == []
  end

  test "groups the boxes under a legend", %{conn: conn} do
    {:ok, view, _html} = live(conn, @list_path)

    assert has_element?(view, "#integration-alert-watchers-form fieldset legend")
  end

  test "refuses a uuid the page did not offer", %{conn: conn} do
    {:ok, view, _html} = live(conn, @list_path)

    html = save(view, [Ecto.UUID.generate()])

    assert html =~ "Nothing was saved"
    assert Watchers.chosen() == []
  end
end
