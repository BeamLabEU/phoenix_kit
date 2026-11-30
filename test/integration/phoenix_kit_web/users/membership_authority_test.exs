defmodule PhoenixKitWeb.Users.MembershipAuthorityTest do
  @moduledoc """
  The admin user pages and organization membership: holding the `users`
  permission opens them, but only an Owner or Admin may add, invite or remove
  members. The events are forged here, as a client could send them whatever the
  page renders.
  """
  use PhoenixKitWeb.ConnCase, async: false

  alias PhoenixKit.Settings
  alias PhoenixKit.Test.ManagedOrganizationFixtures, as: F
  alias PhoenixKit.Users.Auth.User
  alias PhoenixKit.Users.Invitations
  alias PhoenixKit.Utils.Routes

  # The flash of a refused change; the standing notice on the page says
  # "can make changes here" instead.
  @refusal "can change a person"

  setup do
    Settings.update_setting("enable_organization_accounts", "true")
    {_actor, admin} = F.admin_actor()
    holder = F.person()
    {:ok, _} = Roles.assign_role(holder, F.role(["users"]).name)
    org = F.organization(%{organization_name: "Birch AS", managed_by_members: false})
    %{admin: admin, holder: holder, org: org, person: F.person()}
  end

  defp open(who, path) do
    {:ok, view, _html} = live(log_in_user(build_conn(), who), Routes.path(path))
    view
  end

  defp form_of(who, user), do: open(who, "/admin/users/edit/#{user.uuid}")
  defp details_of(who, user), do: open(who, "/admin/users/view/#{user.uuid}")

  defp tie(user), do: Repo.get!(User, user.uuid).organization_uuid

  defp attach!(person, org) do
    {:ok, person} = AuthCtx.set_organization(person, org.uuid)
    person
  end

  defp pending(email), do: Invitations.list_pending_for_email(email)

  describe "someone holding only the users permission" do
    test "cannot add themselves or anyone to an organization", ctx do
      view = form_of(ctx.holder, ctx.org)

      for target <- [ctx.holder, ctx.person] do
        html = render_submit(view, "add_member", %{"member_uuid" => target.uuid})
        assert tie(target) == nil
        assert html =~ @refusal
      end
    end

    test "cannot invite, so there is nothing to accept", ctx do
      view = form_of(ctx.holder, ctx.org)

      html = render_submit(view, "invite_member", %{"email" => ctx.holder.email})

      assert pending(ctx.holder.email) == []
      assert tie(ctx.holder) == nil
      assert html =~ @refusal
    end

    test "cannot remove a member from the form or the user's page", ctx do
      person = attach!(ctx.person, ctx.org)

      html = render_click(form_of(ctx.holder, ctx.org), "remove_member", %{"uuid" => person.uuid})
      assert tie(person) == ctx.org.uuid
      assert html =~ @refusal

      html =
        render_click(details_of(ctx.holder, ctx.org), "remove_member", %{"uuid" => person.uuid})

      assert tie(person) == ctx.org.uuid
      assert html =~ @refusal
    end

    test "cannot write a company through the account type fields", ctx do
      view = form_of(ctx.holder, ctx.person)

      render_submit(view, "save_user", %{
        "user" => %{"account_type" => "person", "organization_uuid" => ctx.org.uuid}
      })

      assert tie(ctx.person) == nil
    end

    test "cannot drop a tie by switching the account to an organization", ctx do
      person = attach!(ctx.person, ctx.org)
      view = form_of(ctx.holder, person)

      render_submit(view, "save_user", %{
        "user" => %{"account_type" => "organization", "organization_name" => "Solo"}
      })

      assert tie(person) == ctx.org.uuid
      assert Repo.get!(User, person.uuid).account_type == "person"
    end

    test "is offered no membership controls, and is told why", ctx do
      attach!(ctx.person, ctx.org)
      view = form_of(ctx.holder, ctx.org)

      refute has_element?(view, ~s(form[phx-submit="add_member"]))
      refute has_element?(view, ~s(form[phx-submit="invite_member"]))
      refute has_element?(view, ~s([phx-click="remove_member"]))
      assert has_element?(view, "#organization-members-notice", "Only an Owner or Admin")

      refute has_element?(details_of(ctx.holder, ctx.org), ~s([phx-click="remove_member"]))
    end
  end

  test "the Owner adds a member too", ctx do
    owner = AuthCtx.get_user_by_email("seed-owner@phoenixkit.test")

    render_submit(form_of(owner, ctx.org), "add_member", %{"member_uuid" => ctx.person.uuid})

    assert tie(ctx.person) == ctx.org.uuid
  end

  describe "an Admin" do
    test "adds and removes a member from the form", ctx do
      view = form_of(ctx.admin, ctx.org)
      assert has_element?(view, ~s(form[phx-submit="add_member"]))

      render_submit(view, "add_member", %{"member_uuid" => ctx.person.uuid})
      assert tie(ctx.person) == ctx.org.uuid

      render_click(view, "remove_member", %{"uuid" => ctx.person.uuid})
      assert tie(ctx.person) == nil
    end

    test "removes a member from the user's page", ctx do
      person = attach!(ctx.person, ctx.org)

      render_click(details_of(ctx.admin, ctx.org), "remove_member", %{"uuid" => person.uuid})

      assert tie(person) == nil
    end

    test "invites, and the invitee accepts", ctx do
      view = form_of(ctx.admin, ctx.org)

      render_submit(view, "invite_member", %{"email" => ctx.person.email})
      assert [invitation] = pending(ctx.person.email)

      assert {:ok, _} = Invitations.accept_invitation_by_uuid(invitation.uuid, ctx.person)
      assert tie(ctx.person) == ctx.org.uuid
    end

    test "cannot give a managed organization the older tie or a member invitation", ctx do
      managed = F.organization(%{organization_name: "Managed"})
      view = form_of(ctx.admin, managed)

      refute has_element?(view, ~s(form[phx-submit="add_member"]))
      refute has_element?(view, ~s(form[phx-submit="invite_member"]))

      render_submit(view, "add_member", %{"member_uuid" => ctx.person.uuid})
      render_submit(view, "invite_member", %{"email" => ctx.person.email})

      assert tie(ctx.person) == nil
      assert pending(ctx.person.email) == []
    end

    test "leaves a tie that moved to another organization after the page opened", ctx do
      person = attach!(ctx.person, ctx.org)
      views = [form_of(ctx.admin, ctx.org), details_of(ctx.admin, ctx.org)]
      other = F.organization(%{organization_name: "Pine OU", managed_by_members: false})
      attach!(person, other)

      for view <- views do
        render_click(view, "remove_member", %{"uuid" => person.uuid})
        assert tie(person) == other.uuid
      end
    end

    test "removes only a member of the organization on the page", ctx do
      other = F.organization(%{organization_name: "Pine OU", managed_by_members: false})
      person = attach!(ctx.person, other)

      render_click(form_of(ctx.admin, ctx.org), "remove_member", %{"uuid" => person.uuid})

      assert tie(person) == other.uuid
    end
  end
end
