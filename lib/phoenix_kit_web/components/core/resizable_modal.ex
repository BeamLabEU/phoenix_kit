defmodule PhoenixKitWeb.Components.Core.ResizableModal do
  @moduledoc """
  `<.modal>` with a box the person can resize: drag any edge or corner to
  make the dialog wider, narrower, taller or shorter.

  It is the same `<dialog>` as `PhoenixKitWeb.Components.Core.Modal.modal/1`
  — the `PkDialog` hook, Escape, the backdrop, `close_guard`, `keep_in_dom`
  and the three slots all behave as they do there. What it adds:

    * eight grips around the box (four edges, four corners), driven by the
      `PkResizable` hook. The dialog stays centred, so a drag moves both
      opposite edges: the edge under the pointer follows the pointer.
    * the size is kept in the browser (`localStorage`, one entry per dialog
      `id`), so the dialog opens next time the way the person left it. A
      double click on a grip forgets it and returns the initial size.
    * the box never gets smaller than `min_width` × `min_height` and never
      larger than the viewport less a small margin; a window made smaller
      afterwards shrinks the box with it.
    * below the `sm` breakpoint there is nothing to resize: the grips are
      hidden, a kept size is not applied and — with `fullscreen_on_mobile`
      (the default) — the box fills the screen.
    * the box-level options the `PkResizable` hook reads (`min_viewport`,
      `portrait_top`, `important`, `swallow_drag_click`, and the grips'
      `grip_breakpoint`) are attributes of this component — global rest
      attributes land on the `<dialog>`, not on the resizable box.

  The content area scrolls inside the box; `height` is the box's initial
  height (`nil`, the default, lets the content decide, up to the viewport).

  ## Example

      <.resizable_modal id="compose" show={@compose?} on_close="close_compose" max_width="3xl">
        <:title>New message</:title>
        …
        <:actions>
          <button class="btn btn-primary" phx-click="send">Send</button>
        </:actions>
      </.resizable_modal>

  An explicit `id` is required: it names the kept size.
  """

  use Phoenix.Component

  import PhoenixKitWeb.Components.Core.Modal, only: [close_ask: 1, max_width_class: 1]

  @doc """
  Renders a modal dialog whose box can be resized by its edges and corners.

  See the module documentation; every attribute it shares with `<.modal>`
  means the same here.
  """
  attr :id, :string, required: true, doc: "Page-unique; also the name the size is kept under."
  attr :show, :boolean, required: true
  attr :on_close, :string, required: true, doc: "An event name (commands are `<.modal>`'s only)."

  attr :max_width, :string,
    default: "2xl",
    values: ~w(sm md lg xl 2xl 3xl 4xl 5xl 6xl 7xl full),
    doc: "The initial width, as `<.modal>`'s `max_width`. A resize replaces it."

  attr :height, :string,
    default: nil,
    doc:
      "The initial height of the box, any CSS length (`\"70vh\"`, `\"600px\"`). `nil` lets the content decide."

  attr :min_width, :integer, default: 320, doc: "Pixels the box cannot be dragged below."
  attr :min_height, :integer, default: 240, doc: "Pixels the box cannot be dragged below."

  attr :min_viewport, :string,
    default: nil,
    doc:
      "Viewport at or above which resizing starts, px or rem as a media query (`640`, `64rem`) — " <>
        "rendered on the box as `data-min-viewport`, where the `PkResizable` hook reads it. `nil` keeps the `sm` default."

  attr :portrait_top, :boolean,
    default: false,
    doc:
      "In a portrait window the box hangs from its top: no n grip, the top corners take the width only — " <>
        "rendered on the box as `data-portrait` (`top`) and passed to the grips."

  attr :important, :boolean,
    default: false,
    doc:
      "A size the person chose wins over `!important` classes on the box — rendered on the box as `data-important`."

  attr :swallow_drag_click, :boolean,
    default: false,
    doc:
      "The click right after a drag reaches nobody (a grip never eats it) — rendered on the box as `data-swallow-drag-click`."

  attr :grip_breakpoint, :string,
    default: "sm",
    values: ~w(sm lg),
    doc: "Below it the grips are hidden; match `min_viewport` (`64rem` pairs with `lg`)."

  attr :fullscreen_on_mobile, :boolean,
    default: true,
    doc: "Below `sm` the box fills the screen (no margin, no rounded corners)."

  attr :class, :string, default: ""
  attr :actions_class, :string, default: nil
  attr :closeable, :boolean, default: true

  attr :close_guard, :atom,
    default: :confirm,
    values: [nil, :confirm, :ask, :input],
    doc: "As on `<.modal>`: what Esc and the backdrop do while the dialog holds unsaved input."

  attr :unsaved, :boolean,
    default: false,
    doc: "As on `<.modal>`: the server's word that this dialog holds unsaved data."

  attr :keep_in_dom, :boolean, default: false
  attr :rest, :global

  slot :title
  slot :inner_block, required: true
  slot :actions

  def resizable_modal(assigns) do
    ~H"""
    <%= if @show or @keep_in_dom do %>
      <%!-- No `open` attribute, for the reason `<.modal>` gives: the hook
           opens the dialog with showModal(). --%>
      <dialog
        id={@id}
        class="modal"
        phx-hook="PkDialog"
        data-show={to_string(@show)}
        data-close-event={@on_close}
        data-closeable={to_string(@closeable)}
        data-close-guard={@close_guard}
        data-unsaved={@unsaved && "true"}
        role="dialog"
        aria-modal="true"
        aria-labelledby={"#{@id}-title"}
        {@rest}
      >
        <%!-- The server renders at most a custom property here: `height`, as
             `--pk-resizable-h`, which a class below applies from `sm` up. The
             inline `width`/`height` the hook puts on the box for a size the
             person chose are its own: a patch strips them and `updated()`
             puts them back (as `PkDialog` does for `open`), and letting go
             of them (a double click, a narrow window) leaves the server's
             height as it was. `overflow-hidden`: the content area scrolls,
             the box does not, so the grips stay on its edges. --%>
        <div
          id={"#{@id}-box"}
          phx-hook="PkResizable"
          data-size-key={@id}
          data-min-width={@min_width}
          data-min-height={@min_height}
          data-min-viewport={@min_viewport}
          data-portrait={@portrait_top && "top"}
          data-important={@important}
          data-swallow-drag-click={@swallow_drag_click}
          class={[
            "modal-box relative flex flex-col overflow-hidden",
            @fullscreen_on_mobile &&
              "max-sm:w-full max-sm:max-w-none max-sm:h-full max-sm:max-h-none max-sm:rounded-none",
            max_width_class(@max_width),
            @height && @fullscreen_on_mobile && "sm:h-[var(--pk-resizable-h)]",
            @height && !@fullscreen_on_mobile && "h-[var(--pk-resizable-h)]",
            @class
          ]}
          style={@height && "--pk-resizable-h: #{@height}"}
        >
          <h3
            :if={@title != []}
            id={"#{@id}-title"}
            class="font-bold text-lg mb-4 flex items-center gap-2 flex-shrink-0"
          >
            {render_slot(@title)}
          </h3>

          <div class="flex-1 min-h-0 overflow-y-auto overscroll-contain p-1 -m-1">
            {render_slot(@inner_block)}
          </div>

          <div
            :if={@actions != []}
            class={["modal-action flex-shrink-0 mt-4", @actions_class]}
          >
            {render_slot(@actions)}
          </div>

          <.resize_grips breakpoint={@grip_breakpoint} portrait_top_anchored={@portrait_top} />
        </div>
      </dialog>
      <.close_ask :if={@close_guard == :ask} id={@id} />
    <% end %>
    """
  end

  @doc """
  The eight grips the `PkResizable` hook drags, for a box that carries the
  hook: thin strips on the edges, small squares on the corners (above the
  strips). The box must be positioned and clip its own overflow.
  """
  attr :breakpoint, :string,
    default: "sm",
    values: ~w(sm lg),
    doc: "Hidden below it; match the box's `data-min-viewport`."

  attr :class, :string, default: "z-10", doc: "Where they stack among the box's content."

  attr :portrait_top_anchored, :boolean,
    default: false,
    doc:
      "In a portrait window the box hangs from its top: no n grip, and the top corners " <>
        "take the width only. Pair with `data-portrait=\"top\"`."

  def resize_grips(assigns) do
    ~H"""
    <div
      :for={{dir, place} <- grips()}
      data-pk-resize={dir}
      aria-hidden="true"
      class={[
        "absolute touch-none select-none",
        @class,
        grip_display(@breakpoint, @portrait_top_anchored and dir == "n"),
        place,
        (@portrait_top_anchored and dir in ["ne", "nw"]) && "portrait:cursor-ew-resize"
      ]}
    >
    </div>
    """
  end

  # Whole class names, so the host's Tailwind build finds them.
  defp grip_display("sm", false), do: "hidden sm:block"
  defp grip_display("sm", true), do: "hidden sm:landscape:block"
  defp grip_display("lg", false), do: "hidden lg:block"
  defp grip_display("lg", true), do: "hidden lg:landscape:block"

  defp grips do
    [
      {"n", "top-0 inset-x-2 h-1.5 cursor-ns-resize"},
      {"s", "bottom-0 inset-x-2 h-1.5 cursor-ns-resize"},
      {"w", "left-0 inset-y-2 w-1.5 cursor-ew-resize"},
      {"e", "right-0 inset-y-2 w-1.5 cursor-ew-resize"},
      {"nw", "top-0 left-0 size-3 cursor-nwse-resize"},
      {"se", "bottom-0 right-0 size-3 cursor-nwse-resize"},
      {"ne", "top-0 right-0 size-3 cursor-nesw-resize"},
      {"sw", "bottom-0 left-0 size-3 cursor-nesw-resize"}
    ]
  end
end
