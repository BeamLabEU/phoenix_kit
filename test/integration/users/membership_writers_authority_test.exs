defmodule PhoenixKit.Integration.Users.MembershipWritersAuthorityTest do
  @moduledoc """
  Who may write `users.organization_uuid`: with `actor:` only an Owner or
  Admin in their own session, and only toward an active organization account.
  Without `actor:` the call is the system's own. Invitation acceptance is
  authorized by the invitation, and refuses a target that cannot take members.
  """
  use PhoenixKit.DataCase, async: false

  alias PhoenixKit.Test.ManagedOrganizationFixtures, as: F
  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Users.Auth.User
  alias PhoenixKit.Users.Invitations
  alias PhoenixKit.Users.ManagedOrganizations.Actor
  alias PhoenixKit.Users.OrganizationInvitation
  alias PhoenixKit.Users.Roles
  alias PhoenixKit.Users.ScopeNotifier

  setup do
    {admin, admin_user} = F.admin_actor()
    holder_user = F.person()
    {:ok, _} = Roles.assign_role(holder_user, F.role(["users"]).name)

    %{
      admin: admin,
      admin_user: admin_user,
      holder: actor_of(holder_user),
      org: F.organization(%{organization_name: "Birch AS", managed_by_members: false}),
      person: F.person()
    }
  end

  defp actor_of(user) do
    {token, _row} = F.session(user)
    {:ok, actor} = Actor.from_session(%{"user_token" => token})
    actor
  end

  defp tie(user), do: Repo.get!(User, user.uuid).organization_uuid

  defp attach!(person, org) do
    {:ok, person} = Auth.set_organization(person, org.uuid)
    person
  end

  defp managed_org, do: F.organization(%{organization_name: "Managed"})

  defp inactive_org,
    do: F.organization(%{managed_by_members: false, is_active: false})

  describe "set_organization/3 with actor:" do
    test "refuses a users-permission holder and an explicit nil", ctx do
      for actor <- [ctx.holder, nil, ctx.admin_user.uuid] do
        assert {:error, :forbidden} =
                 Auth.set_organization(ctx.person, ctx.org.uuid, actor: actor)
      end

      assert tie(ctx.person) == nil
    end

    test "lets an Admin attach, and tells the person's open pages", ctx do
      :ok = ScopeNotifier.subscribe(ctx.person.uuid)

      assert {:ok, %User{}} = Auth.set_organization(ctx.person, ctx.org.uuid, actor: ctx.admin)
      assert tie(ctx.person) == ctx.org.uuid

      uuid = ctx.person.uuid
      assert_receive {:phoenix_kit_scope_roles_updated, ^uuid}
    end

    test "refuses a managed or deactivated organization and a person", ctx do
      for target <- [managed_org(), inactive_org(), F.person()] do
        assert {:error, _} = Auth.set_organization(ctx.person, target.uuid, actor: ctx.admin)
      end

      assert tie(ctx.person) == nil
    end

    test "even the system cannot point a tie at a deactivated organization", ctx do
      assert {:error, :organization_not_active} =
               Auth.set_organization(ctx.person, inactive_org().uuid)

      assert tie(ctx.person) == nil
    end
  end

  describe "remove_from_organization/2 with actor:" do
    test "refuses a users-permission holder and an explicit nil", ctx do
      person = attach!(ctx.person, ctx.org)

      for actor <- [ctx.holder, nil] do
        assert {:error, :forbidden} = Auth.remove_from_organization(person, actor: actor)
      end

      assert tie(person) == ctx.org.uuid
    end

    test "lets an Admin remove, and tells the person's open pages", ctx do
      person = attach!(ctx.person, ctx.org)
      :ok = ScopeNotifier.subscribe(person.uuid)

      assert {:ok, %User{organization_uuid: nil}} =
               Auth.remove_from_organization(person, actor: ctx.admin)

      assert tie(person) == nil
      uuid = person.uuid
      assert_receive {:phoenix_kit_scope_roles_updated, ^uuid}
    end

    test "an Admin can clear a tie that points at no organization", ctx do
      other = F.person()
      person = F.person(%{organization_uuid: other.uuid})

      assert {:ok, _} = Auth.remove_from_organization(person, actor: ctx.admin)
      assert tie(person) == nil
    end
  end

  describe "change_account_type/3" do
    test "refuses a tie written by a users-permission holder", ctx do
      attrs = %{"account_type" => "person", "organization_uuid" => ctx.org.uuid}

      assert {:error, :forbidden} =
               Auth.change_account_type(ctx.person, attrs, actor: ctx.holder)

      assert tie(ctx.person) == nil
    end

    test "refuses a users-permission holder who would drop a tie", ctx do
      person = attach!(ctx.person, ctx.org)
      attrs = %{"account_type" => "organization", "organization_name" => "Solo"}

      assert {:error, :forbidden} = Auth.change_account_type(person, attrs, actor: ctx.holder)
      assert tie(person) == ctx.org.uuid
      assert Repo.get!(User, person.uuid).account_type == "person"
    end

    test "leaves changes that touch no tie to anyone who may edit users", ctx do
      attrs = %{"account_type" => "organization", "organization_name" => "Solo"}

      assert {:ok, %User{account_type: "organization"}} =
               Auth.change_account_type(ctx.person, attrs, actor: ctx.holder)
    end

    test "refuses a target that is not an active organization, system included", ctx do
      for target <- [F.person(), inactive_org()],
          opts <- [[], [actor: ctx.admin]] do
        attrs = %{"account_type" => "person", "organization_uuid" => target.uuid}
        assert {:error, _} = Auth.change_account_type(ctx.person, attrs, opts)
      end

      assert tie(ctx.person) == nil
    end

    test "an Admin may set a tie, a managed organization excepted", ctx do
      attrs = %{"account_type" => "person", "organization_uuid" => managed_org().uuid}
      assert {:error, _} = Auth.change_account_type(ctx.person, attrs, actor: ctx.admin)

      attrs = %{"account_type" => "person", "organization_uuid" => ctx.org.uuid}
      :ok = ScopeNotifier.subscribe(ctx.person.uuid)
      assert {:ok, _} = Auth.change_account_type(ctx.person, attrs, actor: ctx.admin)
      assert tie(ctx.person) == ctx.org.uuid

      uuid = ctx.person.uuid
      assert_receive {:phoenix_kit_scope_roles_updated, ^uuid}
    end
  end

  describe "member invitations with actor:" do
    defp invite(ctx, org, actor),
      do: Invitations.create_invitation(org, ctx.person.email, ctx.admin_user, actor: actor)

    test "refuses a users-permission holder and an explicit nil", ctx do
      for actor <- [ctx.holder, nil] do
        assert {:error, :forbidden} = invite(ctx, ctx.org, actor)
      end

      assert Invitations.list_pending_for_email(ctx.person.email) == []
    end

    test "records only the administrator whose session authorized the invitation", ctx do
      {_actor, other_admin} = F.admin_actor()

      assert {:error, :forbidden} =
               Invitations.create_invitation(ctx.org, ctx.person.email, other_admin,
                 actor: ctx.admin
               )

      assert Invitations.list_pending_for_email(ctx.person.email) == []
    end

    test "refuses a target that cannot take members", ctx do
      for target <- [managed_org(), inactive_org(), F.person()] do
        assert {:error, _} = invite(ctx, target, ctx.admin)
      end

      assert Invitations.list_pending_for_email(ctx.person.email) == []
    end

    test "an Admin's invitation is accepted and the person is told", ctx do
      assert {:ok, invitation, _token} = invite(ctx, ctx.org, ctx.admin)
      :ok = ScopeNotifier.subscribe(ctx.person.uuid)

      assert {:ok, {_, %User{}}} =
               Invitations.accept_invitation_by_uuid(invitation.uuid, ctx.person)

      assert tie(ctx.person) == ctx.org.uuid
      uuid = ctx.person.uuid
      assert_receive {:phoenix_kit_scope_roles_updated, ^uuid}
    end
  end

  describe "accepting a member invitation" do
    # The organization changes after the invitation was sent.
    defp invited_then(ctx, changes) do
      {:ok, invitation, _} =
        Invitations.create_invitation(ctx.org, ctx.person.email, ctx.admin_user)

      ctx.org |> Ecto.Changeset.change(changes) |> Repo.update!()
      invitation
    end

    defp assert_refused(ctx, invitation, reason) do
      assert {:error, ^reason} =
               Invitations.accept_invitation_by_uuid(invitation.uuid, ctx.person)

      assert tie(ctx.person) == nil
      assert Repo.get!(OrganizationInvitation, invitation.uuid).status == :pending
    end

    test "refuses a managed organization", ctx do
      invitation = invited_then(ctx, %{managed_by_members: true})
      assert_refused(ctx, invitation, :organization_managed)
    end

    test "refuses a deactivated organization", ctx do
      invitation = invited_then(ctx, %{is_active: false})
      assert_refused(ctx, invitation, :organization_not_active)
    end

    test "refuses a target that is not an organization account", ctx do
      invitation = invited_then(ctx, %{account_type: "person", organization_name: nil})
      assert_refused(ctx, invitation, :organization_not_found)
    end
  end
end
