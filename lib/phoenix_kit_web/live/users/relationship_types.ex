defmodule PhoenixKitWeb.Live.Users.RelationshipTypes do
  @moduledoc """
  The kinds of link between accounts (Users -> Relationship types), in two groups: a
  person at an organization, and two organizations.

  For a person, a type says how far someone can go; roles say what they can do there. So
  this page shows what each type allows in words, and how many people have it, rather
  than the flags underneath. A type between organizations grants nothing, and shows how
  many links it has. What a type is stays fixed once it exists: see
  `PhoenixKit.Users.RelationshipType`.
  """
  use PhoenixKitWeb, :live_view

  alias PhoenixKit.Users.AccountLinks
  alias PhoenixKit.Users.RelationshipType
  alias PhoenixKit.Users.RelationshipTypes
  alias PhoenixKit.Utils.Routes
  alias PhoenixKitWeb.Actor

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, gettext("Relationship types"))
     |> assign(:page_section, gettext("Users"))
     |> assign(:page_section_path, Routes.path("/admin/users"))
     |> assign(:groups, [])
     |> assign(:counts, %{})
     |> assign(:link_counts, %{})}
  end

  @impl true
  def handle_params(_params, _uri, socket), do: {:noreply, load(socket)}

  defp load(socket) do
    {between, people} =
      Enum.split_with(RelationshipTypes.list_types(), &RelationshipType.between_organizations?/1)

    assign(socket,
      groups: groups(people, between),
      counts: RelationshipTypes.link_counts(),
      link_counts: AccountLinks.counts_by_type()
    )
  end

  # The second group has no heading of its own to explain until a type is in it.
  defp groups(people, []), do: [%{id: "people", title: nil, types: people}]

  defp groups(people, between) do
    [
      %{id: "people", title: gettext("A person at an organization"), types: people},
      %{id: "organizations", title: gettext("Between organizations"), types: between}
    ]
  end

  @impl true
  def handle_event("archive", %{"uuid" => uuid}, socket) do
    with_type(socket, uuid, fn type ->
      RelationshipTypes.archive_type(type, actor_uuid: Actor.uuid(socket))
    end)
  end

  def handle_event("restore", %{"uuid" => uuid}, socket) do
    with_type(socket, uuid, fn type ->
      RelationshipTypes.restore_type(type, actor_uuid: Actor.uuid(socket))
    end)
  end

  def handle_event("delete", %{"uuid" => uuid}, socket) do
    with_type(socket, uuid, fn type ->
      RelationshipTypes.delete_type(type, actor_uuid: Actor.uuid(socket))
    end)
  end

  def handle_event("move", %{"uuid" => uuid, "direction" => direction}, socket)
      when direction in ["up", "down"] do
    # A type moves among its own group; the groups keep their order.
    groups = Enum.map(socket.assigns.groups, fn group -> Enum.map(group.types, & &1.uuid) end)

    case Enum.find(groups, &(uuid in &1)) do
      nil ->
        {:noreply, socket}

      uuids ->
        index = Enum.find_index(uuids, &(&1 == uuid))
        other = if direction == "up", do: index - 1, else: index + 1
        moved = swap(uuids, index, other)

        groups
        |> Enum.flat_map(fn group -> if group == uuids, do: moved, else: group end)
        |> RelationshipTypes.reorder()

        {:noreply, load(socket)}
    end
  end

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  defp swap(list, index, other) when other < 0 or other >= length(list) or index == other,
    do: list

  defp swap(list, index, other) do
    list
    |> List.replace_at(index, Enum.at(list, other))
    |> List.replace_at(other, Enum.at(list, index))
  end

  defp with_type(socket, uuid, fun) do
    case RelationshipTypes.get_type(uuid) do
      %RelationshipType{} = type ->
        case fun.(type) do
          {:ok, _} -> {:noreply, load(socket)}
          {:error, reason} -> {:noreply, socket |> put_flash(:error, message(reason)) |> load()}
        end

      nil ->
        {:noreply, load(socket)}
    end
  end

  defp message(:in_use),
    do: gettext("This type is in use, so it can only be archived.")

  defp message(:builtin), do: gettext("A built-in type cannot be deleted.")
  defp message(_reason), do: gettext("That change is not available.")

  defp ability(%RelationshipType{can_manage: true}),
    do: gettext("Act for an organization and manage its people and profile")

  defp ability(%RelationshipType{can_act: true}),
    do: gettext("Act for an organization, but not manage it")

  defp ability(%RelationshipType{mutual: true} = type),
    do: gettext("%{name}, the same for both organizations", name: RelationshipTypes.name(type))

  defp ability(%RelationshipType{} = type) do
    gettext("%{name} on one side, %{inverse} on the other",
      name: RelationshipTypes.name(type),
      inverse: RelationshipTypes.inverse_name(type)
    )
  end

  # People for an acting type; links for one between organizations, with the ended
  # ones said apart, since they keep the type from being deleted.
  defp usage(%RelationshipType{can_act: true} = type, counts, _link_counts) do
    count = Map.get(counts, type.uuid, 0)
    ngettext("%{count} person", "%{count} people", count, count: count)
  end

  defp usage(%RelationshipType{} = type, _counts, link_counts) do
    %{live: live, total: total} = Map.get(link_counts, type.uuid, %{live: 0, total: 0})
    links = ngettext("%{count} link", "%{count} links", live, count: live)

    if total > live,
      do: links <> " · " <> ngettext("%{count} ended", "%{count} ended", total - live),
      else: links
  end

  defp used(%RelationshipType{can_act: true} = type, counts, _link_counts),
    do: Map.get(counts, type.uuid, 0)

  defp used(%RelationshipType{} = type, _counts, link_counts),
    do: Map.get(link_counts, type.uuid, %{total: 0}).total

  # `manager` is what every grant has been; a site cannot do without it.
  defp archivable?(%RelationshipType{key: "manager"}), do: false
  defp archivable?(%RelationshipType{status: status}), do: status == "active"

  defp deletable?(%RelationshipType{builtin: true}, _count), do: false
  defp deletable?(%RelationshipType{}, count), do: count == 0

  @impl true
  def render(assigns) do
    ~H"""
    <PhoenixKitWeb.Components.LayoutWrapper.app_layout
      socket={@socket}
      flash={@flash}
      phoenix_kit_current_scope={@phoenix_kit_current_scope}
      page_title={@page_title}
      page_section={@page_section}
      page_section_path={@page_section_path}
      current_path={Routes.path("/admin/users/relationship-types")}
    >
      <div class="max-w-3xl mx-auto px-4 py-6 space-y-5">
        <div class="flex flex-wrap items-start justify-between gap-3">
          <p class="text-base-content/70 max-w-xl">
            {gettext(
              "How accounts can be connected. For a person at an organization, a type says how far they can go and the roles on their link say what they can do there. A type between two organizations records a link and grants no access."
            )}
          </p>
          <.pk_link_button
            navigate="/admin/users/relationship-types/new"
            variant="primary"
            class="btn-sm"
          >
            <.icon name="hero-plus" class="w-4 h-4" /> {gettext("New type")}
          </.pk_link_button>
        </div>

        <div :for={group <- @groups} id={"relationship-types-#{group.id}"} class="space-y-2">
          <h2 :if={group.title} class="font-semibold">{group.title}</h2>
          <div class="card bg-base-100 shadow-sm">
            <div class="card-body py-2">
              <div
                :for={{type, index} <- Enum.with_index(group.types)}
                id={"relationship-type-#{type.uuid}"}
                class="border-b border-base-300 py-3 last:border-b-0 flex flex-wrap items-start justify-between gap-3"
              >
                <div class="min-w-0 space-y-1">
                  <div class="flex flex-wrap items-center gap-2">
                    <span class="font-medium">{RelationshipTypes.name(type)}</span>
                    <span :if={type.status == "archived"} class="badge badge-sm badge-ghost">
                      {gettext("Archived")}
                    </span>
                  </div>
                  <div class="text-sm text-base-content/70">{ability(type)}</div>
                  <div class="text-xs opacity-60">{usage(type, @counts, @link_counts)}</div>
                </div>
                <div class="flex flex-wrap items-center gap-1">
                  <button
                    type="button"
                    class="btn btn-sm btn-ghost btn-square"
                    phx-click="move"
                    phx-value-uuid={type.uuid}
                    phx-value-direction="up"
                    disabled={index == 0}
                    aria-label={gettext("Move up")}
                  >
                    <.icon name="hero-arrow-up" class="w-4 h-4" />
                  </button>
                  <button
                    type="button"
                    class="btn btn-sm btn-ghost btn-square"
                    phx-click="move"
                    phx-value-uuid={type.uuid}
                    phx-value-direction="down"
                    disabled={index == length(group.types) - 1}
                    aria-label={gettext("Move down")}
                  >
                    <.icon name="hero-arrow-down" class="w-4 h-4" />
                  </button>
                  <.pk_link_button
                    navigate={"/admin/users/relationship-types/#{type.uuid}/edit"}
                    variant="outline"
                    class="btn-sm"
                  >
                    {gettext("Edit")}
                  </.pk_link_button>
                  <button
                    :if={archivable?(type)}
                    type="button"
                    class="btn btn-sm btn-ghost"
                    phx-click="archive"
                    phx-value-uuid={type.uuid}
                    data-confirm={
                      if type.can_act,
                        do:
                          gettext(
                            "Archive this type? People who have it keep it; nobody new can get it."
                          ),
                        else:
                          gettext(
                            "Archive this type? Its links stay; no new link of this type can be made."
                          )
                    }
                  >
                    {gettext("Archive")}
                  </button>
                  <button
                    :if={type.status == "archived"}
                    type="button"
                    class="btn btn-sm btn-ghost"
                    phx-click="restore"
                    phx-value-uuid={type.uuid}
                  >
                    {gettext("Restore")}
                  </button>
                  <button
                    :if={deletable?(type, used(type, @counts, @link_counts))}
                    type="button"
                    class="btn btn-sm btn-ghost text-error"
                    phx-click="delete"
                    phx-value-uuid={type.uuid}
                    data-confirm={gettext("Delete this type?")}
                  >
                    {gettext("Delete")}
                  </button>
                </div>
              </div>
            </div>
          </div>
        </div>
      </div>
    </PhoenixKitWeb.Components.LayoutWrapper.app_layout>
    """
  end
end
