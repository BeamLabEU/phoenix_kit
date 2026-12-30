defmodule PhoenixKitWeb.Components.Core.Pagination do
  @moduledoc """
  Pagination components for list views in PhoenixKit.

  Provides pagination controls and information display following daisyUI design patterns.

  Two flavours:

    * Page-numbered (`<.pagination>`, `<.pagination_controls>`,
      `<.pagination_info>`) — URL-param driven, suits standalone admin
      pages with deep-linkable state. `<.page_size_selector>` sits next to
      either and lets the viewer pick the rows per page.
      `<.pagination_bar>` is the three together, the footer every admin list
      uses, with the size remembered per person (`PhoenixKitWeb.PageSize`).

    * Cursor (`<.cursor_pager>`) — Previous/Next (or Newer/Older) and
      nothing else, for keyset paging that knows only whether another
      page exists, not how many there are.

    * Load-more (`<.load_more>`) — click-driven LV event that grows
      the loaded set in place. Suits embeddable LVs (no URL routing),
      lists with DnD reorder (rows append, don't replace), and lists
      with client-side bulk-select (selection persists across loads
      because rows stay in the DOM).
  """

  use Phoenix.Component
  use Gettext, backend: PhoenixKitWeb.Gettext

  import PhoenixKitWeb.Components.Core.Icon, only: [icon: 1]

  @doc """
  Displays pagination controls with page numbers and navigation buttons.

  Two modes. With `build_url` every page is a patch link (URL-driven pages).
  With `on_page` every page is a button that sends that LiveView event with
  `phx-value-page` (embeddable views with no URL of their own; `target` is its
  `phx-target`, a LiveComponent's `@myself`). `build_url` is required unless
  `on_page` is set: with neither, rendering raises an `ArgumentError`.

  With `ends` the first and the last page are always one press away: the
  buttons run `1 … 6 7 8 … 51` (the current page and its neighbours between
  the two ends, a gap where pages are left out), and the Prev/Next labels
  shrink to their arrows on a phone, so the row fits a 390 px screen. Without
  it the buttons are the current page and two on either side.

  ## Attributes
  - `page` - Current page number (required)
  - `total_pages` - Total number of pages (required)
  - `build_url` - Function that takes page number and returns URL (links mode)
  - `on_page` - Event name; set it for buttons instead of links (events mode)
  - `target` - `phx-target` of the events (events mode)
  - `ends` - Always offer the first and the last page (default `false`)
  - `class` - Additional CSS classes

  ## Examples

      <.pagination_controls
        page={@page}
        total_pages={@total_pages}
        build_url={&build_page_url(&1, assigns)}
      />

      <.pagination_controls
        page={@page}
        total_pages={@total_pages}
        on_page="set_page"
        target={@myself}
        ends
      />
  """
  attr :page, :integer, required: true
  attr :total_pages, :integer, required: true
  attr :build_url, :any, default: nil
  attr :on_page, :string, default: nil
  attr :target, :any, default: nil
  attr :ends, :boolean, default: false
  attr :class, :string, default: ""

  # `ends`: page 1 and the last page always shown, the arrows' words only
  # from `sm` up. Links or event buttons, as in the clauses below.
  def pagination_controls(%{ends: true, on_page: nil, build_url: nil}) do
    raise ArgumentError,
          "pagination_controls needs either build_url (links) or on_page (events)"
  end

  def pagination_controls(%{ends: true} = assigns) do
    assigns = assign(assigns, :entries, page_entries(assigns.page, assigns.total_pages, true))

    ~H"""
    <div :if={@total_pages > 1} class={["join", @class]}>
      <.page_button
        :if={@page > 1}
        page={@page - 1}
        build_url={@build_url}
        on_page={@on_page}
        target={@target}
        aria-label={gettext("Prev")}
      >
        « <span class="hidden sm:inline">{gettext("Prev")}</span>
      </.page_button>
      <%= for entry <- @entries do %>
        <span :if={entry == :gap} class="join-item btn btn-sm btn-disabled px-2" aria-hidden="true">
          …
        </span>
        <.page_button
          :if={entry != :gap}
          page={entry}
          build_url={@build_url}
          on_page={@on_page}
          target={@target}
          active={entry == @page}
        >
          {entry}
        </.page_button>
      <% end %>
      <.page_button
        :if={@page < @total_pages}
        page={@page + 1}
        build_url={@build_url}
        on_page={@on_page}
        target={@target}
        aria-label={gettext("Next")}
      >
        <span class="hidden sm:inline">{gettext("Next")}</span> »
      </.page_button>
    </div>
    """
  end

  def pagination_controls(%{on_page: on_page} = assigns) when is_binary(on_page) do
    ~H"""
    <div :if={@total_pages > 1} class={["join", @class]}>
      <button
        :if={@page > 1}
        type="button"
        phx-click={@on_page}
        phx-value-page={@page - 1}
        phx-target={@target}
        class="join-item btn btn-sm"
      >
        « {gettext("Prev")}
      </button>

      <button
        :for={page_num <- pagination_range(@page, @total_pages)}
        type="button"
        phx-click={@on_page}
        phx-value-page={page_num}
        phx-target={@target}
        class={["join-item btn btn-sm", page_num == @page && "btn-active"]}
      >
        {page_num}
      </button>

      <button
        :if={@page < @total_pages}
        type="button"
        phx-click={@on_page}
        phx-value-page={@page + 1}
        phx-target={@target}
        class="join-item btn btn-sm"
      >
        {gettext("Next")} »
      </button>
    </div>
    """
  end

  def pagination_controls(%{build_url: nil}) do
    raise ArgumentError,
          "pagination_controls needs either build_url (links) or on_page (events)"
  end

  def pagination_controls(assigns) do
    ~H"""
    <div :if={@total_pages > 1} class={["join", @class]}>
      <%= if @page > 1 do %>
        <.link patch={@build_url.(@page - 1)} class="join-item btn btn-sm">
          « {gettext("Prev")}
        </.link>
      <% end %>

      <%= for page_num <- pagination_range(@page, @total_pages) do %>
        <.link
          patch={@build_url.(page_num)}
          class={["join-item btn btn-sm", page_num == @page && "btn-active"]}
        >
          {page_num}
        </.link>
      <% end %>

      <%= if @page < @total_pages do %>
        <.link patch={@build_url.(@page + 1)} class="join-item btn btn-sm">
          {gettext("Next")} »
        </.link>
      <% end %>
    </div>
    """
  end

  # One page button of the `ends` clause: an event button or a patch link.
  attr :page, :integer, required: true
  attr :build_url, :any, required: true
  attr :on_page, :string, required: true
  attr :target, :any, required: true
  attr :active, :boolean, default: false
  attr :rest, :global
  slot :inner_block, required: true

  defp page_button(%{on_page: on_page} = assigns) when is_binary(on_page) do
    ~H"""
    <button
      type="button"
      phx-click={@on_page}
      phx-value-page={@page}
      phx-target={@target}
      class={["join-item btn btn-sm", @active && "btn-active"]}
      aria-current={@active && "page"}
      {@rest}
    >
      {render_slot(@inner_block)}
    </button>
    """
  end

  defp page_button(assigns) do
    ~H"""
    <.link
      patch={@build_url.(@page)}
      class={["join-item btn btn-sm", @active && "btn-active"]}
      aria-current={@active && "page"}
      {@rest}
    >
      {render_slot(@inner_block)}
    </.link>
    """
  end

  @doc """
  Displays pagination information showing result range.

  ## Attributes
  - `page` - Current page number (required)
  - `per_page` - Items per page (required)
  - `total_count` - Total number of items (required)
  - `class` - Additional CSS classes

  ## Examples

      <.pagination_info
        page={@page}
        per_page={@per_page}
        total_count={@total_count}
      />

      # Renders: "Showing 1 to 25 of 100 results"
      # Single-page result drops the redundant " of N" — e.g. with
      # total_count=4 and per_page=25: "Showing 1 to 4 results".

  Every string is translated. `noun_plural` names what is being counted
  (default `gettext("results")`); pass an already-translated word so the
  line reads "… of 40 sessions" in the viewer's language:

      <.pagination_info
        page={@page}
        per_page={@per_page}
        total_count={@total_count}
        noun_plural={gettext("sessions")}
      />
  """
  attr :page, :integer, required: true
  attr :per_page, :integer, required: true
  attr :total_count, :integer, required: true
  attr :noun_plural, :string, default: nil
  attr :class, :string, default: ""

  def pagination_info(assigns) do
    # Resolved at render time so the default follows the viewer's locale,
    # not the locale the module happened to compile under.
    assigns = assign(assigns, :noun_plural, assigns.noun_plural || gettext("results"))

    ~H"""
    <div class={["text-sm text-base-content/70", @class]}>
      <%= cond do %>
        <% @total_count == 0 -> %>
          {gettext("No %{noun}", noun: @noun_plural)}
        <% @total_count > @per_page -> %>
          {gettext("Showing %{from} to %{to} of %{total} %{noun}",
            from: (@page - 1) * @per_page + 1,
            to: min(@page * @per_page, @total_count),
            total: @total_count,
            noun: @noun_plural
          )}
        <% true -> %>
          {gettext("Showing %{from} to %{to} %{noun}",
            from: (@page - 1) * @per_page + 1,
            to: min(@page * @per_page, @total_count),
            noun: @noun_plural
          )}
      <% end %>
    </div>
    """
  end

  @doc """
  Renders complete pagination controls with automatic URL building.

  Simpler alternative to pagination_controls that handles URL building internally.
  Preserves all query parameters while changing page number.

  ## Attributes
  - `current_page` - Current active page number (required)
  - `total_pages` - Total number of pages available (required)
  - `base_path` - Base URL path without query params (required)
  - `params` - Map of query parameters to preserve (default: %{})

  ## Examples

      <.pagination
        current_page={@page}
        total_pages={@total_pages}
        base_path="/admin/emails"
        params={%{"search" => @filters.search, "status" => @filters.status}}
      />

      <%!-- Minimal usage --%>
      <.pagination
        current_page={1}
        total_pages={10}
        base_path="/admin/logs"
      />
  """
  attr :current_page, :integer, required: true
  attr :total_pages, :integer, required: true
  attr :base_path, :string, required: true
  attr :params, :map, default: %{}

  def pagination(assigns) do
    ~H"""
    <%= if @total_pages > 1 do %>
      <div class="flex justify-center p-4 border-t border-base-300">
        <div class="join">
          <%!-- Previous button --%>
          <%= if @current_page > 1 do %>
            <.link
              patch={build_page_url(@base_path, @params, @current_page - 1)}
              class="join-item btn btn-sm"
            >
              « {gettext("Prev")}
            </.link>
          <% end %>
          <%!-- Page numbers (show current ± 2 pages) --%>
          <%= for page_num <- pagination_range(@current_page, @total_pages) do %>
            <.link
              patch={build_page_url(@base_path, @params, page_num)}
              class={[
                "join-item btn btn-sm",
                page_num == @current_page && "btn-active"
              ]}
            >
              {page_num}
            </.link>
          <% end %>
          <%!-- Next button --%>
          <%= if @current_page < @total_pages do %>
            <.link
              patch={build_page_url(@base_path, @params, @current_page + 1)}
              class="join-item btn btn-sm"
            >
              {gettext("Next")} »
            </.link>
          <% end %>
        </div>
      </div>
    <% end %>
    """
  end

  @doc """
  The footer of an admin list, the same on every list: how many rows are
  shown on the left, the page buttons in the middle, and the rows-per-page
  selector with Auto on the right. Stacked on a narrow screen. Renders
  nothing for an empty list.

  The selector sends `change_per_page`; hand it to
  `PhoenixKitWeb.PageSize.handle_change/2`, which remembers the size for
  the person across every list.

  ## Attributes
  - `id` - DOM id of the bar; the selector gets `id <> "-per-page"` (required)
  - `page`, `total_pages`, `total_count`, `per_page` - the list's state (required)
  - `build_url` - page number -> URL, as for `<.pagination_controls>` (required)
  - `table_id` - DOM id of the table, which Auto measures (required)
  - `auto` - whether Auto is on (`@auto_fit` from `PageSize.url_params/0`)
  - `noun_plural` - what is counted, already translated ("users")

  A view with no URL of its own (a LiveComponent) pages with events instead:
  `on_page` and `target` as for `<.pagination_controls>`, in place of
  `build_url`; the selector's `change_per_page` then goes to `target` too.
  `ends`, `options`, `fit`, `fit_key` and `size_label` pass through to the controls and
  the selector (see them); `fit` `:grid` makes `table_id` name a CSS grid
  (or a table body: one column of rows).

  ## Example

      <.pagination_bar
        id="users-pagination"
        page={@page}
        total_pages={@total_pages}
        total_count={@total_count}
        per_page={@per_page}
        auto={@auto_fit}
        table_id="users-table"
        noun_plural={gettext("users")}
        build_url={&url_state_path(assigns, page: &1)}
      />
  """
  attr :id, :string, required: true
  attr :page, :integer, required: true
  attr :total_pages, :integer, required: true
  attr :total_count, :integer, required: true
  attr :per_page, :integer, required: true
  attr :build_url, :any, default: nil
  attr :on_page, :string, default: nil
  attr :target, :any, default: nil
  attr :ends, :boolean, default: false
  attr :options, :list, default: nil
  attr :fit, :atom, values: [:rows, :grid], default: :rows
  attr :size_label, :string, default: nil
  attr :fit_key, :string, default: nil
  attr :table_id, :string, required: true
  attr :auto, :boolean, default: false
  attr :noun_plural, :string, default: nil
  attr :class, :string, default: ""

  def pagination_bar(assigns) do
    assigns = assign(assigns, :options, assigns.options || PhoenixKitWeb.PageSize.sizes())

    ~H"""
    <div
      :if={@total_count > 0}
      id={@id}
      class={["flex flex-col sm:flex-row items-center gap-4 py-4", @class]}
    >
      <.pagination_info
        page={@page}
        per_page={@per_page}
        total_count={@total_count}
        noun_plural={@noun_plural}
        class="sm:flex-1"
      />
      <.pagination_controls
        page={@page}
        total_pages={@total_pages}
        build_url={@build_url}
        on_page={@on_page}
        target={@target}
        ends={@ends}
      />
      <div class="sm:flex-1 flex sm:justify-end">
        <.page_size_selector
          id={@id <> "-per-page"}
          value={@per_page}
          options={@options}
          auto_fit
          auto={@auto}
          table_id={@table_id}
          target={@target}
          fit={@fit}
          fit_key={@fit_key}
          label={@size_label}
        />
      </div>
    </div>
    """
  end

  @doc """
  Rows-per-page selector, a sibling of `<.pagination>`.

  A daisyUI `<select>` wrapped in its own `<form phx-change>`, so a change
  reaches the LiveView as `%{"per_page" => "25"}` under the event named in
  `on_change`. The LiveView is expected to push the value into the URL and
  reset the page to 1 — with `PhoenixKitWeb.Live.UrlState` that is one
  `push_url_state(socket, per_page: n)`, which does both.

  ## Attributes

  - `value` — the current page size (required)
  - `options` — selectable sizes (default `[10, 25, 50, 100]`). A `value`
    outside the list is appended so the select never shows a blank.
  - `on_change` — LV event name (default `"change_per_page"`)
  - `class` — additional classes on the wrapper
  - `id` — DOM id of the `<select>`; the wrapping form gets `id <> "-form"`
    (default `"pk-page-size-" <> on_change` — pass one when a page renders two
    selectors with the same event)
  - `auto_fit` — adds an "Auto" option backed by the `PageSizeAutoFit` JS
    hook, which measures how many rows of `table_id` fit the viewport and
    pushes `on_change` with `%{"per_page" => n, "auto" => "1"}`, `n` being
    the largest option that fits (default `false`)
  - `auto` — whether Auto is currently selected (default `false`)
  - `table_id` — DOM id of the table the hook measures; required when `auto_fit`
  - `fit` — what Auto measures: `:rows` (default) the rows of a table, as
    above; `:grid` a CSS grid of tiles named by `table_id`: its columns times
    the rows of tiles its scroll area shows, pushed as is (not snapped to an
    option), so a page ends on a full row. The LiveView clamps that number.
  - `fit_key` — with `fit: :grid`, Auto measures again when this changes:
    name in it whatever above or around the grid changes the room it has,
    such as the folder shown. It also measures on a window resize, when the
    grid's scroll area changes width, when the footer below grows (a
    `pagination_bar`'s page buttons appearing) and after a reconnect. A grid
    marked `data-fit-screen` gets a whole screen of tiles wherever it starts,
    and so does one whose top leaves no room for a single row of them
  - `target` — `phx-target` of the form (a LiveComponent's `@myself`)
  - `label` — the label's text (default "Rows per page")

  ## Example

      <.page_size_selector value={@per_page} />

      <%!-- Auto-fit pilot --%>
      <.page_size_selector
        id="users-per-page"
        value={@per_page}
        auto_fit
        auto={@auto_fit}
        table_id="users-table"
      />
  """
  attr :value, :integer, required: true
  attr :options, :list, default: [10, 25, 50, 100]
  attr :on_change, :string, default: "change_per_page"
  attr :class, :string, default: ""
  attr :id, :string, default: nil
  attr :auto_fit, :boolean, default: false
  attr :auto, :boolean, default: false
  attr :table_id, :string, default: nil
  attr :fit, :atom, values: [:rows, :grid], default: :rows
  attr :fit_key, :string, default: nil
  attr :target, :any, default: nil
  attr :label, :string, default: nil

  def page_size_selector(assigns) do
    if assigns.auto_fit and is_nil(assigns.table_id) do
      raise ArgumentError,
            "<.page_size_selector auto_fit> requires `table_id` (the PageSizeAutoFit JS hook measures that table)"
    end

    # Under Auto the value is whatever fits (a grid's columns × rows), so it
    # does not join the list: Auto is what the select shows.
    options =
      if assigns.value in assigns.options or assigns.auto,
        do: assigns.options,
        else: Enum.sort([assigns.value | assigns.options])

    assigns =
      assigns
      |> assign(:options, options)
      |> assign(:id, assigns.id || "pk-page-size-#{assigns.on_change}")
      |> assign(:label, assigns.label || gettext("Rows per page"))

    ~H"""
    <%!-- Saves at once, so it is not recovered after a reconnect: the list
         would go back to page 1, and a size taken from the address would be
         saved as the person's own. --%>
    <form
      id={"#{@id}-form"}
      phx-change={@on_change}
      phx-target={@target}
      phx-auto-recover="ignore"
      class={["flex items-center gap-2 text-sm text-base-content/70", @class]}
    >
      <label for={@id}>{@label}</label>
      <select
        id={@id}
        name="per_page"
        class="select select-sm select-bordered w-auto"
        phx-hook={@auto_fit && "PageSizeAutoFit"}
        data-auto={@auto_fit && to_string(@auto)}
        data-per-page={@value}
        data-table-id={@auto_fit && @table_id}
        data-options={@auto_fit && Enum.join(@options, ",")}
        data-event={@auto_fit && @on_change}
        data-fit={@auto_fit && @fit == :grid && "grid"}
        data-fit-key={@auto_fit && @fit == :grid && @fit_key}
      >
        <option :for={size <- @options} value={size} selected={size == @value and not @auto}>
          {size}
        </option>
        <option :if={@auto_fit} value="auto" selected={@auto}>{gettext("Auto")}</option>
      </select>
    </form>
    """
  end

  @doc """
  Previous / next paging for cursor (keyset) lists that know only whether
  another page exists, not how many pages there are.

  Each side is a patch link (`prev_path` / `next_path`) or a button sending
  an event (`on_prev` / `on_next`, with `target` for a LiveComponent). A
  side with nothing before or after it shows disabled, so the row does not
  jump. `labels={:newer_older}` reads "Newer" / "Older" for feeds newest
  first. The inner block sits between the two (a page number, "Showing the
  latest 50"). Nothing renders when there is no other page and no inner
  block.

  ## Examples

      <.cursor_pager
        has_prev={@page > 1}
        has_next={@has_more?}
        on_prev="prev_page"
        on_next="next_page"
      >
        {gettext("Page %{n}", n: @page)}
      </.cursor_pager>

      <.cursor_pager
        has_prev={@newer_cursor != nil}
        has_next={@older_cursor != nil}
        prev_path={@newer_path}
        next_path={@older_path}
        labels={:newer_older}
      />
  """
  attr :has_prev, :boolean, required: true, doc: "Whether a previous (newer) page exists."
  attr :has_next, :boolean, required: true, doc: "Whether a next (older) page exists."
  attr :prev_path, :string, default: nil, doc: "Patch path of the previous page (links mode)."
  attr :next_path, :string, default: nil, doc: "Patch path of the next page (links mode)."
  attr :on_prev, :string, default: nil, doc: "Event sent for the previous page (events mode)."
  attr :on_next, :string, default: nil, doc: "Event sent for the next page (events mode)."
  attr :target, :any, default: nil, doc: "`phx-target` of the events (a LiveComponent)."

  attr :labels, :atom,
    default: :prev_next,
    values: [:prev_next, :newer_older],
    doc: "\"Previous\" / \"Next\", or \"Newer\" / \"Older\" for newest-first feeds."

  attr :class, :any, default: nil
  slot :inner_block, doc: "Shown between the two buttons."

  def cursor_pager(assigns) do
    {prev_label, next_label} =
      case assigns.labels do
        :newer_older -> {gettext("Newer"), gettext("Older")}
        _ -> {gettext("Previous"), gettext("Next")}
      end

    assigns = assign(assigns, prev_label: prev_label, next_label: next_label)

    ~H"""
    <div
      :if={@has_prev or @has_next or @inner_block != []}
      class={["flex items-center justify-between gap-2", @class]}
    >
      <.cursor_pager_button
        enabled={@has_prev}
        path={@prev_path}
        event={@on_prev}
        target={@target}
        rel="prev"
      >
        <.icon name="hero-chevron-left" class="w-4 h-4" /> {@prev_label}
      </.cursor_pager_button>
      <span :if={@inner_block != []} class="text-sm text-base-content/60">
        {render_slot(@inner_block)}
      </span>
      <.cursor_pager_button
        enabled={@has_next}
        path={@next_path}
        event={@on_next}
        target={@target}
        rel="next"
      >
        {@next_label} <.icon name="hero-chevron-right" class="w-4 h-4" />
      </.cursor_pager_button>
    </div>
    """
  end

  attr :enabled, :boolean, required: true
  attr :path, :string, default: nil
  attr :event, :string, default: nil
  attr :target, :any, default: nil
  attr :rel, :string, required: true
  slot :inner_block, required: true

  # A side that cannot move (no page there, or neither a path nor an event
  # given) is a disabled button, so the row keeps its shape.
  defp cursor_pager_button(assigns) do
    ~H"""
    <%= cond do %>
      <% @enabled and is_binary(@path) and @path != "" -> %>
        <.link patch={@path} rel={@rel} class="btn btn-sm btn-ghost gap-1">
          {render_slot(@inner_block)}
        </.link>
      <% @enabled and is_binary(@event) and @event != "" -> %>
        <button
          type="button"
          phx-click={@event}
          phx-target={@target}
          class="btn btn-sm btn-ghost gap-1"
        >
          {render_slot(@inner_block)}
        </button>
      <% true -> %>
        <button type="button" class="btn btn-sm btn-ghost gap-1" disabled>
          {render_slot(@inner_block)}
        </button>
    <% end %>
    """
  end

  @doc """
  Load-more footer for incrementally-loaded lists.

  Renders a centered "Showing N of M %{noun}" line and a "Load more"
  button (hidden when `loaded >= total`). Clicking the button emits
  the LV event named in `on_load_more`.

  Suited for embeddable LVs where URL-param pagination isn't an
  option, lists with DnD reorder (rows append rather than navigate
  away), and lists with client-side bulk-select (selection persists
  because the DOM grows, it doesn't get replaced).

  ## Attributes

  - `loaded` — number of rows currently rendered (required)
  - `total` — total rows matching the current filter/sort (required
    unless `has_more` is given)
  - `has_more` — whether another page exists, for cursor/keyset paging
    with no count. Given, it decides whether the button shows; without a
    `total` there is no "Showing N of M" line
  - `target` — `phx-target` of the button (a LiveComponent's `@myself`);
    the infinite-scroll hook already sends to the component it sits in
  - `on_load_more` — LV event name pushed on button click
    (default `"load_more"`)
  - `noun_plural` — used in the "Showing N of M %{noun}" line, already
    translated (default: "results", translated)
  - `class` — additional classes on the outer wrapper
  - `infinite` — when `true`, the footer also auto-loads on scroll via
    the `InfiniteScroll` hook (the manual button stays as a fallback).
    Requires `id`. (default `false`)
  - `id` — DOM id, **required when `infinite`** (the JS hook needs it)
  - `cursor` — an opaque per-page marker (e.g. `"items-<offset>"`) that
    changes on each load. The `InfiniteScroll` hook re-fires only when it
    changes, so it both keeps firing while still on screen and ignores
    unrelated diffs. Only used when `infinite`. Defaults to `@loaded`
    (which already changes per page), so most callers can omit it; pass
    an explicit value only when `@loaded` is not a faithful page marker.

  ## Example

      <.load_more
        loaded={length(@projects)}
        total={@total_count}
        on_load_more="load_more"
        noun_plural={gettext("projects")}
      />

      <%!-- Auto-load on scroll + manual fallback --%>
      <.load_more
        id="items-load-more"
        loaded={length(@items)}
        total={@total}
        infinite
        cursor={"items-\#{@offset}"}
      />

      <%!-- Cursor paging with no count, inside a LiveComponent --%>
      <.load_more
        id="browse-load-more"
        loaded={length(@items)}
        has_more={not @exhausted?}
        infinite
        cursor={@next_cursor}
        target={@myself}
      />
  """
  attr :loaded, :integer, required: true

  attr :total, :integer,
    default: nil,
    doc: "Rows matching the filter. Required unless `has_more` is given."

  attr :has_more, :boolean,
    default: nil,
    doc:
      "Whether another page exists, for cursor or keyset paging that does not count. Given, it decides whether the button shows instead of `loaded < total`; without a `total` the footer shows no \"Showing N of M\" line."

  attr :target, :any,
    default: nil,
    doc:
      "`phx-target` of the button — a LiveComponent's `@myself`. The infinite-scroll hook already sends to the component it sits in."

  attr :on_load_more, :string, default: "load_more"
  attr :noun_plural, :string, default: nil
  attr :class, :string, default: ""
  attr :id, :string, default: nil
  attr :infinite, :boolean, default: false
  attr :cursor, :string, default: ""

  attr :rest, :global,
    doc: """
    Forwarded to the button, so a page with more than one load-more list can
    tell its handler which one was clicked (`phx-value-*`). Without this a
    caller has to mint a separate event name per list.
    """

  def load_more(assigns) do
    if assigns.infinite and is_nil(assigns.id) do
      raise ArgumentError,
            "<.load_more infinite> requires an `id` (the InfiniteScroll JS hook needs it)"
    end

    if is_nil(assigns.total) and is_nil(assigns.has_more) do
      raise ArgumentError, "<.load_more> needs `total` or `has_more`"
    end

    more? =
      if is_nil(assigns.has_more), do: assigns.loaded < assigns.total, else: assigns.has_more

    # Shown while another page exists, and otherwise while there is
    # anything to count: with a total, anything matching; without, rows loaded.
    visible? =
      more? or if(is_nil(assigns.total), do: assigns.loaded > 0, else: assigns.total > 0)

    # Only the infinite variant renders data-cursor; skip the work otherwise.
    assigns =
      assigns
      |> assign(:effective_cursor, if(assigns.infinite, do: resolve_cursor(assigns), else: ""))
      |> assign(:noun_plural, assigns.noun_plural || gettext("results"))
      |> assign(more?: more?, visible?: visible?)

    ~H"""
    <div
      :if={@visible?}
      id={@id}
      phx-hook={if @infinite and @more?, do: "InfiniteScroll"}
      data-load-more-event={@on_load_more}
      data-cursor={@infinite && @effective_cursor}
      class={["flex flex-col items-center gap-2 p-4", @class]}
    >
      <p :if={@total} class="text-sm text-base-content/60">
        {gettext("Showing %{loaded} of %{total} %{noun}",
          loaded: @loaded,
          total: @total,
          noun: @noun_plural
        )}
      </p>
      <button
        :if={@more?}
        type="button"
        class="btn btn-sm"
        phx-click={@on_load_more}
        phx-target={@target}
        phx-disable-with={gettext("Loading…")}
        {@rest}
      >
        {gettext("Load more")}
      </button>
    </div>
    """
  end

  # Private helper functions

  # Per-page marker the InfiniteScroll hook watches. An explicit `cursor`
  # wins; otherwise fall back to `loaded`, which already changes per page so
  # callers don't have to thread a cursor through just to drive auto-load.
  defp resolve_cursor(%{cursor: cursor}) when is_binary(cursor) and cursor != "", do: cursor
  defp resolve_cursor(%{loaded: loaded}) when is_integer(loaded), do: Integer.to_string(loaded)
  defp resolve_cursor(_), do: ""

  # Calculate visible page range (current page ± 2). Callers don't
  # necessarily clamp `current_page` themselves (e.g. a page number from a
  # stale bookmark or a crawled URL) — an unclamped huge current_page with a
  # small total_pages used to produce a DESCENDING range spanning billions
  # of integers (`a..b` picks step -1 whenever a > b), and iterating that in
  # the `:for` below allocated a component per step until the VM OOMed.
  # Clamping current_page into [1, max(total_pages, 1)] first guarantees
  # start_page <= end_page; the explicit `//1` step is a second, independent
  # guard — if start_page were ever still > end_page (e.g. total_pages is 0
  # so the clamp itself has nothing valid to land on), an explicit positive
  # step makes Elixir return an EMPTY range instead of auto-picking -1.
  defp pagination_range(current_page, total_pages) do
    total_pages = max(total_pages, 1)
    current_page = current_page |> max(1) |> min(total_pages)

    start_page = max(1, current_page - 2)
    end_page = min(total_pages, current_page + 2)
    start_page..end_page//1
  end

  # The page buttons, in order: page numbers and `:gap` where pages are left
  # out. Without `ends` exactly `pagination_range/2`. With `ends` the current
  # page and one on either side, between page 1 and the last page; a gap of a
  # single page shows that page instead of an ellipsis.
  @doc false
  def page_entries(current_page, total_pages, false),
    do: Enum.to_list(pagination_range(current_page, total_pages))

  def page_entries(current_page, total_pages, true) do
    total_pages = max(total_pages, 1)
    current_page = current_page |> max(1) |> min(total_pages)

    pages =
      [1, current_page - 1, current_page, current_page + 1, total_pages]
      |> Enum.filter(&(&1 >= 1 and &1 <= total_pages))
      |> Enum.uniq()
      |> Enum.sort()

    pages
    |> Enum.chunk_every(2, 1)
    |> Enum.flat_map(fn
      [a, b] when b - a == 2 -> [a, a + 1]
      [a, b] when b - a > 2 -> [a, :gap]
      [a | _] -> [a]
    end)
  end

  # Build URL with query parameters and page number
  defp build_page_url(base_path, params, page) do
    # Add page to params and filter out nil/empty values
    query_params =
      params
      |> Map.put("page", page)
      |> Enum.filter(fn {_k, v} -> v != nil and v != "" end)
      |> Enum.into(%{})

    # Encode query parameters
    query_string = URI.encode_query(query_params)

    # Build final URL
    if query_string == "" do
      base_path
    else
      "#{base_path}?#{query_string}"
    end
  end
end
