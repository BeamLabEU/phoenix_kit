defmodule PhoenixKit.Users.AccountLinks do
  @moduledoc """
  Links between accounts that grant no access: "Acme is a client of Borealis".

  A link is a recorded fact. Core stores it, shows it on the admin's page of each
  organization and hands it to the host through `linked/2`; what it means for prices,
  visibility or anything else is the host's to decide. ⚠️ Nothing in core's session or
  permission code reads `phoenix_kit_account_links`: a link lets nobody in. The link
  that lets a person act for an organization is `PhoenixKit.Users.OrganizationManagers`.

  Plan: `dev_docs/plans/2026-11-07-account-relationships.md`, Phase 2.

  ## Types

  A link has a `PhoenixKit.Users.RelationshipType` with `can_act` off, made on Users →
  Relationship types or with `RelationshipTypes.ensure/3`. For now such a type joins two
  organizations, and comes in two forms:

    * **two-sided** — each end reads it its own way: `name` on the `from` side ("Client
      of"), `inverse_name` on the `to` side ("Supplier of");
    * **mutual** — one name for both ("Partner"), and no direction. Its link is stored
      once, whichever end it was made from, and the mirror is refused.

  Two organizations can have several links at once: one per type, and for a two-sided
  type one in each direction (A buys from B and B buys from A). An exact duplicate is
  `{:error, :already_linked}`.

  ## Which accounts

  Any organization account, managed or with a login of its own. Both must be active when
  the link is made; a link stays when an account is deactivated later, and goes when one
  is deleted. An organization with a live link cannot be turned into a person account.

  ## Ending and history

  `end_link/2` and `host_remove/4` set `ended_at` and `ended_by` and keep the row. Making
  the same link again is a new row, so a pair's history stays. An ended link still counts
  as use of its type, which can then be archived but not deleted. `delete/2` removes an
  ended link for good, for a link that was a mistake; only an Owner may.

  ## Who may write

  `add/5`, `end_link/2` and `delete/2` take the page's
  `PhoenixKit.Users.ManagedOrganizations.Actor` and act only for an Owner or Admin in
  their own account, never for someone acting for an organization.

  ## Host application calls

  `host_add/5`, `host_update/5` and `host_remove/4` are for a host with its own screens,
  onboarding or import. **The host checks who may do this; the core does not.**
  `created_by` (`ended_by`) is the person on whose behalf the host acts. It is recorded
  on the link and as the actor of the activity entry, which carries `"via" => "host"`,
  and must be an active person that is neither a managed organization nor a service
  user, else `{:error, :forbidden}`. Never pass a value taken from request parameters.
  They join an outer `Repo.transaction/1` of the host, and an error rolls that
  transaction back too; the activity entry's broadcast goes out when it is logged, not
  at the outer commit.

  ## Reads for a host

  `linked/2`, `linked?/3` and `count_of/1` need no `Actor`: the caller decides who sees
  what. Never answer a request with them unchecked.

      for link <- AccountLinks.linked(company.uuid, type: "client_of", side: :to) do
        link.other   # an organization that is a client of `company`
      end
  """

  import Ecto.Query

  alias PhoenixKit.RepoHelper
  alias PhoenixKit.Users.AccountLink
  alias PhoenixKit.Users.Auth.Scope
  alias PhoenixKit.Users.Auth.User
  alias PhoenixKit.Users.ManagedOrganizations.Actor
  alias PhoenixKit.Users.ManagedOrganizations.Locks
  alias PhoenixKit.Users.PersonOrganizations
  alias PhoenixKit.Users.RelationshipType
  alias PhoenixKit.Users.RelationshipTypes

  @typedoc """
  A link as one of its ends sees it. `side` is that end's place in the link (`:from`,
  `:to`, or `:mutual` for a type with no direction) and `other` is the account at the
  other end.
  """
  @type entry :: %{
          uuid: String.t(),
          type: RelationshipType.t(),
          side: :from | :to | :mutual,
          other: User.t(),
          metadata: map(),
          created_by: User.t() | nil,
          inserted_at: DateTime.t(),
          ended_at: DateTime.t() | nil,
          ended_by: User.t() | nil
        }

  defp repo, do: RepoHelper.repo()

  ## Types

  @doc "The active types a link between two organizations can have, in display order."
  @spec link_types() :: [RelationshipType.t()]
  def link_types do
    [status: :active]
    |> RelationshipTypes.list_types()
    |> Enum.filter(&RelationshipType.between_organizations?/1)
  end

  ## Writes for an admin

  @doc """
  Links `from_uuid` to `to_uuid` with `type` (a `RelationshipType` or its key), for an
  Owner or Admin in their own account. For a mutual type the order of the two does not
  matter.

  ## Options

    * `:metadata` — a map for the host's own use, stored on the link

  Errors: `:forbidden`, `:same_account`, `:account_not_found`, `:account_inactive`,
  `:wrong_account_kind` (an end is not what the type joins), `:relationship_type_not_found`,
  `:relationship_type_archived`, `:relationship_type_acts` (a type that acts belongs to
  `OrganizationManagers`), `:invalid_metadata`, `:already_linked`.
  """
  @spec add(
          term(),
          String.t(),
          String.t(),
          RelationshipType.t() | String.t(),
          keyword()
        ) ::
          {:ok, AccountLink.t()} | {:error, term()}
  def add(actor, from_uuid, to_uuid, type, opts \\ []) do
    repo().transaction(fn ->
      ends = lock_ends!(from_uuid, to_uuid)
      authority = admin!(actor)
      insert!(ends, type, authority, opts)
    end)
  end

  @doc """
  Ends a link, keeping it as history. An ended link is returned as it is.
  `{:error, :not_found}` when there is no such link.
  """
  @spec end_link(term(), String.t()) :: {:ok, AccountLink.t()} | {:error, term()}
  def end_link(actor, link_uuid) do
    repo().transaction(fn ->
      link = lock_link!(link_uuid)
      authority = admin!(actor)
      end!(link, authority)
    end)
  end

  @doc """
  Deletes an ended link for good: the way out for one made by mistake. Only an Owner in
  their own account may, and only once the link has ended (`{:error, :link_is_live}`).
  """
  @spec delete(term(), String.t()) :: :ok | {:error, term()}
  def delete(actor, link_uuid) do
    result =
      repo().transaction(fn ->
        link = lock_link!(link_uuid)
        authority = admin!(actor)
        unless Scope.owner?(authority.scope), do: repo().rollback(:forbidden)
        if is_nil(link.ended_at), do: repo().rollback(:link_is_live)

        facts = facts(link)
        repo().delete!(link)
        log("account_link.deleted", link, authority, facts)
        :ok
      end)

    with {:ok, :ok} <- result, do: :ok
  end

  ## Writes for a host

  @doc "Host-application form of `add/5`; see the module documentation."
  @spec host_add(String.t(), String.t(), RelationshipType.t() | String.t(), User.t(), keyword()) ::
          {:ok, AccountLink.t()} | {:error, term()}
  def host_add(from_uuid, to_uuid, type, created_by, opts \\ []) do
    repo().transaction(fn ->
      ends = lock_ends!(from_uuid, to_uuid)
      authority = Actor.host!(created_by)
      insert!(ends, type, authority, opts)
    end)
  end

  @doc """
  Changes the live link of `type` between the two accounts, for a host. `changes` takes
  `:metadata`, which replaces the stored map. `{:error, :not_found}` when no such link
  is live.
  """
  @spec host_update(
          String.t(),
          String.t(),
          RelationshipType.t() | String.t(),
          keyword(),
          User.t()
        ) :: {:ok, AccountLink.t()} | {:error, term()}
  def host_update(from_uuid, to_uuid, type, changes, created_by) do
    repo().transaction(fn ->
      link = lock_live!(from_uuid, to_uuid, type) || repo().rollback(:not_found)
      authority = Actor.host!(created_by)
      metadata = metadata!(Keyword.get(changes, :metadata, link.metadata))

      updated = link |> Ecto.Changeset.change(metadata: metadata) |> repo().update!()
      log("account_link.changed", updated, authority, facts(updated))
      updated
    end)
  end

  @doc """
  Ends the live link of `type` between the two accounts, for a host, keeping it as
  history. `:ok` when no such link is live.
  """
  @spec host_remove(String.t(), String.t(), RelationshipType.t() | String.t(), User.t()) ::
          :ok | {:error, term()}
  def host_remove(from_uuid, to_uuid, type, ended_by) do
    result =
      repo().transaction(fn ->
        link = lock_live!(from_uuid, to_uuid, type)
        authority = Actor.host!(ended_by)
        if link, do: end!(link, authority)
        :ok
      end)

    with {:ok, :ok} <- result, do: :ok
  end

  ## Reads

  @doc """
  The links of an account, as that account sees them (`t:entry/0`): live ones first, by
  type and the other account's name, then ended ones, the latest first.

  ## Options

    * `:type` — only links of this type: a `RelationshipType` or its key
    * `:side` — `:from` or `:to`: only links where the account is that end. A mutual
      link has no direction and matches both
    * `:include_ended` — also the ended links. Default `false`
  """
  @spec linked(String.t(), keyword()) :: [entry()]
  def linked(account_uuid, opts \\ []) do
    case Ecto.UUID.cast(account_uuid) do
      {:ok, uuid} ->
        AccountLink
        |> where([l], l.from_uuid == ^uuid or l.to_uuid == ^uuid)
        |> live_unless(Keyword.get(opts, :include_ended, false))
        |> of_type(Keyword.get(opts, :type))
        |> preload([:relationship_type, :from, :to, :created_by, :ended_by])
        |> repo().all()
        |> Enum.map(&entry(&1, uuid))
        |> on_side(Keyword.get(opts, :side))
        |> Enum.sort_by(&sort_key/1)

      :error ->
        []
    end
  end

  @doc """
  Whether a live link of `type` joins `from_uuid` to `to_uuid`, in that direction. For a
  mutual type the order does not matter.
  """
  @spec linked?(String.t(), String.t(), RelationshipType.t() | String.t()) :: boolean()
  def linked?(from_uuid, to_uuid, type) do
    with %RelationshipType{} = type <- find_type(type),
         {:ok, from} <- Ecto.UUID.cast(from_uuid),
         {:ok, to} <- Ecto.UUID.cast(to_uuid) do
      {from, to} = stored_order(type, from, to)
      repo().exists?(live_query(from, to, type))
    else
      _ -> false
    end
  end

  @doc "How many live links an account has."
  @spec count_of(String.t()) :: non_neg_integer()
  def count_of(account_uuid) do
    case Ecto.UUID.cast(account_uuid) do
      {:ok, uuid} ->
        repo().aggregate(
          from(l in AccountLink,
            where: (l.from_uuid == ^uuid or l.to_uuid == ^uuid) and is_nil(l.ended_at)
          ),
          :count
        )

      :error ->
        0
    end
  end

  @doc "Whether an account has any link, an ended one included."
  @spec any?(String.t()) :: boolean()
  def any?(account_uuid) do
    case Ecto.UUID.cast(account_uuid) do
      {:ok, uuid} ->
        repo().exists?(from(l in AccountLink, where: l.from_uuid == ^uuid or l.to_uuid == ^uuid))

      :error ->
        false
    end
  end

  @doc """
  The links of each type, `%{type_uuid => %{live: count, total: count}}`, for a list of
  types. `total` counts the ended links too: they keep a type in use.
  """
  @spec counts_by_type() :: %{
          optional(String.t()) => %{live: non_neg_integer(), total: pos_integer()}
        }
  def counts_by_type do
    AccountLink
    |> group_by([l], l.relationship_type_uuid)
    |> select(
      [l],
      {l.relationship_type_uuid, count(l.uuid) |> filter(is_nil(l.ended_at)), count(l.uuid)}
    )
    |> repo().all()
    |> Map.new(fn {uuid, live, total} -> {uuid, %{live: live, total: total}} end)
  end

  @doc """
  The words for a link on its own side, in `lang` (default: the viewer's language): the
  type's name for the `from` end and for a mutual link, its inverse name for the `to`
  end. They read before the other account's name: "Client of" Acme.
  """
  @spec label(entry(), String.t() | nil) :: String.t()
  def label(entry, lang \\ nil)
  def label(%{side: :to, type: type}, lang), do: RelationshipTypes.inverse_name(type, lang)
  def label(%{type: type}, lang), do: RelationshipTypes.name(type, lang)

  @doc """
  Active organizations whose name contains `term`, for choosing the other end of a link,
  leaving out the ones in `exclude_uuids`.
  """
  @spec search(String.t(), [String.t()]) :: [User.t()]
  def search(term, exclude_uuids \\ []), do: PersonOrganizations.search(term, exclude_uuids)

  ## Shared bodies

  # Both ends' rows, locked in uuid order as every other organization lock is. The
  # lock is the one an account-type change takes, so an organization cannot become a
  # person while a link to it is being made.
  defp lock_ends!(from_uuid, to_uuid) do
    with {:ok, from_uuid} <- Ecto.UUID.cast(from_uuid),
         {:ok, to_uuid} <- Ecto.UUID.cast(to_uuid) do
      if from_uuid == to_uuid, do: repo().rollback(:same_account)
      accounts = Map.new(Locks.users!([from_uuid, to_uuid]), &{&1.uuid, &1})

      case {accounts[from_uuid], accounts[to_uuid]} do
        {%User{} = from, %User{} = to} -> {from, to}
        _ -> repo().rollback(:account_not_found)
      end
    else
      _ -> repo().rollback(:account_not_found)
    end
  end

  # An Owner or Admin in their own account, re-read from the live session rows.
  defp admin!(actor) do
    Locks.users!([Actor.person_uuid(actor)], "FOR KEY SHARE")
    actor |> Actor.admin() |> Locks.value!()
  end

  defp insert!({from, to}, type, authority, opts) do
    type = find_type(type) || repo().rollback(:relationship_type_not_found)
    if type.can_act, do: repo().rollback(:relationship_type_acts)
    unless type.status == "active", do: repo().rollback(:relationship_type_archived)

    unless from.account_type == type.from_kind and to.account_type == type.to_kind,
      do: repo().rollback(:wrong_account_kind)

    unless from.is_active and to.is_active, do: repo().rollback(:account_inactive)

    metadata = metadata!(Keyword.get(opts, :metadata, %{}))
    {from_uuid, to_uuid} = stored_order(type, from.uuid, to.uuid)

    if repo().exists?(live_query(from_uuid, to_uuid, type)), do: repo().rollback(:already_linked)

    link =
      %AccountLink{}
      |> AccountLink.changeset(%{
        from_uuid: from_uuid,
        to_uuid: to_uuid,
        relationship_type_uuid: type.uuid,
        created_by_uuid: authority.person_uuid,
        metadata: metadata
      })
      |> repo().insert()
      |> case do
        {:ok, link} -> link
        # Two requests at once: the loser trips the partial unique index.
        {:error, %Ecto.Changeset{}} -> repo().rollback(:already_linked)
      end

    log("account_link.added", link, authority, facts(link))
    link
  end

  defp end!(%AccountLink{ended_at: %DateTime{}} = link, _authority), do: link

  defp end!(%AccountLink{} = link, authority) do
    facts = facts(link)

    ended =
      link
      |> Ecto.Changeset.change(
        ended_at: DateTime.utc_now() |> DateTime.truncate(:second),
        ended_by_uuid: authority.person_uuid
      )
      |> repo().update!()

    log("account_link.ended", ended, authority, facts)
    ended
  end

  defp lock_link!(link_uuid) do
    with {:ok, uuid} <- Ecto.UUID.cast(link_uuid),
         %AccountLink{} = link <-
           repo().one(from(l in AccountLink, where: l.uuid == ^uuid, lock: "FOR UPDATE")) do
      link
    else
      _ -> repo().rollback(:not_found)
    end
  end

  defp lock_live!(from_uuid, to_uuid, type) do
    type = find_type(type) || repo().rollback(:relationship_type_not_found)

    with {:ok, from} <- Ecto.UUID.cast(from_uuid),
         {:ok, to} <- Ecto.UUID.cast(to_uuid) do
      {from, to} = stored_order(type, from, to)
      repo().one(from(l in live_query(from, to, type), lock: "FOR UPDATE"))
    else
      _ -> repo().rollback(:account_not_found)
    end
  end

  defp live_query(from_uuid, to_uuid, type) do
    from(l in AccountLink,
      where:
        l.from_uuid == ^from_uuid and l.to_uuid == ^to_uuid and
          l.relationship_type_uuid == ^type.uuid and is_nil(l.ended_at)
    )
  end

  # A mutual link has no direction: stored with the smaller uuid first, so the unique
  # index on (from, to, type) refuses its mirror as well. `mutual` never changes on a
  # type, so the order of a stored link never has to.
  defp stored_order(%RelationshipType{mutual: true}, a, b) when a > b, do: {b, a}
  defp stored_order(_type, a, b), do: {a, b}

  defp find_type(%RelationshipType{uuid: uuid}), do: RelationshipTypes.get_type(uuid)
  defp find_type(key) when is_binary(key), do: RelationshipTypes.get_type_by_key(key)
  defp find_type(_type), do: nil

  defp metadata!(metadata) when is_map(metadata) and not is_struct(metadata), do: metadata
  defp metadata!(_metadata), do: repo().rollback(:invalid_metadata)

  defp live_unless(query, true), do: query
  defp live_unless(query, _false), do: where(query, [l], is_nil(l.ended_at))

  defp of_type(query, nil), do: query

  defp of_type(query, %RelationshipType{uuid: uuid}),
    do: where(query, [l], l.relationship_type_uuid == ^uuid)

  defp of_type(query, key) when is_binary(key) do
    from(l in query,
      join: type in assoc(l, :relationship_type),
      where: type.key == ^key
    )
  end

  defp on_side(entries, side) when side in [:from, :to],
    do: Enum.filter(entries, &(&1.side in [side, :mutual]))

  defp on_side(entries, _any), do: entries

  defp entry(%AccountLink{} = link, account_uuid) do
    {side, other} =
      cond do
        link.relationship_type.mutual and link.from_uuid == account_uuid -> {:mutual, link.to}
        link.relationship_type.mutual -> {:mutual, link.from}
        link.from_uuid == account_uuid -> {:from, link.to}
        true -> {:to, link.from}
      end

    %{
      uuid: link.uuid,
      type: link.relationship_type,
      side: side,
      other: other,
      metadata: link.metadata,
      created_by: link.created_by,
      inserted_at: link.inserted_at,
      ended_at: link.ended_at,
      ended_by: link.ended_by
    }
  end

  defp sort_key(%{ended_at: nil} = entry) do
    {0, entry.type.position, entry.type.key,
     String.downcase(PersonOrganizations.name(entry.other)), entry.uuid}
  end

  defp sort_key(%{ended_at: ended_at} = entry),
    do: {1, -DateTime.to_unix(ended_at), "", "", entry.uuid}

  defp facts(%AccountLink{} = link) do
    link = repo().preload(link, [:relationship_type, :from, :to])

    %{
      "relationship_type" => link.relationship_type.key,
      "from_uuid" => link.from_uuid,
      "from_name" => PersonOrganizations.name(link.from),
      "to_uuid" => link.to_uuid,
      "to_name" => PersonOrganizations.name(link.to)
    }
  end

  # No `target_uuid`: the two organizations do not see their links in core, so nobody
  # is notified.
  defp log(action, link, authority, facts) do
    metadata = if authority.kind == :host, do: Map.put(facts, "via", "host"), else: facts

    PhoenixKit.Activity.log(%{
      action: action,
      module: "users",
      mode: "manual",
      actor_uuid: authority.actor_uuid,
      impersonated_by_uuid: Map.get(authority, :impersonated_by_uuid),
      resource_type: "account_link",
      resource_uuid: link.uuid,
      metadata: metadata
    })
  end
end
