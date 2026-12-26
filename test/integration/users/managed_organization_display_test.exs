defmodule PhoenixKit.Users.ManagedOrganizationDisplayTest do
  @moduledoc """
  A managed organization signs in with nobody's address: its `email` is an
  `org-<uuid>@organization.invalid` placeholder. The projections other code
  renders from carry what it takes to name it without that placeholder.
  """
  use PhoenixKit.DataCase, async: true

  alias PhoenixKit.Activity
  alias PhoenixKit.Test.ManagedOrganizationFixtures, as: F
  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Users.Auth.User
  alias PhoenixKit.Users.ManagedOrganizations

  setup do
    {actor, _admin} = F.admin_actor()
    manager = F.person()

    {:ok, org} =
      ManagedOrganizations.create(
        actor,
        %{organization_name: "Acme Works", contact_email: "office@acme.example"},
        manager.uuid
      )

    %{org: org}
  end

  test "display_name of the loaded organization is its name", %{org: org} do
    assert String.ends_with?(org.email, ".invalid")
    assert User.display_name(org) == "Acme Works"
  end

  test "get_user_for_selection carries the fields to name it", %{org: org} do
    row = Auth.get_user_for_selection(org.uuid)

    assert row.managed_by_members
    assert row.organization_name == "Acme Works"
    assert User.delivery_email(row) == "office@acme.example"
  end

  test "resolve_resource_users: the address to show is the contact address", %{org: org} do
    users = Activity.resolve_resource_users([%{resource_type: "user", resource_uuid: org.uuid}])

    assert User.delivery_email(users[org.uuid]) == "office@acme.example"
    assert users[org.uuid].organization_name == "Acme Works"
  end
end
