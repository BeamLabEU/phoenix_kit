defmodule PhoenixKitWeb.Live.Settings.Overview do
  @moduledoc """
  The first page of Settings (`/admin/settings`): every section the viewer can
  open, and a search across what the sections change.

  The sections are the subtabs of the Settings entry of the admin menu
  (`PhoenixKitWeb.Live.Settings.Sections`), so a module's or the host's
  settings page is listed without a change here. What the search finds inside
  a section is what its tab declares in `metadata`
  (`PhoenixKit.Dashboard.SettingsCatalog`).

  The query lives in the URL (`?q=time+zone`): a result page can be linked to,
  refreshed and returned to with the Back button. Enter opens the first result.

  The page is open to whoever sees the Settings entry
  (`PhoenixKit.Dashboard.AdminTabs.settings_visible?/1`, applied by
  `PhoenixKitWeb.Users.Auth`); each section's own page keeps its own gate.

  The General page used to be served at this path. A link to one of its tabs
  (`/admin/settings?tab=datetime`) is sent on to `/admin/settings/general`.
  """
  use PhoenixKitWeb, :live_view
  use Gettext, backend: PhoenixKitWeb.Gettext

  alias PhoenixKit.Utils.Routes
  alias PhoenixKitWeb.Live.Settings.Sections

  @max_query_length 100

  @impl true
  def mount(_params, _session, socket) do
    socket =
      socket
      |> assign(:page_title, gettext("Settings"))
      |> assign(:page_subtitle, gettext("Every settings section, and a search across them"))
      |> assign(:query, "")

    {:ok, socket}
  end

  @impl true
  def handle_params(%{"tab" => tab}, _uri, socket) when is_binary(tab) do
    {:noreply, push_navigate(socket, to: general_path(tab), replace: true)}
  end

  def handle_params(params, _uri, socket) do
    {:noreply, assign(socket, :query, clean_query(params["q"]))}
  end

  @impl true
  def handle_event("search", %{"q" => query}, socket) do
    {:noreply, push_patch(socket, to: overview_path(clean_query(query)), replace: true)}
  end

  # Enter: the first result, as in the header's section switcher.
  def handle_event("open_first", %{"q" => query}, socket) do
    query = clean_query(query)

    case first_result(socket, query) do
      nil -> {:noreply, push_patch(socket, to: overview_path(query), replace: true)}
      result -> {:noreply, push_navigate(socket, to: Routes.path(result.path))}
    end
  end

  defp first_result(socket, query) do
    socket.assigns[:phoenix_kit_current_scope]
    |> Sections.for_scope()
    |> Sections.search(query)
    |> List.first()
  end

  defp clean_query(query) when is_binary(query) do
    if String.valid?(query),
      do: query |> String.slice(0, @max_query_length) |> String.trim_leading(),
      else: ""
  end

  defp clean_query(_query), do: ""

  defp overview_path(""), do: Routes.path(Sections.root_path())

  defp overview_path(query),
    do: Routes.path(Sections.root_path() <> "?" <> URI.encode_query(%{"q" => query}))

  # Only a tab id is carried over; anything else opens General's first tab.
  defp general_path(tab) do
    if tab =~ ~r/\A[a-z_]{1,40}\z/,
      do: Routes.path(Sections.root_path() <> "/general?tab=" <> tab),
      else: Routes.path(Sections.root_path() <> "/general")
  end

  @impl true
  def render(assigns) do
    ~H"""
    <PhoenixKitWeb.Components.LayoutWrapper.app_layout
      socket={@socket}
      flash={@flash}
      phoenix_kit_current_scope={assigns[:phoenix_kit_current_scope]}
      page_title={@page_title}
      page_subtitle={@page_subtitle}
      current_path={@url_path}
      current_locale={@current_locale}
    >
      <div id="settings-overview" class="flex flex-col gap-6 px-4 py-6">
        <.form
          for={%{}}
          id="settings-search-form"
          phx-change="search"
          phx-submit="open_first"
          class="w-full max-w-2xl"
        >
          <label class="input input-lg w-full">
            <.icon name="hero-magnifying-glass" class="w-5 h-5 opacity-50" />
            <input
              id="settings-search"
              type="search"
              name="q"
              value={@query}
              placeholder={gettext("What do you want to change?")}
              aria-label={gettext("Search settings")}
              aria-controls="settings-browser"
              autocomplete="off"
              autofocus
              maxlength={max_query_length()}
              phx-debounce="150"
              class="grow"
            />
          </label>
        </.form>

        <.browser scope={assigns[:phoenix_kit_current_scope]} query={@query} />
      </div>
    </PhoenixKitWeb.Components.LayoutWrapper.app_layout>
    """
  end

  defp max_query_length, do: @max_query_length

  attr :scope, :any, required: true
  attr :query, :string, required: true

  # The sections are read here, at render, like the sidebar's: a change of the
  # viewer's rights redraws the list with the scope, with no step of its own.
  defp browser(assigns) do
    sections = Sections.for_scope(assigns.scope)
    searching? = String.trim(assigns.query) != ""

    {module_sections, site_sections} = Enum.split_with(sections, & &1.module?)

    assigns =
      assign(assigns,
        sections: sections,
        site_sections: site_sections,
        module_sections: module_sections,
        searching?: searching?,
        results: if(searching?, do: Sections.search(sections, assigns.query), else: [])
      )

    ~H"""
    <div id="settings-browser" class="flex flex-col gap-6">
      <ul
        :if={@results != []}
        id="settings-search-results"
        class="flex flex-col gap-1 w-full max-w-2xl"
      >
        <li :for={result <- @results}>
          <.link
            navigate={Routes.path(result.path)}
            data-result-kind={result.kind}
            class="flex items-center gap-3 rounded-box border border-transparent px-3 py-2 hover:bg-base-200 hover:border-base-300 focus:bg-base-200 focus:outline-none"
          >
            <span class="rounded-field bg-base-200 p-2 shrink-0">
              <.icon name={result.icon} class="w-5 h-5 text-base-content/70" />
            </span>
            <span class="min-w-0 grow">
              <span class="block font-medium truncate">{result.label}</span>
              <span
                :if={result.context != []}
                class="block text-sm text-base-content/60 truncate"
              >
                {Enum.join(result.context, " › ")}
              </span>
              <span
                :if={result.context == [] and result.description}
                class="block text-sm text-base-content/60 truncate"
              >
                {result.description}
              </span>
            </span>
            <.icon name="hero-chevron-right-mini" class="w-5 h-5 shrink-0 text-base-content/40" />
          </.link>
        </li>
      </ul>

      <div :if={@searching? and @results == [] and @sections != []} id="settings-search-empty">
        <.empty_state
          icon="hero-magnifying-glass"
          title={gettext("No setting matches your search")}
          description={gettext("Try another word, or pick a section below.")}
        />
      </div>

      <div :if={@sections == []} id="settings-no-sections">
        <.empty_state
          icon="hero-cog-6-tooth"
          title={gettext("There is no settings section you can open")}
        />
      </div>

      <div :if={@results == [] and @sections != []} id="settings-sections" class="flex flex-col gap-6">
        <.section_grid :if={@site_sections != []} sections={@site_sections} />
        <%!-- A module's settings page arrives with the module: kept apart, so
             the site's own sections stay where they were as modules are added. --%>
        <section
          :if={@module_sections != []}
          id="settings-module-sections"
          class="flex flex-col gap-3"
        >
          <h2
            :if={@site_sections != []}
            class="text-sm font-semibold uppercase tracking-wider text-base-content/50"
          >
            {gettext("Modules")}
          </h2>
          <.section_grid sections={@module_sections} />
        </section>
      </div>
    </div>
    """
  end

  attr :sections, :list, required: true

  defp section_grid(assigns) do
    ~H"""
    <div class="grid gap-4 sm:grid-cols-2 xl:grid-cols-3">
      <div
        :for={section <- @sections}
        id={"settings-section-#{section.id}"}
        class="card bg-base-100 border border-base-300 shadow-sm hover:shadow-md transition-shadow"
      >
        <div class="card-body gap-3 p-4">
          <.link navigate={Routes.path(section.path)} class="group flex items-start gap-3">
            <span class="rounded-field bg-primary/10 p-2 shrink-0">
              <.icon name={section.icon} class="w-5 h-5 text-primary" />
            </span>
            <span class="min-w-0">
              <span class="block font-semibold group-hover:text-primary">{section.label}</span>
              <span
                :if={section.description}
                class="block text-sm text-base-content/60 line-clamp-2"
              >
                {section.description}
              </span>
            </span>
          </.link>
          <div :if={section.groups != []} class="flex flex-wrap gap-1.5">
            <.link
              :for={group <- section.groups}
              navigate={Routes.path(group.path)}
              class="badge badge-ghost badge-sm hover:bg-base-300"
            >
              {group.label}
            </.link>
          </div>
        </div>
      </div>
    </div>
    """
  end
end
