defmodule PhoenixKitWeb.Live.Components.OrganizationLinks do
  @moduledoc """
  An organization's links to other organizations, on the admin's page of it
  (`PhoenixKit.Users.AccountLinks`): "Client of Acme", "Partner Borealis". They are
  recorded facts and grant no access, and only admins see them.

  Two views of the same links:

    * `view={:row}` (default) — a row of chips beside People. × ends a link on a second
      click (`<.confirm_button>`); "+ Add" opens a choice of how this organization reads
      the link and a search for the other one, which links on Enter. The first five
      show; "+N more" opens the Relationships tab.
    * `view={:list}` — the Relationships tab: every link with who made it and when, the
      ended ones included. A live link can be ended; an Owner can delete an ended one
      for good.

  ## Attrs

    * `id`, `organization` — required.
    * `actor` — the page's `ManagedOrganizations.Actor` (from the session).
    * `can_edit` — whether to offer the changes (an Owner or Admin in their own
      account). Without it everything is read-only; the context refuses anyway.
    * `can_delete` — whether to offer deleting an ended link (an Owner). The context
      checks again.
    * `notice` — a line saying why nothing can be changed, when `can_edit` is false.
    * `rev` — any value the page changes after a link changed, so that both views
      reload.

  After every change the LiveView gets `{PhoenixKitWeb.Live.Components.OrganizationLinks, :changed}`.
  What happened, or why nothing did, comes as
  `{PhoenixKitWeb.Live.Components.OrganizationLinks, {:flash, kind, message}}` for the
  LiveView to show: a flash put in a component stays in the component.
  """
  use PhoenixKitWeb, :live_component

  alias PhoenixKit.Users.AccountLinks
  alias PhoenixKit.Users.Auth.User
  alias PhoenixKit.Users.PersonOrganizations
  alias PhoenixKit.Users.RelationshipTypes
  alias PhoenixKit.Utils.Date, as: UtilsDate

  @max_shown 5

  @impl true
  def mount(socket) do
    {:ok, assign(socket, adding: false, term: "", results: [], choice: nil)}
  end

  @impl true
  def update(assigns, socket) do
    view = Map.get(assigns, :view, :row)

    socket =
      socket
      |> assign(:id, assigns.id)
      |> assign(:view, view)
      |> assign(:organization, assigns.organization)
      |> assign(:actor, Map.get(assigns, :actor))
      |> assign(:can_edit, Map.get(assigns, :can_edit, false))
      |> assign(:can_delete, Map.get(assigns, :can_delete, false))
      |> assign(:notice, Map.get(assigns, :notice))
      |> load({assigns.organization.uuid, view, Map.get(assigns, :rev)})

    {:ok, assign(socket, :choice, current_choice(socket.assigns))}
  end

  # The links and the types are read when the component first renders, when it is
  # given another organization and when the page says they changed (`rev`), not at
  # every render of the page: the page passes `can_edit` as a function call over all
  # its assigns, so `update/2` runs whenever anything on it changes (a flash, a
  # note being typed), and each read is every link of the organization with both
  # accounts and both authors.
  defp load(%{assigns: %{loaded: key}} = socket, key), do: socket

  defp load(socket, {organization_uuid, view, _rev} = key) do
    socket
    |> assign(:loaded, key)
    |> assign(:entries, AccountLinks.linked(organization_uuid, include_ended: view == :list))
    |> assign(:choices, choices(AccountLinks.link_types()))
  end

  # How this organization can read a new link: both ends of a two-sided type, one
  # entry for a mutual one. The value names the type and this organization's side.
  defp choices(types) do
    Enum.flat_map(types, fn type ->
      if type.mutual do
        [%{value: "#{type.key}:mutual", label: RelationshipTypes.name(type), type: type}]
      else
        [
          %{value: "#{type.key}:from", label: RelationshipTypes.name(type), type: type},
          %{value: "#{type.key}:to", label: RelationshipTypes.inverse_name(type), type: type}
        ]
      end
    end)
  end

  defp current_choice(%{choices: choices, choice: choice}) do
    cond do
      Enum.any?(choices, &(&1.value == choice)) -> choice
      choices == [] -> nil
      true -> hd(choices).value
    end
  end

  @impl true
  def handle_event(_event, _params, %{assigns: %{can_edit: false}} = socket),
    do: {:noreply, socket}

  def handle_event("open", _params, socket) do
    {:noreply, socket |> assign(adding: true, term: "") |> search()}
  end

  def handle_event("close", _params, socket), do: {:noreply, close(socket)}

  def handle_event("search", %{"term" => term} = params, socket) when is_binary(term) do
    {:noreply, socket |> assign(:term, term) |> choose(params["choice"]) |> search()}
  end

  # Enter in the search links the first match.
  def handle_event("submit", %{"term" => term} = params, socket) when is_binary(term) do
    socket = socket |> assign(:term, term) |> choose(params["choice"]) |> search()

    case socket.assigns.results do
      [organization | _] -> link(socket, organization.uuid)
      [] -> {:noreply, socket}
    end
  end

  def handle_event("link", %{"uuid" => uuid}, socket), do: link(socket, uuid)

  def handle_event("end", %{"uuid" => uuid}, socket) do
    case AccountLinks.end_link(socket.assigns.actor, uuid) do
      {:ok, _link} -> {:noreply, changed(socket, gettext("The relationship was ended."))}
      {:error, reason} -> {:noreply, refused(socket, reason)}
    end
  end

  def handle_event("delete", %{"uuid" => uuid}, socket) do
    case AccountLinks.delete(socket.assigns.actor, uuid) do
      :ok -> {:noreply, changed(socket, gettext("The relationship was deleted."))}
      {:error, reason} -> {:noreply, refused(socket, reason)}
    end
  end

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  # Only a choice the form really offers is kept; anything else leaves it as it was.
  defp choose(socket, value) do
    if Enum.any?(socket.assigns.choices, &(&1.value == value)),
      do: assign(socket, :choice, value),
      else: socket
  end

  defp link(socket, other_uuid) do
    %{actor: actor, organization: org} = socket.assigns

    with %{type: type, value: value} <- chosen(socket.assigns),
         {from, to} <- ends(value, org.uuid, other_uuid),
         {:ok, _link} <- AccountLinks.add(actor, from, to, type) do
      {:noreply, socket |> close() |> changed(gettext("The relationship was added."))}
    else
      {:error, reason} -> {:noreply, refused(socket, reason)}
      _ -> {:noreply, socket}
    end
  end

  defp chosen(%{choices: choices, choice: choice}), do: Enum.find(choices, &(&1.value == choice))

  # "Client of" read from this organization makes it the `from` end; the other name
  # of the same type makes it the `to` end.
  defp ends(value, own_uuid, other_uuid) do
    if String.ends_with?(value, ":to"), do: {other_uuid, own_uuid}, else: {own_uuid, other_uuid}
  end

  defp side(value) do
    cond do
      String.ends_with?(value, ":to") -> :to
      String.ends_with?(value, ":mutual") -> :mutual
      true -> :from
    end
  end

  # The organization itself, and the ones the chosen link already joins it to.
  defp search(socket) do
    %{organization: org, entries: entries, term: term} = socket.assigns

    taken =
      case chosen(socket.assigns) do
        %{type: type, value: value} ->
          for entry <- entries,
              is_nil(entry.ended_at),
              entry.type.uuid == type.uuid,
              entry.side == side(value),
              do: entry.other.uuid

        nil ->
          []
      end

    assign(socket, :results, AccountLinks.search(term, [org.uuid | taken]))
  end

  defp close(socket), do: assign(socket, adding: false, term: "", results: [])

  defp changed(socket, message) do
    send(self(), {__MODULE__, :changed})
    send(self(), {__MODULE__, {:flash, :info, message}})
    socket
  end

  defp refused(socket, reason) do
    send(self(), {__MODULE__, {:flash, :error, error_text(reason)}})
    socket
  end

  defp error_text(:forbidden),
    do: gettext("Only an Owner or Admin can change an organization's relationships.")

  defp error_text(:already_linked),
    do: gettext("These two organizations already have this relationship.")

  defp error_text(:account_inactive),
    do: gettext("Only active organizations can be linked.")

  defp error_text(:relationship_type_archived),
    do: gettext("This relationship type is archived, so it takes no new links.")

  defp error_text(:link_is_live),
    do: gettext("End the relationship first; only an ended one can be deleted.")

  defp error_text(_reason), do: gettext("This change is not available.")

  defp name(%User{} = account), do: PersonOrganizations.name(account)

  defp who(%User{} = user), do: User.display_name(user)
  defp who(_deleted), do: gettext("a deleted account")

  defp date(%DateTime{} = at), do: UtilsDate.format_date_with_user_format(DateTime.to_date(at))

  @impl true
  def render(%{view: :list} = assigns) do
    ~H"""
    <div id={@id} class="card bg-base-200 shadow-sm">
      <div class="card-body">
        <h3 class="card-title text-lg">{gettext("Relationships with other organizations")}</h3>
        <p class="text-sm text-base-content/70">
          {gettext(
            "Recorded links between this organization and others. They grant no access. An ended one stays here as history."
          )}
        </p>
        <p :if={not @can_edit and @notice} id={"#{@id}-notice"} class="text-xs text-base-content/60">
          <.icon name="hero-information-circle" class="w-3.5 h-3.5 inline -mt-0.5" /> {@notice}
        </p>

        <.empty_state
          :if={@entries == []}
          icon="hero-link"
          title={gettext("No relationships yet")}
        />

        <div :if={@entries != []} class="overflow-x-auto">
          <table class="table table-sm">
            <thead>
              <tr>
                <th>{gettext("Relationship")}</th>
                <th>{gettext("Added")}</th>
                <th>{gettext("Ended")}</th>
                <th><span class="sr-only">{gettext("Actions")}</span></th>
              </tr>
            </thead>
            <tbody>
              <tr
                :for={entry <- @entries}
                id={"#{@id}-link-#{entry.uuid}"}
                class={entry.ended_at && "text-base-content/60"}
              >
                <td>
                  <span class="text-base-content/60">{AccountLinks.label(entry)}</span>
                  <.pk_link
                    navigate={"/admin/users/view/#{entry.other.uuid}"}
                    class="font-medium hover:underline"
                  >
                    {name(entry.other)}
                  </.pk_link>
                </td>
                <td>
                  {gettext("%{date} by %{name}",
                    date: date(entry.inserted_at),
                    name: who(entry.created_by)
                  )}
                </td>
                <td>
                  <span :if={entry.ended_at}>
                    {gettext("%{date} by %{name}",
                      date: date(entry.ended_at),
                      name: who(entry.ended_by)
                    )}
                  </span>
                </td>
                <td class="text-right whitespace-nowrap">
                  <.confirm_button
                    :if={@can_edit and is_nil(entry.ended_at)}
                    id={"#{@id}-end-#{entry.uuid}"}
                    phx-click="end"
                    phx-value-uuid={entry.uuid}
                    phx-target={@myself}
                    label={gettext("End")}
                    confirm_label={gettext("End relationship")}
                    size="xs"
                  />
                  <button
                    :if={@can_delete and entry.ended_at}
                    type="button"
                    id={"#{@id}-delete-#{entry.uuid}"}
                    phx-click="delete"
                    phx-value-uuid={entry.uuid}
                    phx-target={@myself}
                    class="btn btn-ghost btn-xs text-error"
                    {confirm_attrs(
                      gettext("Delete this ended relationship for good? It leaves the history too."),
                      label: gettext("Delete forever"),
                      danger: true
                    )}
                  >
                    {gettext("Delete")}
                  </button>
                </td>
              </tr>
            </tbody>
          </table>
        </div>
      </div>
    </div>
    """
  end

  def render(assigns) do
    shown = Enum.take(assigns.entries, @max_shown)

    assigns =
      assign(assigns,
        shown: shown,
        more: length(assigns.entries) - length(shown),
        can_add: assigns.can_edit and assigns.choices != []
      )

    ~H"""
    <div id={@id} class="space-y-2">
      <div class="flex flex-wrap items-center gap-2">
        <span class="text-xs font-medium text-base-content/60">{gettext("Relationships")}:</span>

        <span :if={@entries == [] and not @can_add} class="text-xs text-base-content/50">
          {gettext("None")}
        </span>

        <span
          :for={entry <- @shown}
          id={"#{@id}-link-#{entry.uuid}"}
          class="inline-flex items-center gap-1 rounded-full border border-base-300 bg-base-100 px-2 py-0.5 text-xs"
        >
          <span class="text-base-content/60">{AccountLinks.label(entry)}</span>
          <.pk_link
            navigate={"/admin/users/view/#{entry.other.uuid}"}
            class="font-medium hover:underline"
          >
            {name(entry.other)}
          </.pk_link>
          <.confirm_button
            :if={@can_edit}
            id={"#{@id}-end-#{entry.uuid}"}
            phx-click="end"
            phx-value-uuid={entry.uuid}
            phx-target={@myself}
            icon="hero-x-mark"
            icon_only
            label={
              gettext("End %{relationship} %{name}",
                relationship: AccountLinks.label(entry),
                name: name(entry.other)
              )
            }
            size="xs"
            class="btn-circle ml-0.5 h-5 min-h-0 w-5"
          />
        </span>

        <.pk_link
          :if={@more > 0}
          id={"#{@id}-more"}
          navigate={"/admin/users/view/#{@organization.uuid}?tab=relationships"}
          class="text-xs link link-hover text-base-content/60"
        >
          {ngettext("+%{count} more", "+%{count} more", @more)}
        </.pk_link>

        <button
          :if={@can_add and not @adding}
          type="button"
          id={"#{@id}-open"}
          phx-click="open"
          phx-target={@myself}
          class="btn btn-ghost btn-xs gap-1"
        >
          <.icon name="hero-plus" class="w-3 h-3" /> {gettext("Add")}
        </button>
      </div>

      <p :if={not @can_edit and @notice} id={"#{@id}-notice"} class="text-xs text-base-content/60">
        <.icon name="hero-information-circle" class="w-3.5 h-3.5 inline -mt-0.5" /> {@notice}
      </p>

      <%!-- One line: how this organization reads the link, then the other organization.
           Enter links the first match. --%>
      <div :if={@adding} class="relative max-w-xl">
        <form
          id={"#{@id}-form"}
          phx-change="search"
          phx-submit="submit"
          phx-target={@myself}
          class="flex flex-wrap items-center gap-2"
          autocomplete="off"
        >
          <select name="choice" class="select select-sm w-auto" aria-label={gettext("Relationship")}>
            <option :for={choice <- @choices} value={choice.value} selected={choice.value == @choice}>
              {choice.label}
            </option>
          </select>
          <label class="input input-sm flex-1 min-w-48">
            <.icon name="hero-magnifying-glass" class="w-4 h-4 opacity-60" />
            <input
              id={"#{@id}-term"}
              type="text"
              name="term"
              value={@term}
              placeholder={gettext("Find an organization")}
              phx-debounce="150"
              phx-keydown="close"
              phx-key="Escape"
              phx-target={@myself}
              phx-mounted={Phoenix.LiveView.JS.focus()}
              class="grow"
            />
          </label>
          <button type="button" phx-click="close" phx-target={@myself} class="btn btn-sm btn-ghost">
            {gettext("Cancel")}
          </button>
        </form>

        <ul
          id={"#{@id}-results"}
          class="menu menu-sm bg-base-100 rounded-box shadow-lg border border-base-300 mt-1 w-full z-20"
        >
          <li :for={{organization, index} <- Enum.with_index(@results)}>
            <button
              type="button"
              id={"#{@id}-pick-#{organization.uuid}"}
              phx-click="link"
              phx-value-uuid={organization.uuid}
              phx-target={@myself}
              class={["flex justify-between", index == 0 && "menu-active"]}
            >
              <span class="truncate">{name(organization)}</span>
              <kbd :if={index == 0} class="kbd kbd-xs">↵</kbd>
            </button>
          </li>
          <li :if={@results == []} class="menu-disabled">
            <span class="text-xs">{gettext("No other organization matches.")}</span>
          </li>
        </ul>
      </div>
    </div>
    """
  end
end
