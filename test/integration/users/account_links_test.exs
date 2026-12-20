defmodule PhoenixKit.Users.AccountLinksTest do
  @moduledoc """
  Links between organizations (`PhoenixKit.Users.AccountLinks`): who may make, end and
  delete one, what two accounts and what type it takes, direction and mutual types,
  history, the host calls and reads, and that a link opens nothing.
  """
  use PhoenixKit.DataCase, async: true

  import Ecto.Query

  alias PhoenixKit.Activity.Entry
  alias PhoenixKit.Test.ManagedOrganizationFixtures, as: F
  alias PhoenixKit.Test.Repo
  alias PhoenixKit.Users.AccountLink
  alias PhoenixKit.Users.AccountLinks
  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Users.Auth.Scope
  alias PhoenixKit.Users.ManagedOrganizations.Actor
  alias PhoenixKit.Users.OrganizationManagers
  alias PhoenixKit.Users.RelationshipTypes

  defp client_of(overrides \\ %{}) do
    {:ok, type} =
      RelationshipTypes.create_type(
        Map.merge(
          %{
            key: "client_of_#{System.unique_integer([:positive])}",
            name: "Client of",
            inverse_name: "Supplier of",
            from_kind: "organization",
            to_kind: "organization"
          },
          overrides
        )
      )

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

  defp org(name), do: F.organization(%{organization_name: name})

  defp owner_actor do
    user = Auth.get_user_by_email("seed-owner@phoenixkit.test")
    {token, _row} = F.session(user)
    {:ok, actor} = Actor.from_session(%{"user_token" => token})
    {actor, user}
  end

  defp plain_actor do
    user = F.person()
    {token, _row} = F.session(user)
    {:ok, actor} = Actor.from_session(%{"user_token" => token})
    actor
  end

  defp rows, do: Repo.all(from(l in AccountLink, order_by: l.inserted_at))

  defp logged(action) do
    Repo.all(from(e in Entry, where: e.action == ^action, order_by: [desc: e.inserted_at]))
  end

  setup do
    {actor, admin} = F.admin_actor()
    %{actor: actor, admin: admin, acme: org("Acme"), borealis: org("Borealis")}
  end

  describe "add/5" do
    test "an admin links two organizations, and it is logged without notifying anyone",
         %{actor: actor, admin: admin, acme: acme, borealis: borealis} do
      type = client_of()

      assert {:ok, link} = AccountLinks.add(actor, acme.uuid, borealis.uuid, type)
      assert link.from_uuid == acme.uuid
      assert link.to_uuid == borealis.uuid
      assert link.created_by_uuid == admin.uuid
      assert link.ended_at == nil

      assert [entry] = logged("account_link.added")
      assert entry.actor_uuid == admin.uuid
      assert entry.target_uuid == nil
      assert entry.resource_uuid == link.uuid
      assert entry.metadata["relationship_type"] == type.key
      assert entry.metadata["from_name"] == "Acme"
      assert entry.metadata["to_name"] == "Borealis"
    end

    test "takes the type by key, and metadata for the host", %{actor: actor, acme: a, borealis: b} do
      type = client_of()

      assert {:ok, link} =
               AccountLinks.add(actor, a.uuid, b.uuid, type.key, metadata: %{"tier" => 2})

      assert link.metadata == %{"tier" => 2}

      assert {:error, :invalid_metadata} =
               AccountLinks.add(actor, b.uuid, a.uuid, type.key, metadata: "tier 2")
    end

    test "an ordinary organization, with a login of its own, can be either end",
         %{actor: actor, acme: acme} do
      ordinary = F.organization(%{organization_name: "Cedar", managed_by_members: false})
      type = client_of()

      assert {:ok, _} = AccountLinks.add(actor, acme.uuid, ordinary.uuid, type)
      assert {:ok, _} = AccountLinks.add(actor, ordinary.uuid, acme.uuid, type)
    end

    test "is only for an Owner or Admin in their own account", %{acme: acme, borealis: borealis} do
      type = client_of()

      assert {:error, :forbidden} =
               AccountLinks.add(plain_actor(), acme.uuid, borealis.uuid, type)

      assert {:error, :forbidden} = AccountLinks.add(nil, acme.uuid, borealis.uuid, type)

      # Someone acting for a company, a manager of it included.
      acting = F.acting_session()

      assert {:error, :forbidden} =
               AccountLinks.add(
                 F.acting_actor(acting),
                 acting.organization.uuid,
                 borealis.uuid,
                 type
               )

      assert rows() == []
    end

    test "refuses an account that is not what the type joins",
         %{actor: actor, admin: admin, acme: acme, borealis: borealis} do
      type = client_of()
      person = F.person()

      assert {:error, :wrong_account_kind} = AccountLinks.add(actor, acme.uuid, person.uuid, type)
      assert {:error, :wrong_account_kind} = AccountLinks.add(actor, admin.uuid, acme.uuid, type)
      assert {:error, :same_account} = AccountLinks.add(actor, acme.uuid, acme.uuid, type)

      assert {:error, :account_not_found} =
               AccountLinks.add(actor, acme.uuid, Ecto.UUID.generate(), type)

      assert {:error, :account_not_found} = AccountLinks.add(actor, acme.uuid, "nope", type)

      {:ok, _} = Auth.update_user_status(borealis, %{"is_active" => false})
      assert {:error, :account_inactive} = AccountLinks.add(actor, acme.uuid, borealis.uuid, type)
    end

    test "refuses a type that acts, an archived one and an unknown one",
         %{actor: actor, acme: acme, borealis: borealis} do
      assert {:error, :relationship_type_acts} =
               AccountLinks.add(actor, acme.uuid, borealis.uuid, "manager")

      {:ok, archived} = RelationshipTypes.archive_type(client_of())

      assert {:error, :relationship_type_archived} =
               AccountLinks.add(actor, acme.uuid, borealis.uuid, archived)

      assert {:error, :relationship_type_not_found} =
               AccountLinks.add(actor, acme.uuid, borealis.uuid, "no_such_type")
    end
  end

  describe "how many links a pair can have" do
    test "one per type, and both directions of a two-sided type",
         %{actor: actor, acme: acme, borealis: borealis} do
      type = client_of()
      other = client_of()

      assert {:ok, _} = AccountLinks.add(actor, acme.uuid, borealis.uuid, type)
      assert {:error, :already_linked} = AccountLinks.add(actor, acme.uuid, borealis.uuid, type)

      # Borealis buys from Acme too, and they have a second kind of link.
      assert {:ok, _} = AccountLinks.add(actor, borealis.uuid, acme.uuid, type)
      assert {:ok, _} = AccountLinks.add(actor, acme.uuid, borealis.uuid, other)
      assert length(rows()) == 3
    end

    test "a mutual link is one row whichever end it is made from, and its mirror is refused",
         %{actor: actor, acme: acme, borealis: borealis} do
      type = partner()
      [low, high] = Enum.sort([acme.uuid, borealis.uuid])

      assert {:ok, link} = AccountLinks.add(actor, high, low, type)
      assert {link.from_uuid, link.to_uuid} == {low, high}

      assert {:error, :already_linked} = AccountLinks.add(actor, low, high, type)
      assert {:error, :already_linked} = AccountLinks.add(actor, high, low, type)
      assert [_one] = rows()

      assert AccountLinks.linked?(acme.uuid, borealis.uuid, type)
      assert AccountLinks.linked?(borealis.uuid, acme.uuid, type)
    end

    test "the unique index refuses a duplicate the check did not see",
         %{actor: actor, acme: acme, borealis: borealis} do
      type = client_of()
      {:ok, link} = AccountLinks.add(actor, acme.uuid, borealis.uuid, type)

      assert {:error, changeset} =
               %AccountLink{}
               |> AccountLink.changeset(
                 Map.take(link, [:from_uuid, :to_uuid, :relationship_type_uuid])
               )
               |> Repo.insert()

      refute changeset.valid?
    end
  end

  describe "ending and history" do
    setup %{actor: actor, acme: acme, borealis: borealis} do
      type = client_of()
      {:ok, link} = AccountLinks.add(actor, acme.uuid, borealis.uuid, type)
      %{type: type, link: link}
    end

    test "ending keeps the row with who and when; ending again changes nothing",
         %{actor: actor, admin: admin, link: link} do
      assert {:ok, ended} = AccountLinks.end_link(actor, link.uuid)
      assert %DateTime{} = ended.ended_at
      assert ended.ended_by_uuid == admin.uuid

      assert {:ok, again} = AccountLinks.end_link(actor, link.uuid)
      assert again.ended_at == ended.ended_at

      assert [_] = logged("account_link.ended")
      assert {:error, :not_found} = AccountLinks.end_link(actor, Ecto.UUID.generate())
      assert {:error, :not_found} = AccountLinks.end_link(actor, "nope")
    end

    test "the same link made again is a new row, and reads hide the ended one unless asked",
         %{actor: actor, acme: acme, borealis: borealis, type: type, link: link} do
      {:ok, _} = AccountLinks.end_link(actor, link.uuid)
      refute AccountLinks.linked?(acme.uuid, borealis.uuid, type)
      assert AccountLinks.linked(acme.uuid) == []
      assert AccountLinks.count_of(acme.uuid) == 0
      assert AccountLinks.any?(acme.uuid)

      assert {:ok, second} = AccountLinks.add(actor, acme.uuid, borealis.uuid, type)
      refute second.uuid == link.uuid

      assert [live, ended] = AccountLinks.linked(acme.uuid, include_ended: true)
      assert live.uuid == second.uuid
      assert ended.uuid == link.uuid
      assert ended.ended_by.uuid == ended.created_by.uuid
    end

    test "only an Owner deletes a link, and only an ended one",
         %{actor: admin_actor, link: link} do
      {owner_actor, owner} = owner_actor()

      assert {:error, :link_is_live} = AccountLinks.delete(owner_actor, link.uuid)
      {:ok, _} = AccountLinks.end_link(admin_actor, link.uuid)

      assert {:error, :forbidden} = AccountLinks.delete(admin_actor, link.uuid)
      assert {:error, :forbidden} = AccountLinks.delete(plain_actor(), link.uuid)
      assert [_still_there] = rows()

      assert :ok = AccountLinks.delete(owner_actor, link.uuid)
      assert rows() == []

      assert [entry] = logged("account_link.deleted")
      assert entry.actor_uuid == owner.uuid
      assert entry.metadata["from_name"] == "Acme"
      assert {:error, :not_found} = AccountLinks.delete(owner_actor, link.uuid)
    end

    test "a type with only an ended link can be archived but not deleted",
         %{actor: actor, type: type, link: link} do
      {:ok, _} = AccountLinks.end_link(actor, link.uuid)

      assert RelationshipTypes.in_use?(type)
      assert {:error, :in_use} = RelationshipTypes.delete_type(type)
      assert {:ok, archived} = RelationshipTypes.archive_type(type)
      assert archived.status == "archived"
      assert AccountLinks.counts_by_type()[type.uuid] == %{live: 0, total: 1}
    end

    test "an archived type keeps its links", %{acme: acme, type: type} do
      {:ok, _} = RelationshipTypes.archive_type(type)
      assert [_] = AccountLinks.linked(acme.uuid)
    end
  end

  describe "linked/2" do
    test "each end reads the link its own way", %{actor: actor, acme: acme, borealis: borealis} do
      type = client_of()
      {:ok, link} = AccountLinks.add(actor, acme.uuid, borealis.uuid, type)

      assert [%{side: :from, other: other} = from] = AccountLinks.linked(acme.uuid)
      assert other.uuid == borealis.uuid
      assert from.uuid == link.uuid
      assert AccountLinks.label(from, "en") == "Client of"

      assert [%{side: :to, other: other} = to] = AccountLinks.linked(borealis.uuid)
      assert other.uuid == acme.uuid
      assert AccountLinks.label(to, "en") == "Supplier of"
    end

    test "filters by type and side; a mutual link is on both sides",
         %{actor: actor, acme: acme, borealis: borealis} do
      client = client_of()
      partner = partner()
      cedar = org("Cedar")

      {:ok, _} = AccountLinks.add(actor, acme.uuid, borealis.uuid, client)
      {:ok, _} = AccountLinks.add(actor, cedar.uuid, acme.uuid, client)
      {:ok, _} = AccountLinks.add(actor, acme.uuid, cedar.uuid, partner)

      names = fn opts ->
        acme.uuid |> AccountLinks.linked(opts) |> Enum.map(& &1.other.organization_name)
      end

      assert Enum.sort(names.([])) == ["Borealis", "Cedar", "Cedar"]
      assert names.(type: client.key, side: :from) == ["Borealis"]
      assert names.(type: client, side: :to) == ["Cedar"]
      assert names.(type: partner) == ["Cedar"]
      assert Enum.sort(names.(side: :to)) == ["Cedar", "Cedar"]

      assert [%{side: :mutual} = mutual] = AccountLinks.linked(cedar.uuid, type: partner)
      assert AccountLinks.label(mutual, "en") == "Partner"
      assert AccountLinks.linked("not-a-uuid") == []
    end
  end

  describe "host calls" do
    setup %{admin: admin} do
      # The host vouches for whoever it names: any active person, with no rank.
      %{host_user: F.person(), type: client_of(), admin: admin}
    end

    test "add, change and remove, recorded as done through the host",
         %{acme: acme, borealis: borealis, host_user: user, type: type} do
      assert {:ok, link} = AccountLinks.host_add(acme.uuid, borealis.uuid, type.key, user)
      assert link.created_by_uuid == user.uuid
      assert [%{metadata: %{"via" => "host"}}] = logged("account_link.added")

      assert {:ok, changed} =
               AccountLinks.host_update(
                 acme.uuid,
                 borealis.uuid,
                 type,
                 [metadata: %{"tier" => 3}],
                 user
               )

      assert changed.metadata == %{"tier" => 3}

      assert :ok = AccountLinks.host_remove(acme.uuid, borealis.uuid, type, user)
      assert [%{ended_by_uuid: ended_by}] = rows()
      assert ended_by == user.uuid

      # Nothing live any more: removing again is fine, changing is not.
      assert :ok = AccountLinks.host_remove(acme.uuid, borealis.uuid, type, user)

      assert {:error, :not_found} =
               AccountLinks.host_update(acme.uuid, borealis.uuid, type, [metadata: %{}], user)
    end

    test "needs an active person as created_by", %{acme: acme, borealis: borealis, type: type} do
      assert {:error, :forbidden} = AccountLinks.host_add(acme.uuid, borealis.uuid, type, nil)
      assert {:error, :forbidden} = AccountLinks.host_add(acme.uuid, borealis.uuid, type, acme)

      {:ok, inactive} = Auth.update_user_status(F.person(), %{"is_active" => false})

      assert {:error, :forbidden} =
               AccountLinks.host_add(acme.uuid, borealis.uuid, type, inactive)

      assert rows() == []
    end

    test "an error rolls the host's own transaction back",
         %{acme: acme, borealis: borealis, host_user: user, type: type} do
      result =
        Repo.transaction(fn ->
          {:ok, _} = AccountLinks.host_add(acme.uuid, borealis.uuid, type, user)

          case AccountLinks.host_add(acme.uuid, borealis.uuid, type, user) do
            {:ok, link} -> link
            {:error, reason} -> Repo.rollback(reason)
          end
        end)

      assert result == {:error, :already_linked}
      assert rows() == []
    end
  end

  describe "what a link does not do" do
    test "it opens nothing: no acting link, no organization for the other side's people",
         %{actor: actor, borealis: borealis} do
      acting = F.acting_session()
      type = client_of()

      # Read before the link exists: compared with a scope read after it, a link that
      # widened every scope alike would still be seen.
      session_scope = fn -> Scope.for_user(Auth.get_user_by_session_token(acting.token)) end
      rights = fn scope -> {Scope.user_roles(scope), scope.cached_permissions} end
      before = rights.(session_scope.())
      before_other = rights.(Scope.for_user(borealis))

      {:ok, _} = AccountLinks.add(actor, acting.organization.uuid, borealis.uuid, type)

      organizations = OrganizationManagers.organizations_of(acting.person.uuid)
      assert Enum.map(organizations, & &1.organization.uuid) == [acting.organization.uuid]
      assert OrganizationManagers.people_of(borealis.uuid) == []

      assert rights.(session_scope.()) == before
      assert rights.(Scope.for_user(borealis)) == before_other

      assert Scope.user_roles(session_scope.()) ==
               Scope.user_roles(Scope.for_user(acting.organization))
    end

    test "an organization with a live link cannot become a person account",
         %{actor: actor, acme: acme, borealis: borealis} do
      plain = F.organization(%{organization_name: "Dune", managed_by_members: false})
      type = client_of()
      {:ok, link} = AccountLinks.add(actor, plain.uuid, borealis.uuid, type)

      assert {:error, message} = Auth.change_account_type(plain, %{"account_type" => "person"})
      assert message =~ "relationships with other organizations"

      # History does not hold it back.
      {:ok, _} = AccountLinks.end_link(actor, link.uuid)

      assert {:ok, %{account_type: "person"}} =
               Auth.change_account_type(plain, %{"account_type" => "person"})

      assert AccountLinks.linked(acme.uuid) == []
    end

    test "a deleted organization takes its links with it", %{
      actor: actor,
      acme: acme,
      borealis: b
    } do
      {:ok, _} = AccountLinks.add(actor, acme.uuid, b.uuid, client_of())
      Repo.delete!(b)
      assert rows() == []
    end
  end

  describe "values that are not what they should be" do
    test "the reads answer for a uuid that is none, like linked/2 and linked?/3 do",
         %{actor: actor, acme: acme, borealis: borealis} do
      {:ok, _} = AccountLinks.add(actor, acme.uuid, borealis.uuid, client_of())

      assert AccountLinks.count_of(acme.uuid) == 1
      assert AccountLinks.any?(acme.uuid)

      for value <- ["nope", "", nil, 7, %{}] do
        assert AccountLinks.count_of(value) == 0
        refute AccountLinks.any?(value)
        assert AccountLinks.linked(value) == []
      end
    end

    # A NUL is valid UTF-8, and PostgreSQL refuses it in a text parameter: the search
    # box's event must not take the page down for it.
    test "the organization search takes a term with a NUL in it", %{acme: acme} do
      name = acme.organization_name
      found = fn term -> term |> AccountLinks.search([]) |> Enum.map(& &1.uuid) end

      assert acme.uuid in found.(name)

      assert acme.uuid in found.(
               String.slice(name, 0, 2) <> <<0>> <> String.slice(name, 2..-1//1)
             )

      assert is_list(found.(<<0>>))
      assert is_list(found.("%" <> <<0>> <> "_"))
    end
  end
end
