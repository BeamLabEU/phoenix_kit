defmodule PhoenixKit.Integration.Users.InvitationAcceptanceAuthorityTest do
  @moduledoc """
  What an invitation's acceptance rests on: the account's address has to be
  proven, a member invitation's inviter has to be an Owner or Admin still, and
  the invitee is judged on the row as it is, not on the struct the caller holds.
  """
  use PhoenixKit.DataCase, async: false

  alias PhoenixKit.Settings
  alias PhoenixKit.Test.ManagedOrganizationFixtures, as: F
  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Users.Auth.User
  alias PhoenixKit.Users.Invitations
  alias PhoenixKit.Users.ManagedOrganizations.Actor
  alias PhoenixKit.Users.OrganizationInvitation
  alias PhoenixKit.Users.OrganizationManager
  alias PhoenixKit.Users.Roles

  setup do
    {admin, admin_user} = F.admin_actor()

    %{
      admin: admin,
      admin_user: admin_user,
      org: F.organization(%{organization_name: "Birch AS", managed_by_members: false}),
      person: F.person()
    }
  end

  defp tie(user), do: Repo.get!(User, user.uuid).organization_uuid

  defp change!(row, changes), do: row |> Ecto.Changeset.change(changes) |> Repo.update!()

  defp invite!(ctx, email) do
    {:ok, invitation, token} = Invitations.create_invitation(ctx.org, email, ctx.admin_user)
    {invitation, token}
  end

  defp manager_invite!(ctx, email) do
    org = F.organization(%{organization_name: "Managed"})

    {:ok, invitation, token} =
      Invitations.create_invitation(org, email, ctx.admin, kind: :manager)

    {org, invitation, token}
  end

  defp accept(person, invitation, []),
    do: Invitations.accept_invitation_by_uuid(invitation.uuid, person)

  defp accept(person, invitation, opts),
    do: Invitations.accept_invitation_by_uuid(invitation.uuid, person, opts)

  defp assert_refused(person, invitation, reason, opts \\ []) do
    assert {:error, ^reason} = accept(person, invitation, opts)

    assert tie(person) == nil
    refute Repo.get_by(OrganizationManager, user_uuid: person.uuid)
    assert Repo.get!(OrganizationInvitation, invitation.uuid).status == :pending
  end

  describe "an unconfirmed address" do
    test "cannot accept a member invitation", ctx do
      person = F.person(%{confirmed_at: nil})
      {invitation, token} = invite!(ctx, person.email)

      assert_refused(person, invitation, :unconfirmed)
      assert_refused(person, invitation, :unconfirmed, token: token)
    end

    test "cannot accept a manager invitation", ctx do
      person = F.person(%{confirmed_at: nil})
      {_org, invitation, _token} = manager_invite!(ctx, person.email)

      assert_refused(person, invitation, :unconfirmed)
    end
  end

  describe "where confirmation is not required" do
    setup do
      Settings.update_setting("require_email_confirmation", "false")
      :ok
    end

    # Invited first, signed up afterwards: nothing but the mail's token shows
    # that the new account is the invited address's holder.
    test "an account made after a member invitation needs its token", ctx do
      email = "later-#{System.unique_integer([:positive])}@example.com"
      {invitation, token} = invite!(ctx, email)
      person = F.person(%{email: email, confirmed_at: nil})

      assert_refused(person, invitation, :unconfirmed)
      assert_refused(person, invitation, :unconfirmed, token: "bm90LXRoZS10b2tlbg")

      assert {:ok, _} =
               Invitations.accept_invitation_by_uuid(invitation.uuid, person, token: token)

      assert tie(person) == ctx.org.uuid
    end

    test "an account made after a manager invitation needs its token", ctx do
      email = "later-#{System.unique_integer([:positive])}@example.com"
      {org, invitation, token} = manager_invite!(ctx, email)
      person = F.person(%{email: email, confirmed_at: nil})

      assert_refused(person, invitation, :unconfirmed)

      assert {:ok, _} =
               Invitations.accept_invitation_by_uuid(invitation.uuid, person, token: token)

      assert Repo.get_by(OrganizationManager, organization_uuid: org.uuid, user_uuid: person.uuid)
    end

    test "an account that was there before the invitation accepts as it did", ctx do
      person =
        F.person(%{
          confirmed_at: nil,
          inserted_at: DateTime.utc_now() |> DateTime.add(-60) |> DateTime.truncate(:second)
        })

      {invitation, _token} = invite!(ctx, person.email)

      assert {:ok, _} = Invitations.accept_invitation_by_uuid(invitation.uuid, person)
      assert tie(person) == ctx.org.uuid
    end
  end

  describe "the invitee is read again" do
    test "from the row, not from the caller's struct", ctx do
      for changes <- [
            %{account_type: "organization", organization_name: "Became one"},
            %{api_only: true},
            %{is_active: false}
          ] do
        person = F.person()
        {invitation, _token} = invite!(ctx, person.email)
        change!(person, changes)

        assert_refused(person, invitation, :invitee_not_active_person)
      end
    end

    test "address included", ctx do
      {invitation, _token} = invite!(ctx, ctx.person.email)
      change!(ctx.person, %{email: "moved-#{System.unique_integer([:positive])}@example.com"})

      assert_refused(ctx.person, invitation, :not_invitee)
    end

    test "and an acting session cannot accept", ctx do
      {invitation, _token} = invite!(ctx, ctx.person.email)
      acting = %{ctx.person | acting_user_uuid: ctx.admin_user.uuid}

      assert_refused(acting, invitation, :invitee_not_active_person)
    end

    test "the accepted account keeps what its session knows", ctx do
      {invitation, _token} = invite!(ctx, ctx.person.email)
      role = UUIDv7.generate()

      assert {:ok, {_, member}} =
               Invitations.accept_invitation_by_uuid(invitation.uuid, %{
                 ctx.person
                 | active_role_uuid: role
               })

      assert member.active_role_uuid == role
      assert member.organization_uuid == ctx.org.uuid
    end

    test "a cancelled invitation stays cancelled", ctx do
      {invitation, _token} = invite!(ctx, ctx.person.email)
      {:ok, _} = Invitations.cancel_invitation(invitation.uuid)

      assert {:error, :not_pending} =
               Invitations.accept_invitation_by_uuid(invitation.uuid, ctx.person)

      assert tie(ctx.person) == nil
    end
  end

  describe "a member invitation's inviter" do
    test "has to be an Owner or Admin to create one, actor or not", ctx do
      assert {:error, :forbidden} =
               Invitations.create_invitation(ctx.org, ctx.person.email, F.person())

      assert Invitations.list_pending_for_email(ctx.person.email) == []
    end

    test "has to be one still when it is accepted", ctx do
      {invitation, _token} = invite!(ctx, ctx.person.email)
      {:ok, _} = Roles.remove_role(ctx.admin_user, "Admin")

      assert_refused(ctx.person, invitation, :invitation_not_authorized)
    end

    # What an invitation made before this rule may look like.
    test "who was never one, was deactivated or is gone gives nothing", ctx do
      for changes <- [
            %{invited_by_uuid: F.person().uuid},
            %{invited_by_uuid: nil}
          ] do
        person = F.person()
        {invitation, _token} = invite!(ctx, person.email)
        change!(invitation, changes)

        assert_refused(person, invitation, :invitation_not_authorized)
      end

      {invitation, _token} = invite!(ctx, ctx.person.email)
      change!(ctx.admin_user, %{is_active: false})

      assert_refused(ctx.person, invitation, :invitation_not_authorized)
    end
  end

  # These already hold; they keep it that way.
  describe "the actor is judged on the session as it is now" do
    defp assert_forbidden(ctx, actor) do
      assert {:error, :forbidden} =
               Auth.set_organization(ctx.person, ctx.org.uuid, actor: actor)

      assert {:error, :forbidden} =
               Invitations.create_invitation(ctx.org, ctx.person.email, ctx.admin_user,
                 actor: actor
               )

      assert tie(ctx.person) == nil
    end

    test "an Admin acting for an organization is refused", ctx do
      s = F.acting_session()
      {:ok, _} = Roles.assign_role(s.person, "Admin")

      assert_forbidden(ctx, F.acting_actor(s))
    end

    test "a session revoked after the page opened is refused", ctx do
      {token, _row} = F.session(ctx.admin_user)
      {:ok, actor} = Actor.from_session(%{"user_token" => token})
      :ok = Auth.delete_user_session_token(token)

      assert_forbidden(ctx, actor)
    end

    test "an Admin demoted after the page opened is refused", ctx do
      {:ok, _} = Roles.remove_role(ctx.admin_user, "Admin")

      assert_forbidden(ctx, ctx.admin)
    end
  end
end
