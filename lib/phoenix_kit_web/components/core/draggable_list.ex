defmodule PhoenixKitWeb.Components.Core.DraggableList do
  @moduledoc """
  A reusable drag-and-drop sortable component supporting both grid and list layouts.

  Uses SortableJS (loaded on demand from the host's own vendored copy) to enable drag-and-drop reordering of items.
  The component sends a LiveView event when items are reordered.

  ## Design Philosophy

  This component provides minimal opinionated styling - it handles drag-drop behavior
  while you control the appearance through classes and slot content.

  ## Usage - Grid Layout (default)

  Perfect for image galleries, card grids, etc:

      <.draggable_list
        id="post-images"
        items={@images}
        on_reorder="reorder_images"
        cols={4}
      >
        <:item :let={img}>
          <img src={img.url} class="w-full aspect-square object-cover rounded" />
        </:item>
        <:add_button>
          <button phx-click="add_image" class="btn">Add</button>
        </:add_button>
      </.draggable_list>

  ## Usage - List Layout

  Perfect for column selectors, ordered lists, etc:

      <.draggable_list
        id="table-columns"
        items={@columns}
        on_reorder="reorder_columns"
        layout={:list}
        item_class="flex items-center p-3 bg-base-100 border rounded-lg hover:bg-base-200"
      >
        <:item :let={col}>
          <div class="mr-3 text-base-content/40">
            <.icon name="hero-bars-3" class="w-5 h-5" />
          </div>
          <span class="flex-1 font-medium">{col.label}</span>
          <button phx-click="remove_column" phx-value-id={col.id} class="btn btn-ghost btn-xs">
            <.icon name="hero-x-mark" class="w-4 h-4" />
          </button>
        </:item>
      </.draggable_list>

  ## Event Handler

  The `on_reorder` event receives `%{"ordered_ids" => [id1, id2, ...]}` with the new order:

      def handle_event("reorder_items", %{"ordered_ids" => ordered_ids}, socket) do
        # ordered_ids is a list of item IDs in the new order
        {:noreply, socket}
      end

  ## Inside a LiveComponent

  The `on_reorder` event is pushed by the `SortableGrid` JS hook. By default the
  hook uses `pushEvent`, which delivers the event to the host **LiveView**. When
  `<.draggable_list>` is rendered inside a **LiveComponent** that handles the
  event itself, pass `target` — a CSS selector for the component's root element
  — so the hook routes via `pushEventTo` and the event reaches the component:

      <.draggable_list id="my-gallery-grid" items={@items}
        on_reorder="reorder_images" target={"#\#{@id}"}>

  Without `target`, a LiveComponent's `handle_event("reorder_…")` never fires and
  the event lands on the host LiveView instead.

  ## A handle, scope and group

  With `sortable_handle=".pk-drag-handle"` only the handle starts a drag;
  `<.drag_handle />` renders one. `scope` (a map, sent back with the drop as
  `data-sortable-scope-*` — a key `:group_uuid` arrives as `"groupUuid"`) and
  `group` (a SortableJS group: lists sharing one let items move between them)
  work as on `<.table_default>` and `<.sortable_tbody>`:

      <.draggable_list
        :for={group <- @groups}
        id={"group-\#{group.uuid}-items"}
        items={group.items}
        on_reorder="reorder_items"
        layout={:list}
        sortable_handle=".pk-drag-handle"
        scope={%{group_uuid: group.uuid}}
        group="attribute-values"
      >
        <:item :let={item}>
          <.drag_handle />
          <span>{item.name}</span>
        </:item>
        <:empty>{gettext("No values yet.")}</:empty>
      </.draggable_list>

  `:empty` renders when `items` is empty, inside the container as a
  `.sortable-ignore` block, so the hook never counts it as an item and a
  grouped list that is empty still takes a drop. Without it an
  empty list renders the (empty) container, as before. Other attributes
  (`data-*`, `aria-*`, `role`) pass through to the container.
  """
  use Phoenix.Component

  alias PhoenixKitWeb.Components.Core.Sortable

  attr :id, :string, required: true, doc: "Unique ID for the container"
  attr :items, :list, required: true, doc: "List of items to display"

  attr :item_id, :any,
    default: nil,
    doc: "Function to extract ID from item, defaults to &(&1.id)"

  attr :on_reorder, :string, required: true, doc: "Event name to send on reorder"
  attr :layout, :atom, default: :grid, values: [:grid, :list], doc: "Layout mode"

  attr :cols, :any,
    default: 4,
    doc:
      "Grid columns (only for layout={:grid}). Either an integer 1..6 (mapped to a static `grid-cols-N`), or a string of Tailwind grid-column classes used verbatim — e.g. `\"grid-cols-4 lg:grid-cols-6 2xl:grid-cols-8\"` — for a responsive grid. The string form must be a literal in a Tailwind-scanned source so the classes are compiled. Any other value (out-of-range integer, atom, etc.) falls back to `grid-cols-4`."

  attr :gap, :string, default: "gap-2", doc: "Gap between items (Tailwind class)"
  attr :class, :string, default: "", doc: "Additional CSS classes for the container"
  attr :item_class, :string, default: "", doc: "Additional CSS classes for each item wrapper"
  attr :hide_source, :boolean, default: false, doc: "Hide source element on drag start"

  attr :sortable_handle, :string,
    default: nil,
    doc:
      "Optional CSS selector (e.g. `\".pk-drag-handle\"`) that restricts drag initiation to elements matching the selector inside each item. When set, the item wrapper no longer carries the `cursor-grab` styling — the caller is responsible for rendering the handle. Mirrors the workspace's `<.table_default>` `:on_reorder` + `.pk-drag-handle` convention."

  attr :target, :string,
    default: nil,
    doc:
      "Optional CSS selector for the LiveComponent root that should receive the `on_reorder` event (e.g. `\"#my-gallery\"`). When set, the `SortableGrid` hook uses `pushEventTo` instead of `pushEvent`. Required when `<.draggable_list>` is rendered inside a LiveComponent that handles the reorder event itself."

  attr :draggable, :boolean,
    default: true,
    doc:
      "When false, the container renders without the SortableGrid hook and items skip the grab-cursor styling — useful when the list is too short to reorder (length <= 1). `data-id` is still emitted on each item so click-to-select handlers and test selectors work in both modes."

  attr :scope, :map,
    default: %{},
    doc:
      "Values sent back with the drop, as `data-sortable-scope-*` attributes on the container (keys dasherized; they reach the handler camelCased)."

  attr :group, :string,
    default: nil,
    doc: "SortableJS group name: lists sharing one let items move between them."

  attr :rest, :global, doc: "Other attributes for the container (`data-*`, `aria-*`, `role`)."

  slot :item, required: true, doc: "Slot to render each item, receives the item as let"
  slot :add_button, doc: "Optional slot for add button at end of container"

  slot :empty,
    doc:
      "Rendered when `items` is empty, inside the container but ignored by the drag hook. Without it an empty list renders the empty container."

  def draggable_list(assigns) do
    item_id_fn = assigns[:item_id] || fn item -> item.id end
    layout = assigns[:layout] || :grid
    cols_class = if layout == :grid, do: cols_to_class(assigns[:cols] || 4), else: nil

    container_class =
      case layout do
        :grid -> ["grid", cols_class, assigns[:gap], assigns[:class]]
        :list -> ["flex flex-col", assigns[:gap], assigns[:class]]
      end

    assigns =
      assign(assigns,
        item_id_fn: item_id_fn,
        container_class: container_class,
        scope_attrs:
          if(assigns[:draggable] != false,
            do: Sortable.scope_attrs(assigns[:scope] || %{}),
            else: []
          )
      )

    ~H"""
    <div
      id={@id}
      data-sortable={if @draggable, do: "true"}
      data-sortable-event={if @draggable, do: @on_reorder}
      data-sortable-target={if @draggable, do: @target}
      data-sortable-items={if @draggable, do: ".sortable-item"}
      data-sortable-hide-source={if @draggable, do: to_string(@hide_source)}
      data-sortable-handle={if @draggable, do: @sortable_handle}
      data-sortable-group={if @draggable, do: @group}
      phx-hook={if @draggable, do: "SortableGrid"}
      class={@container_class}
      {@scope_attrs}
      {@rest}
    >
      <%= for item <- @items do %>
        <div
          class={[
            @draggable && "sortable-item",
            @draggable && is_nil(@sortable_handle) && "cursor-grab active:cursor-grabbing",
            @item_class
          ]}
          data-id={@item_id_fn.(item)}
        >
          {render_slot(@item, item)}
        </div>
      <% end %>

      <%!-- Inside the container, so a grouped list that is empty still
           takes a drop; `.sortable-ignore` keeps it out of the items. --%>
      <div :if={@items == [] and @empty != []} class="sortable-ignore col-span-full">
        {render_slot(@empty)}
      </div>

      <%= if @add_button != [] do %>
        <div class="sortable-ignore">
          {render_slot(@add_button)}
        </div>
      <% end %>
    </div>
    """
  end

  # Map column count to Tailwind class (must be static for Tailwind to recognize).
  # A string is taken verbatim so consumers can pass responsive grid-column
  # classes (e.g. "grid-cols-4 lg:grid-cols-6 3xl:grid-cols-8").
  defp cols_to_class(cols) when is_binary(cols), do: cols
  defp cols_to_class(1), do: "grid-cols-1"
  defp cols_to_class(2), do: "grid-cols-2"
  defp cols_to_class(3), do: "grid-cols-3"
  defp cols_to_class(4), do: "grid-cols-4"
  defp cols_to_class(5), do: "grid-cols-5"
  defp cols_to_class(6), do: "grid-cols-6"
  defp cols_to_class(_), do: "grid-cols-4"
end
