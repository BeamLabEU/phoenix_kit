defmodule PhoenixKitWeb.Live.EditPageHeadingsTest do
  @moduledoc """
  Core's own edit pages name the record: the tab says "Edit <name>", the header
  bar says "<name>" (linking to the record's page where it has one), and the
  trail stops at the list — no crumb for the record itself.
  """
  use PhoenixKitWeb.ConnCase, async: false

  alias PhoenixKit.Email.SendProfiles
  alias PhoenixKit.Integrations
  alias PhoenixKit.Integrations.Providers
  alias PhoenixKit.Modules.Storage
  alias PhoenixKit.Modules.Storage.VariantSets
  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Users.Permissions
  alias PhoenixKit.Users.RelationshipTypes
  alias PhoenixKit.Users.Roles
  alias PhoenixKit.Utils.Routes

  setup %{conn: conn} do
    {admin, _token} = create_admin_user()
    %{conn: log_in_user(conn, admin)}
  end

  # The header bar's title, its link (if any), and the crumbs before it.
  defp header(html) do
    doc = Floki.parse_document!(html)
    [title] = Floki.find(doc, "#pk-header-title")

    crumbs =
      doc
      |> Floki.find("#pk-header-crumbs > span:not(#pk-header-title) a")
      |> Enum.map(&String.trim(Floki.text(&1)))

    %{
      text: String.trim(Floki.text(title)),
      href: title |> Floki.attribute("href") |> List.first(),
      crumbs: crumbs
    }
  end

  defp assert_edit_page(view, html, name, opts \\ []) do
    assert page_title(view) =~ "Edit #{name}"

    header = header(html)
    assert header.text == name
    assert header.href == opts[:path]
    refute name in header.crumbs
    header
  end

  test "a user", %{conn: conn} do
    {:ok, user} =
      Auth.register_user(%{
        email: "edited_#{System.unique_integer([:positive])}@example.com",
        password: "TestPassword123!"
      })

    # No first or last name: the form names the user by their username.
    user = Repo.get!(Auth.User, user.uuid)
    {:ok, view, _} = live(conn, Routes.path("/admin/users/edit/#{user.uuid}"))

    assert_edit_page(view, render(view), user.username || user.email,
      path: Routes.path("/admin/users/view/#{user.uuid}")
    )
  end

  test "a relationship type", %{conn: conn} do
    {:ok, type} =
      RelationshipTypes.create_type(%{
        key: "supplier_#{System.unique_integer([:positive])}",
        name: "Supplier",
        from_kind: "person",
        to_kind: "organization",
        can_act: true,
        can_manage: false
      })

    {:ok, view, _} =
      live(conn, Routes.path("/admin/users/relationship-types/#{type.uuid}/edit"))

    header = assert_edit_page(view, render(view), "Supplier")
    assert "Relationship types" in header.crumbs
  end

  test "a new relationship type keeps its title", %{conn: conn} do
    {:ok, view, html} = live(conn, Routes.path("/admin/users/relationship-types/new"))

    assert page_title(view) =~ "New relationship type"
    assert header(html).text == "New relationship type"
  end

  test "an integration, renamed in place", %{conn: conn} do
    # The website integrations pages need their own key (see integrations_test.exs).
    {:ok, _} =
      Permissions.grant_permission(Roles.get_role_by_name("Admin").uuid, "integrations_system")

    {:ok, %{uuid: uuid}} = Integrations.add_connection("openrouter", "work")
    service = Providers.get("openrouter").name

    {:ok, view, _} = live(conn, Routes.path("/admin/settings/integrations/#{uuid}"))
    header = assert_edit_page(view, render(view), "#{service} · work")
    assert "Integrations" in header.crumbs

    html = render_hook(view, "rename_connection", %{"name" => "home"})
    assert_edit_page(view, html, "#{service} · home")
  end

  test "a send profile", %{conn: conn} do
    {:ok, %{uuid: uuid}} = Integrations.add_connection("smtp", "default")

    {:ok, profile} =
      SendProfiles.create_send_profile(%{
        name: "Marketing",
        integration_uuid: uuid,
        provider_kind: "smtp"
      })

    {:ok, view, _} =
      live(conn, Routes.path("/admin/settings/emails-bulk/#{profile.uuid}/edit"))

    header = assert_edit_page(view, render(view), "Marketing")
    assert "Emails Bulk" in header.crumbs
  end

  test "a storage bucket links to the bucket's page", %{conn: conn} do
    {:ok, bucket} =
      Storage.create_bucket(%{name: "Disk", provider: "local", endpoint: "/tmp/pk-heading"})

    {:ok, view, _} = live(conn, Routes.path("/admin/settings/media/buckets/#{bucket.uuid}/edit"))

    assert_edit_page(view, render(view), "Disk",
      path: Routes.path("/admin/settings/media/buckets/#{bucket.uuid}")
    )
  end

  test "a rendition", %{conn: conn} do
    {:ok, set} = VariantSets.create_variant_set(%{name: "Shop #{System.unique_integer()}"})

    {:ok, dimension} =
      Storage.create_dimension(
        %{name: "heading_thumb", width: 300, quality: 85, applies_to: "image"},
        set.uuid
      )

    {:ok, view, _} =
      live(conn, Routes.path("/admin/settings/media/renditions/#{dimension.uuid}/edit"))

    header = assert_edit_page(view, render(view), "heading_thumb")
    # The profile the rendition is in is its parent, and stays in the trail.
    assert set.name in header.crumbs
  end
end
