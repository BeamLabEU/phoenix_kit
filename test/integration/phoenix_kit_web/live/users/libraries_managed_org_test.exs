defmodule PhoenixKitWeb.Live.Users.LibrariesManagedOrgTest do
  @moduledoc """
  A library owned by a managed organization is listed by its contact address,
  never by the organization's `.invalid` placeholder email.
  """
  use PhoenixKitWeb.ConnCase, async: false

  alias PhoenixKit.Modules.Storage
  alias PhoenixKit.Test.ManagedOrganizationFixtures, as: F
  alias PhoenixKit.Test.Repo
  alias PhoenixKit.Users.ManagedOrganizations
  alias PhoenixKit.Utils.Routes

  test "the admin's list of other people's libraries names the organization's address",
       %{conn: conn} do
    {actor, _admin} = F.admin_actor()

    {:ok, org} =
      ManagedOrganizations.create(
        actor,
        %{organization_name: "Acme Works", contact_email: "office@acme.example"},
        F.person().uuid
      )

    slug = "acme#{System.unique_integer([:positive])}"

    Repo.insert!(%Storage.Library{
      name: "Acme files",
      kind: "user",
      owner_uuid: org.uuid,
      visibility: "private",
      key_prefix: slug,
      slug: slug
    })

    {admin, _token} = create_admin_user()
    {:ok, _view, html} = live(log_in_user(conn, admin), Routes.path("/admin/libraries"))

    assert html =~ "Acme files"
    assert html =~ "office@acme.example"
    refute html =~ org.email
  end
end
