defmodule PhoenixKitWeb.Users.OrganizationLinksTest do
  @moduledoc """
  An organization's links to other organizations on its admin page: the Relationships
  row (chips, linked from a search, ended from a chip) and the Relationships tab (the
  history, and an Owner deleting an ended link). Hidden until a type between
  organizations exists; read-only for a session that may not change it; every forged
  event refused.
  """
  use PhoenixKitWeb.ConnCase, async: false

  import Ecto.Query

  alias PhoenixKit.Settings
  alias PhoenixKit.Test.ManagedOrganizationFixtures, as: F
  alias PhoenixKit.Test.Repo
  alias PhoenixKit.Users.AccountLink
  alias PhoenixKit.Users.AccountLinks
  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Users.RelationshipTypes
  alias PhoenixKit.Users.Roles
  alias PhoenixKit.Utils.Routes

  @row "#organization-links"
  @list "#organization-links-list"

  setup do
    Settings.update_setting("enable_organization_accounts", "true")
    {actor, admin} = F.admin_actor()

    %{
      actor: actor,
      admin: admin,
      oak: F.organization(%{organization_name: "Oak Trading"}),
      pine: F.organization(%{organization_name: "Pine Supply"})
    }
  end

  defp client_of do
    {:ok, type} =
      RelationshipTypes.create_type(%{
        key: "client_of_#{System.unique_integer([:positive])}",
        name: "Client of",
        inverse_name: "Supplier of",
        from_kind: "organization",
        to_kind: "organization"
      })

    type
  end

  defp partner do
    {:ok, type} =
      RelationshipTypes.create_type(%{
        key: "partner_#{System.unique_integer([:positive])}",
        name: "Partner",
        from_kind: "organization",
        to_kind: "organization",
        mutual: true
      })

    type
  end

  defp open(user, org, query \\ "") do
    {:ok, view, _html} =
      build_conn()
      |> log_in_user(user)
      |> live(Routes.path("/admin/users/view/#{org.uuid}") <> query)

    view
  end

  defp owner, do: Auth.get_user_by_email("seed-owner@phoenixkit.test")

  # Someone who may open the Users pages but is neither an Owner nor an Admin.
  defp viewer do
    user = F.person()
    {:ok, _} = Roles.assign_role(user, F.role(["users"]).name)
    user
  end

  defp links, do: Repo.all(from(l in AccountLink, order_by: l.inserted_at))

  defp pick(view, choice, term) do
    view |> element("#{@row}-open") |> render_click()
    view |> form("#{@row}-form", %{"choice" => choice, "term" => term}) |> render_change()
  end

  describe "until a type between organizations exists" do
    test "an organization's page shows no row and no tab", %{admin: admin, oak: oak} do
      view = open(admin, oak)

      refute has_element?(view, @row)
      refute render(view) =~ "tab=relationships"
    end

    test "a person's page never shows them", %{admin: admin} do
      client_of()
      view = open(admin, F.person())

      refute has_element?(view, @row)
      refute render(view) =~ "tab=relationships"
    end
  end

  describe "the row" do
    test "links from a search, read from this organization's side",
         %{admin: admin, oak: oak, pine: pine} do
      type = client_of()
      view = open(admin, oak)

      assert has_element?(view, @row)
      html = pick(view, "#{type.key}:from", "pine")
      assert html =~ "Pine Supply"
      refute has_element?(view, "#{@row}-pick-#{oak.uuid}")

      view |> element("#{@row}-pick-#{pine.uuid}") |> render_click()

      assert [link] = links()
      assert {link.from_uuid, link.to_uuid} == {oak.uuid, pine.uuid}
      assert link.created_by_uuid == admin.uuid

      assert has_element?(view, "#{@row}-link-#{link.uuid}", "Client of")
      assert has_element?(view, "#{@row}-link-#{link.uuid}", "Pine Supply")
      assert render(view) =~ "The relationship was added."

      # The other organization reads it its own way.
      other = open(admin, pine)
      assert has_element?(other, "#{@row}-link-#{link.uuid}", "Supplier of")
      assert has_element?(other, "#{@row}-link-#{link.uuid}", "Oak Trading")
    end

    test "the other name of a two-sided type makes this organization the other end",
         %{admin: admin, oak: oak, pine: pine} do
      type = client_of()
      view = open(admin, oak)

      pick(view, "#{type.key}:to", "pine")

      view
      |> form("#{@row}-form", %{"choice" => "#{type.key}:to", "term" => "pine"})
      |> render_submit()

      assert [link] = links()
      assert {link.from_uuid, link.to_uuid} == {pine.uuid, oak.uuid}
      assert has_element?(view, "#{@row}-link-#{link.uuid}", "Supplier of")
    end

    test "a mutual type is one choice, and an organization already linked is not offered again",
         %{admin: admin, actor: actor, oak: oak, pine: pine} do
      type = partner()
      {:ok, _} = AccountLinks.add(actor, pine.uuid, oak.uuid, type)
      view = open(admin, oak)

      html = pick(view, "#{type.key}:mutual", "pine")
      refute has_element?(view, "#{@row}-pick-#{pine.uuid}")
      assert html =~ "No other organization matches."
      assert has_element?(view, "#{@row}-form option", "Partner")
      refute has_element?(view, "#{@row}-form option[value='#{type.key}:to']")
    end

    test "ends a link from its chip, and the tab keeps it", %{
      admin: admin,
      actor: actor,
      oak: oak,
      pine: pine
    } do
      {:ok, link} = AccountLinks.add(actor, oak.uuid, pine.uuid, client_of())
      view = open(admin, oak)

      # Two-step in the browser (`<.confirm_button>`); the event is one click.
      assert has_element?(view, "#{@row}-end-#{link.uuid}[data-pk-two-step]")
      view |> element("#{@row}-end-#{link.uuid}") |> render_click()

      assert [%{ended_at: %DateTime{}, ended_by_uuid: ended_by}] = links()
      assert ended_by == admin.uuid
      refute has_element?(view, "#{@row}-link-#{link.uuid}")

      tab = open(admin, oak, "?tab=relationships")
      assert has_element?(tab, "#{@list}-link-#{link.uuid}", "Pine Supply")
    end

    test "shows five and points to the tab for the rest", %{admin: admin, actor: actor, oak: oak} do
      type = client_of()

      for n <- 1..6 do
        other = F.organization(%{organization_name: "Supplier #{n}"})
        {:ok, _} = AccountLinks.add(actor, oak.uuid, other.uuid, type)
      end

      view = open(admin, oak)
      assert has_element?(view, "#{@row}-more", "+1 more")
      assert render(view) =~ "tab=relationships"
    end

    test "stays, read-only, for links whose type was archived", %{
      admin: admin,
      actor: actor,
      oak: oak,
      pine: pine
    } do
      type = client_of()
      {:ok, link} = AccountLinks.add(actor, oak.uuid, pine.uuid, type)
      {:ok, _} = RelationshipTypes.archive_type(type)

      view = open(admin, oak)
      assert has_element?(view, "#{@row}-link-#{link.uuid}")
      refute has_element?(view, "#{@row}-open")
      # It can still be ended.
      assert has_element?(view, "#{@row}-end-#{link.uuid}")
    end
  end

  describe "who may change it" do
    test "someone who is neither Owner nor Admin sees the links and no controls",
         %{actor: actor, oak: oak, pine: pine} do
      type = client_of()
      {:ok, link} = AccountLinks.add(actor, oak.uuid, pine.uuid, type)
      view = open(viewer(), oak)

      assert has_element?(view, "#{@row}-link-#{link.uuid}")
      refute has_element?(view, "#{@row}-open")
      refute has_element?(view, "#{@row}-end-#{link.uuid}")

      # Forged events change nothing.
      target = with_target(view, @row)
      render_click(target, "end", %{"uuid" => link.uuid})
      render_click(target, "link", %{"uuid" => F.organization().uuid})
      render_click(target, "delete", %{"uuid" => link.uuid})

      assert [%{ended_at: nil}] = links()
    end

    test "a forged link to a person, or with a choice the form never offers, is refused",
         %{admin: admin, oak: oak} do
      type = client_of()
      view = open(admin, oak)
      pick(view, "#{type.key}:from", "")
      target = with_target(view, @row)

      render_click(target, "link", %{"uuid" => F.person().uuid})
      assert links() == []

      render_change(target, "search", %{"term" => "", "choice" => "manager:from"})
      render_click(target, "link", %{"uuid" => F.organization().uuid})
      assert [%{relationship_type_uuid: uuid}] = links()
      assert uuid == type.uuid
    end

    # A NUL in a text parameter is refused by PostgreSQL, and a term that is no text has
    # no clause: neither may take the page down.
    test "a search term the box could not send leaves the page standing",
         %{admin: admin, oak: oak, pine: _pine} do
      type = client_of()
      view = open(admin, oak)
      pick(view, "#{type.key}:from", "")
      target = with_target(view, @row)

      # A term nothing is called by, so the Enter that links the first match links nothing.
      for term <- ["zzqx" <> <<0>>, <<0>> <> "zzqx", %{"a" => "b"}, ["a"]] do
        render_change(target, "search", %{"term" => term, "choice" => "#{type.key}:from"})
        render_submit(target, "submit", %{"term" => term, "choice" => "#{type.key}:from"})
      end

      assert has_element?(view, @row)
      assert links() == []

      # The page still works: the NUL is dropped and the rest of the term searches.
      html =
        render_change(target, "search", %{
          "term" => "pi" <> <<0>> <> "ne",
          "choice" => "#{type.key}:from"
        })

      assert html =~ "Pine Supply"
    end
  end

  describe "the tab" do
    test "lists live and ended links with who made and ended them",
         %{admin: admin, actor: actor, oak: oak, pine: pine} do
      type = client_of()
      {:ok, ended} = AccountLinks.add(actor, oak.uuid, pine.uuid, type)
      {:ok, _} = AccountLinks.end_link(actor, ended.uuid)
      {:ok, live} = AccountLinks.add(actor, oak.uuid, pine.uuid, type)

      view = open(admin, oak, "?tab=relationships")

      assert has_element?(view, "#{@list}-link-#{live.uuid}")
      assert has_element?(view, "#{@list}-link-#{ended.uuid}")
      assert has_element?(view, "#{@list}-end-#{live.uuid}")
      refute has_element?(view, "#{@list}-end-#{ended.uuid}")
      assert render(view) =~ Auth.User.display_name(admin)
    end

    test "an Owner deletes an ended link; an Admin is not offered it and a forged one is refused",
         %{admin: admin, actor: actor, oak: oak, pine: pine} do
      {:ok, link} = AccountLinks.add(actor, oak.uuid, pine.uuid, client_of())
      {:ok, _} = AccountLinks.end_link(actor, link.uuid)

      as_admin = open(admin, oak, "?tab=relationships")
      refute has_element?(as_admin, "#{@list}-delete-#{link.uuid}")
      as_admin |> with_target(@list) |> render_click("delete", %{"uuid" => link.uuid})
      assert [_still_there] = links()

      as_owner = open(owner(), oak, "?tab=relationships")
      as_owner |> element("#{@list}-delete-#{link.uuid}") |> render_click()

      assert links() == []
      refute has_element?(as_owner, "#{@list}-link-#{link.uuid}")
      assert render(as_owner) =~ "The relationship was deleted."
    end

    test "a forged delete of a live link is refused, even for an Owner",
         %{actor: actor, oak: oak, pine: pine} do
      {:ok, link} = AccountLinks.add(actor, oak.uuid, pine.uuid, client_of())
      view = open(owner(), oak, "?tab=relationships")

      view |> with_target(@list) |> render_click("delete", %{"uuid" => link.uuid})
      assert render(view) =~ "End the relationship first"

      assert [%{ended_at: nil}] = links()
    end

    test "stays while only history is left and no type is active",
         %{admin: admin, actor: actor, oak: oak, pine: pine} do
      type = client_of()
      {:ok, link} = AccountLinks.add(actor, oak.uuid, pine.uuid, type)
      {:ok, _} = AccountLinks.end_link(actor, link.uuid)
      {:ok, _} = RelationshipTypes.archive_type(type)

      view = open(admin, oak, "?tab=relationships")
      refute has_element?(view, @row)
      assert has_element?(view, "#{@list}-link-#{link.uuid}")
    end

    test "losing the Admin role mid-session stops the next change",
         %{admin: admin, actor: actor, oak: oak, pine: pine} do
      {:ok, link} = AccountLinks.add(actor, oak.uuid, pine.uuid, client_of())
      view = open(admin, oak, "?tab=relationships")

      Repo.delete_all(
        from(a in PhoenixKit.Users.RoleAssignment, where: a.user_uuid == ^admin.uuid)
      )

      view |> with_target(@list) |> render_click("end", %{"uuid" => link.uuid})
      assert [%{ended_at: nil}] = links()
    end
  end
end
