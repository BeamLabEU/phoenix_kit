defmodule PhoenixKitWeb.Components.Core.Modal do
  @moduledoc """
  A reusable modal dialog component with robust features.

  Features:
  - Escape key to close
  - Click backdrop to close
  - Scrollable content area for long content
  - Customizable width and height
  - Title, content, and action slots
  - Accessible with proper ARIA attributes

  ## Examples

  Basic usage:
      <.modal show={@show_modal} on_close="close_modal">
        <:title>Confirm Action</:title>
        <p>Are you sure you want to proceed?</p>
        <:actions>
          <button class="btn btn-ghost" phx-click="close_modal">Cancel</button>
          <button class="btn btn-primary" phx-click="confirm">Confirm</button>
        </:actions>
      </.modal>

  With icon in title:
      <.modal show={@show_modal} on_close="close_modal">
        <:title>
          <.icon name="hero-exclamation-triangle" class="w-5 h-5 text-warning" />
          Warning
        </:title>
        <p>This action cannot be undone.</p>
        <:actions>
          <button class="btn btn-ghost" phx-click="close_modal">Cancel</button>
          <button class="btn btn-error" phx-click="delete">Delete</button>
        </:actions>
      </.modal>

  With scrollable content:
      <.modal show={@show_modal} on_close="close_modal" max_height="60vh">
        <:title>Long Content</:title>
        <div class="space-y-2">
          <%= for item <- @items do %>
            <div class="p-2 border rounded"><%= item.name %></div>
          <% end %>
        </div>
        <:actions>
          <button class="btn btn-primary" phx-click="close_modal">Done</button>
        </:actions>
      </.modal>
  """

  use Phoenix.Component
  use Gettext, backend: PhoenixKitWeb.Gettext

  import PhoenixKitWeb.Components.Core.Icon

  alias Phoenix.LiveView.JS

  @doc """
  Renders a modal dialog.

  ## Attributes

  - `show` - Boolean to show/hide the modal (required)
  - `on_close` - Event name to send when modal should close (required)
  - `id` - Optional ID for the modal element
  - `max_width` - Maximum width class: "sm" … "7xl", "full" (default: "md")
  - `max_height` - Maximum height for content area, e.g., "60vh", "400px" (default: "70vh").
    A `vh` value is also emitted in `dvh` (the height that is actually
    visible), so on an iPhone — where `vh` is the tallest viewport, taller
    than the screen while the toolbars show — the dialog does not scroll with
    room to spare. Browsers without `dvh` keep the `vh` line.
  - `class` - Additional CSS classes for the modal box
  - `backdrop_class` - Additional CSS classes for the backdrop
  - `actions_class` - Additional CSS classes for the actions row, e.g. `"flex-wrap"`
  - `closeable` - Whether the modal can be closed via backdrop/escape (default: true)
  - `placement` - `:center` (default) or `:end` — a full-height drawer sliding in from the right edge, for forms opened over the page they belong to
  - `close_guard` - what Esc and the backdrop do once the user has typed into a submittable form inside the dialog: `:confirm` (default) refuses the first attempt and closes on a second within a few seconds; `:ask` refuses it and opens a confirmation dialog over this one ("Stay" / "Close without saving"), and counts input in any field of the dialog, not only in a submittable form; `:input` makes them no-ops on the client for as long as a field differs from its rendered default; `nil` turns the guard off
  - `unsaved` - the server's word that the dialog holds unsaved data (default: false). The `:confirm` and `:ask` guards then act without waiting for a keystroke: for a dialog whose changes are made by buttons or by a `phx-change`-only form

  A form that saves and keeps its modal open can clear the `:confirm` guard
  after a successful save with
  `push_event(socket, "pk:dialog-saved", %{id: "my-modal-id"})`. This also
  works for class-driven modals. Submission alone does not clear it: a
  validation or persistence failure still leaves unsaved input.

  ## Slots

  - `title` - Optional title slot, rendered in a header with proper styling
  - `inner_block` - Main content of the modal (required)
  - `actions` - Optional actions slot, rendered in footer with proper alignment
  """
  attr :show, :boolean, required: true

  attr :on_close, :any,
    required: true,
    doc:
      "The event pushed when the dialog closes on Escape or a backdrop click: an event name, or `Phoenix.LiveView.JS` commands, which the `PkDialog` hook runs in the browser instead of pushing anything. With commands the dialog needs an explicit `id`, its `phx-value-*` attributes are not sent anywhere, and a `JS.push/2` among them goes to the LiveView unless it names a `target`."

  attr :id, :string, default: nil
  attr :max_width, :string, default: "md", values: ~w(sm md lg xl 2xl 3xl 4xl 5xl 6xl 7xl full)
  attr :max_height, :string, default: "70vh"
  attr :class, :string, default: ""
  attr :backdrop_class, :string, default: ""

  attr :actions_class, :string,
    default: nil,
    doc:
      "Extra classes on the actions row (daisyUI's `modal-action`), e.g. `\"flex-wrap\"` so long button labels drop onto a second line on a narrow screen instead of running past the box."

  attr :closeable, :boolean, default: true

  attr :placement, :atom,
    default: :center,
    values: [:center, :end],
    doc:
      "`:center` is the classic centered box. `:end` is a **drawer**: a full-height sheet anchored to the end (right) edge that slides in from the side (daisyUI 5's `modal-end`), for tall content such as a create/edit form opened over the page it belongs to — the page stays underneath, the sheet scrolls internally. The box takes the full width below `sm`, `max_width` above it (`\"2xl\"` is a good form width); `max_height` does not apply — the sheet always fills the viewport height."

  attr :close_guard, :atom,
    default: :confirm,
    values: [nil, :confirm, :ask, :input],
    doc:
      "What Esc and the backdrop do while a submittable form (`form[phx-submit]`) inside this dialog holds input the user typed. `:confirm` (the default): the first attempt is refused with a nudge of the box and a second one within a few seconds closes — one stray click or key cannot cost a filled-in form, and nobody is trapped. It keys off real input/change events, so it also covers a `phx-change` form, which the server re-renders with the typed value. `:ask` refuses the attempt the same way and opens a confirmation dialog over this one, a `<.confirm_modal>` that lives in the browser only: \"Stay\" (or Esc, or its backdrop) returns to the form, \"Close without saving\" closes this dialog and pushes `on_close` as usual. A dialog that asks counts input in any of its fields except a search field, in a submittable form or not. `:input` is the strict variant: Esc and the backdrop are no-ops for as long as a field differs from its rendered default, immediately, before the server has heard of the edit — recomputed on every keystroke and every server patch, never latched, so once the server re-renders the form `closeable` is the only authority. `nil` turns both off. Filter/search forms (`phx-change` only, `role=\"search\"`, `type=\"search\"`) never count, and the modal's own buttons are never affected."

  attr :unsaved, :boolean,
    default: false,
    doc:
      "The server's word that this dialog holds unsaved data. The `:confirm` and `:ask` guards then act as if a form had been typed into: for a dialog whose changes are made by buttons, or by a `phx-change`-only form, which no keystroke in a submittable form announces. It is also the way to count a value a script sets (an upload, a restored draft): the guards hear only what the person types or picks, a search picker's choice included. `:input` and `nil` ignore it."

  attr :rest, :global,
    doc:
      "Extra attributes for the `<dialog>` element. `phx-value-*` ones travel with the close event the `PkDialog` hook pushes (Esc / backdrop), the same way they would on a `phx-click` — a stacked host stamps its frame identifier there."

  attr :keep_in_dom, :boolean,
    default: false,
    doc:
      "When `true`, the `<dialog>` element is rendered into the DOM regardless of `@show`. Visibility is driven by the `PkDialog` hook (showModal/close) via the `data-show` attribute. Suits modals whose inner content doesn't depend on context-conditional assigns (e.g. a strategy picker with a fixed list) and that benefit from instant client-side open — a trigger button can call `dialog.showModal()` locally without waiting for the server round-trip. Default is conditional rendering for backwards compat with consumers whose inner block crashes when `@show` is false (e.g. forms reading from a `nil` `@form`). **ID collision risk:** kept-in-DOM modals persist across LV renders, so an auto-derived id (from `on_close`) is far more likely to collide with a sibling modal sharing the same close event. Pass an explicit `id=` when using `keep_in_dom` to be safe."

  slot :title
  slot :inner_block, required: true
  slot :actions

  def modal(assigns) do
    # `phx-hook` requires a unique id on the element. Derive one from the
    # on_close event name when the consumer hasn't passed an explicit id —
    # different modals on the same page typically wire different on_close
    # events, so this stays stable AND unique. Two modals sharing the same
    # on_close would collide, which is rare enough to let the consumer hit
    # and fix by passing an explicit id.
    assigns =
      assigns
      |> assign_new(:resolved_id, fn -> assigns[:id] || derived_id(assigns.on_close) end)
      |> assign(:close_event, if(is_binary(assigns.on_close), do: assigns.on_close))
      |> assign(:close_js, if(is_struct(assigns.on_close, JS), do: assigns.on_close))

    ~H"""
    <%= if @show or @keep_in_dom do %>
      <%!-- NEVER render `open` here. `showModal()` throws InvalidStateError on
           a dialog that already carries the attribute without being in the top
           layer, so a server-rendered `open` makes the hook's showModal() fail
           and daisyUI shows the box NON-modally instead: no top layer, so
           ancestor stacking contexts can overlap it again, no focus trap, and
           no close watcher for Escape (tried on 2026-09-20, caught in Chrome —
           it looks right and is not a modal). morphdom therefore strips the
           attribute on every patch while a modal is open, which `PkDialog`
           restores in `_sync` and, crucially, before it lets Escape or a
           backdrop click close the dialog — without the attribute those fire
           no `close` event, the hook never pushes `on_close`, and the server
           goes on believing the modal is open. --%>
      <dialog
        id={@resolved_id}
        class={if(@placement == :end, do: "modal modal-end", else: "modal")}
        phx-hook="PkDialog"
        data-show={to_string(@show)}
        data-close-event={@close_event}
        data-close-js={@close_js}
        data-closeable={to_string(@closeable)}
        data-close-guard={@close_guard}
        data-unsaved={@unsaved && "true"}
        role="dialog"
        aria-modal="true"
        aria-labelledby={"#{@resolved_id}-title"}
        {@rest}
      >
        <%!-- Drawer: daisyUI's `modal-end` makes the box full-height and
             slides it in from the edge, but sets `width: auto` — the width
             comes from here (full below `sm`, `max_width` above). --%>
        <div class={[
          "modal-box flex flex-col",
          @placement == :end && "w-full sm:w-[calc(100%-2rem)] h-full",
          max_width_class(@max_width),
          @class
        ]}>
          <%!-- Title --%>
          <%= if @title != [] do %>
            <h3
              id={"#{@resolved_id}-title"}
              class="font-bold text-lg mb-4 flex items-center gap-2 flex-shrink-0"
            >
              {render_slot(@title)}
            </h3>
          <% end %>

          <%!-- Content with scrollability. A drawer fills the viewport
               height, so its content scrolls inside the flex column
               (`min-h-0`) instead of against a max-height. --%>
          <div
            class="flex-1 min-h-0 overflow-y-auto overscroll-contain p-1 -m-1"
            style={@placement == :center && max_height_style(@max_height)}
          >
            {render_slot(@inner_block)}
          </div>

          <%!-- Actions --%>
          <%= if @actions != [] do %>
            <div class={
              if @actions_class,
                do: "modal-action flex-shrink-0 mt-4 #{@actions_class}",
                else: "modal-action flex-shrink-0 mt-4"
            }>
              {render_slot(@actions)}
            </div>
          <% end %>
        </div>
      </dialog>
      <.close_ask :if={@close_guard == :ask} id={@resolved_id} />
    <% end %>
    """
  end

  # A dialog with no id of its own is named after its close event. Commands
  # have no name to borrow.
  defp derived_id(on_close) when is_binary(on_close), do: "pk-modal-#{on_close}"

  defp derived_id(_commands) do
    raise ArgumentError,
          "<.modal> needs an explicit `id` when `on_close` is a `Phoenix.LiveView.JS` command"
  end

  @doc """
  The question `close_guard={:ask}` puts over its dialog: "Unsaved changes —
  the data entered in this window will be lost", with "Stay" and "Close
  without saving".

  `<.modal>` and `<.resizable_modal>` render it themselves. Call it only for
  a hand-written `<dialog phx-hook="PkDialog" data-close-guard="ask">`, with
  that dialog's id, and render it next to that dialog too. The media viewers
  render it as well and answer its events themselves (the close guard in
  `phoenix_kit_admin.js`).

  It is a `<.confirm_modal>` that stays in the document, closed, until the
  `PkDialog` hook of the guarded dialog opens it, and it never talks to the
  server: its buttons, and its own Escape and backdrop, dispatch
  `pk:close-ask-stay` / `pk:close-ask-leave` on the guarded dialog, whose
  hook does the rest.

  It is rendered next to the guarded dialog rather than inside it, so the
  placement of that dialog (a drawer, a bottom sheet) does not restyle its
  box. `phx-update="ignore"`: the server always renders it closed, so without
  that a patch arriving while it is up would take its `open` attribute and
  with it the question.
  """
  attr :id, :string, required: true, doc: "The id of the dialog being guarded."

  def close_ask(assigns) do
    ~H"""
    <div id={"#{@id}-close-ask-root"} class="contents" phx-update="ignore">
      <.confirm_modal
        id={"#{@id}-close-ask"}
        show={false}
        keep_in_dom
        on_cancel={JS.dispatch("pk:close-ask-stay", to: ~s([id="#{@id}"]))}
        on_confirm={JS.dispatch("pk:close-ask-leave", to: ~s([id="#{@id}"]))}
        actions_class="flex-wrap"
        title={gettext("Unsaved changes")}
        title_icon="hero-exclamation-triangle"
        title_icon_class="w-5 h-5 text-warning"
        messages={[{:warning, gettext("The data entered in this window will be lost.")}]}
        prompt=""
        cancel_text={gettext("Stay")}
        confirm_text={gettext("Close without saving")}
        confirm_class="btn btn-warning"
      />
    </div>
    """
  end

  @doc false
  # "70vh" → "max-height: 70vh; max-height: 70dvh" — a browser that knows
  # `dvh` takes the second declaration, one that does not keeps the first.
  # Any other unit passes through unchanged.
  @spec max_height_style(String.t()) :: String.t()
  def max_height_style(value) when is_binary(value) do
    case Regex.run(~r/\A\s*(\d+(?:\.\d+)?)vh\s*\z/, value) do
      [_, number] -> "max-height: #{number}vh; max-height: #{number}dvh"
      nil -> "max-height: #{value}"
    end
  end

  @doc """
  Renders a confirmation modal with pre-styled warning/info messages.

  This is a specialized modal for confirmation dialogs that may display
  multiple warnings or informational messages before an action.

  ## Attributes

  - `show` - Boolean to show/hide the modal (required)
  - `on_confirm` - Event name when user confirms (required unless show_confirm is false)
  - `on_cancel` - Event name when user cancels (required)
  - `title` - Modal title text (default: "Confirm")
  - `title_icon` - Heroicon name for title (optional)
  - `title_icon_class` - CSS classes for title icon (default: "w-5 h-5 text-primary")
  - `confirm_text` - Text for confirm button (default: "Confirm")
  - `cancel_text` - Text for cancel button (default: "Cancel")
  - `confirm_class` - CSS classes for confirm button (default: "btn btn-primary")
  - `confirm_icon` - Heroicon name for confirm button (optional)
  - `messages` - List of message tuples: [{:warning | :info | :error | :success, "message"}, ...]
  - `prompt` - Optional prompt text shown after messages (default: "Do you want to continue?")
  - `max_messages` - Number of messages to show before scrolling (default: 5)
  - `confirm_disabled` - Disable the confirm button (default: false)
  - `loading` - Show loading spinner on confirm button (default: false)
  - `danger` - Shorthand for destructive action styling (default: false)
  - `show_confirm` - Whether to show the confirm button (default: true)
  - `closeable` - Whether modal can be closed via backdrop/escape (default: true)
  - `keep_in_dom` - Keep the dialog in the document while closed, as `<.modal>` does (default: false)

  `on_confirm` and `on_cancel` also take `Phoenix.LiveView.JS` commands, for a
  confirmation the browser answers without the server.

  ## Slots

  - `inner_block` - Optional custom content to render after messages

  ## Examples

  Basic confirmation:
      <.confirm_modal
        show={@show_confirm}
        on_confirm="do_action"
        on_cancel="cancel_action"
        title="Confirm Delete"
        title_icon="hero-trash"
        messages={[{:warning, "This will delete all data"}]}
        confirm_text="Delete"
        danger={true}
      />

  With loading state:
      <.confirm_modal
        show={@show_confirm}
        on_confirm="save"
        on_cancel="cancel"
        loading={@saving}
        confirm_disabled={@saving}
      />

  Error state (confirm disabled):
      <.confirm_modal
        show={@show_error}
        on_confirm="retry"
        on_cancel="close"
        title="Error"
        title_icon="hero-x-circle"
        title_icon_class="w-5 h-5 text-error"
        messages={[{:error, "Something went wrong. Please try again."}]}
        confirm_disabled={true}
        confirm_text="Retry"
      />

  Info-only modal (no confirm button):
      <.confirm_modal
        show={@show_info}
        on_cancel="close"
        title="Information"
        title_icon="hero-information-circle"
        title_icon_class="w-5 h-5 text-info"
        messages={[{:info, "Your changes have been saved."}]}
        show_confirm={false}
        cancel_text="OK"
      />

  With custom content:
      <.confirm_modal
        show={@show_modal}
        on_confirm="confirm"
        on_cancel="cancel"
        title="Review Changes"
      >
        <div class="mt-2">
          <p>Custom content here...</p>
        </div>
      </.confirm_modal>
  """
  attr :show, :boolean, required: true

  attr :on_confirm, :any,
    default: nil,
    doc: "An event name, or `Phoenix.LiveView.JS` commands for a dialog the browser answers."

  attr :on_cancel, :any,
    required: true,
    doc:
      "An event name, or `Phoenix.LiveView.JS` commands; also what Escape and the backdrop do. With commands, pass `id`."

  attr :title, :string, default: nil
  attr :title_icon, :string, default: nil
  attr :title_icon_class, :string, default: "w-5 h-5 text-primary"
  attr :confirm_text, :string, default: nil
  attr :cancel_text, :string, default: nil
  attr :confirm_class, :string, default: nil
  attr :confirm_icon, :string, default: nil
  attr :messages, :list, default: []
  attr :prompt, :string, default: nil
  attr :max_messages, :integer, default: 5
  attr :confirm_disabled, :boolean, default: false
  attr :loading, :boolean, default: false
  attr :danger, :boolean, default: false
  attr :show_confirm, :boolean, default: true
  attr :closeable, :boolean, default: true

  attr :keep_in_dom, :boolean,
    default: false,
    doc: "As `<.modal>`'s: the dialog stays in the document while closed. Pass `id` with it."

  attr :actions_class, :string,
    default: nil,
    doc: "As `<.modal>`'s: `\"flex-wrap\"` lets long button labels wrap on a narrow screen."

  attr :id, :string,
    default: nil,
    doc:
      "The dialog's id. Defaults to `pk-modal-<on_cancel>`: two confirm modals with the same cancel event in one document (a page and a dialog stacked over it) need ids of their own."

  slot :inner_block

  def confirm_modal(assigns) do
    # Apply defaults with gettext and computed values
    assigns =
      assigns
      |> assign_new(:title_text, fn -> assigns[:title] || gettext("Confirm") end)
      |> assign_new(:confirm_button_text, fn -> assigns[:confirm_text] || gettext("Confirm") end)
      |> assign_new(:cancel_button_text, fn -> assigns[:cancel_text] || gettext("Cancel") end)
      |> assign_new(:prompt_text, fn ->
        assigns[:prompt] || gettext("Do you want to continue?")
      end)
      |> assign_new(:computed_confirm_class, fn ->
        cond do
          assigns[:confirm_class] -> assigns.confirm_class
          assigns[:danger] -> "btn btn-error"
          true -> "btn btn-primary"
        end
      end)
      |> assign_new(:computed_title_icon_class, fn ->
        cond do
          assigns[:title_icon_class] != "w-5 h-5 text-primary" -> assigns.title_icon_class
          assigns[:danger] -> "w-5 h-5 text-error"
          true -> "w-5 h-5 text-primary"
        end
      end)

    ~H"""
    <.modal
      id={@id}
      show={@show}
      on_close={@on_cancel}
      max_width="md"
      max_height={if length(@messages) > @max_messages, do: "50vh", else: "70vh"}
      closeable={@closeable}
      keep_in_dom={@keep_in_dom}
      actions_class={@actions_class}
    >
      <:title>
        <%= if @title_icon do %>
          <.icon name={@title_icon} class={@computed_title_icon_class} />
        <% end %>
        {@title_text}
      </:title>

      <div class="space-y-3">
        <%!-- Messages --%>
        <%= if @messages != [] do %>
          <div class={[
            "space-y-2",
            length(@messages) > @max_messages && "overflow-y-auto max-h-48 pr-1"
          ]}>
            <%= for {type, message} <- @messages do %>
              <div class={[
                "flex items-start gap-2 p-3 rounded-lg border",
                message_styles(type)
              ]}>
                <.icon
                  name={message_icon(type)}
                  class={"w-5 h-5 flex-shrink-0 mt-0.5 #{message_icon_class(type)}"}
                />
                <p class="text-sm text-base-content">{message}</p>
              </div>
            <% end %>
          </div>
        <% end %>

        <%!-- Custom content slot --%>
        <%= if @inner_block != [] do %>
          {render_slot(@inner_block)}
        <% end %>

        <%!-- Prompt --%>
        <%= if @show_confirm do %>
          <p class="text-sm text-base-content/70 pt-2">
            {@prompt_text}
          </p>
        <% end %>
      </div>

      <:actions>
        <button
          type="button"
          id={@id && "#{@id}-cancel"}
          class="btn btn-ghost"
          phx-click={@on_cancel}
        >
          {@cancel_button_text}
        </button>
        <%= if @show_confirm do %>
          <button
            type="button"
            id={@id && "#{@id}-confirm"}
            class={[@computed_confirm_class, (@confirm_disabled || @loading) && "btn-disabled"]}
            phx-click={@on_confirm}
            phx-disable-with={@confirm_button_text}
            disabled={@confirm_disabled || @loading}
          >
            <%= if @loading do %>
              <span class="loading loading-spinner loading-sm"></span>
            <% else %>
              <%= if @confirm_icon do %>
                <.icon name={@confirm_icon} class="w-4 h-4" />
              <% end %>
            <% end %>
            {@confirm_button_text}
          </button>
        <% end %>
      </:actions>
    </.modal>
    """
  end

  @doc """
  Renders an info/alert modal with a single OK button.

  This is a convenience wrapper for displaying information or alerts
  that only require acknowledgment.

  ## Attributes

  - `show` - Boolean to show/hide the modal (required)
  - `on_close` - Event name when user closes (required)
  - `title` - Modal title text (default: "Information")
  - `title_icon` - Heroicon name for title (optional)
  - `type` - Type of alert: :info, :success, :warning, :error (default: :info)
  - `message` - Single message to display (alternative to messages list)
  - `messages` - List of message tuples (alternative to single message)
  - `button_text` - Text for close button (default: "OK")

  ## Examples

  Success alert:
      <.alert_modal
        show={@show_success}
        on_close="close"
        type={:success}
        title="Success"
        message="Your changes have been saved."
      />

  Error alert:
      <.alert_modal
        show={@show_error}
        on_close="close"
        type={:error}
        title="Error"
        message="Failed to save changes."
      />
  """
  attr :show, :boolean, required: true
  attr :on_close, :string, required: true
  attr :title, :string, default: nil
  attr :title_icon, :string, default: nil
  attr :type, :atom, default: :info, values: [:info, :success, :warning, :error]
  attr :message, :string, default: nil
  attr :messages, :list, default: []
  attr :button_text, :string, default: nil

  def alert_modal(assigns) do
    # Build messages list from single message or use provided list
    messages =
      cond do
        assigns.message -> [{assigns.type, assigns.message}]
        assigns.messages != [] -> assigns.messages
        true -> []
      end

    # Determine icon based on type if not provided
    title_icon = assigns.title_icon || type_icon(assigns.type)
    title_icon_class = "w-5 h-5 #{type_icon_class(assigns.type)}"

    assigns =
      assigns
      |> assign(:computed_messages, messages)
      |> assign(:computed_title_icon, title_icon)
      |> assign(:computed_title_icon_class, title_icon_class)
      |> assign_new(:title_text, fn -> assigns[:title] || type_title(assigns.type) end)
      |> assign_new(:button_text_computed, fn -> assigns[:button_text] || gettext("OK") end)

    ~H"""
    <.confirm_modal
      show={@show}
      on_cancel={@on_close}
      title={@title_text}
      title_icon={@computed_title_icon}
      title_icon_class={@computed_title_icon_class}
      messages={@computed_messages}
      show_confirm={false}
      cancel_text={@button_text_computed}
      prompt=""
    />
    """
  end

  # Private helpers

  @doc false
  # `<.resizable_modal>` takes its initial width through the same table.
  @spec max_width_class(String.t()) :: String.t()
  def max_width_class("sm"), do: "max-w-sm"
  def max_width_class("md"), do: "max-w-md"
  def max_width_class("lg"), do: "max-w-lg"
  def max_width_class("xl"), do: "max-w-xl"
  def max_width_class("2xl"), do: "max-w-2xl"
  def max_width_class("3xl"), do: "max-w-3xl"
  def max_width_class("4xl"), do: "max-w-4xl"
  def max_width_class("5xl"), do: "max-w-5xl"
  def max_width_class("6xl"), do: "max-w-6xl"
  def max_width_class("7xl"), do: "max-w-7xl"
  def max_width_class("full"), do: "max-w-full"
  def max_width_class(_), do: "max-w-md"

  defp message_styles(:warning), do: "bg-warning/10 border-warning/30"
  defp message_styles(:error), do: "bg-error/10 border-error/30"
  defp message_styles(:info), do: "bg-info/10 border-info/30"
  defp message_styles(:success), do: "bg-success/10 border-success/30"
  defp message_styles(_), do: "bg-base-200 border-base-300"

  defp message_icon(:warning), do: "hero-exclamation-triangle"
  defp message_icon(:error), do: "hero-x-circle"
  defp message_icon(:info), do: "hero-information-circle"
  defp message_icon(:success), do: "hero-check-circle"
  defp message_icon(_), do: "hero-information-circle"

  defp message_icon_class(:warning), do: "text-warning"
  defp message_icon_class(:error), do: "text-error"
  defp message_icon_class(:info), do: "text-info"
  defp message_icon_class(:success), do: "text-success"
  defp message_icon_class(_), do: "text-base-content/60"

  # Alert modal type helpers
  defp type_icon(:info), do: "hero-information-circle"
  defp type_icon(:success), do: "hero-check-circle"
  defp type_icon(:warning), do: "hero-exclamation-triangle"
  defp type_icon(:error), do: "hero-x-circle"

  defp type_icon_class(:info), do: "text-info"
  defp type_icon_class(:success), do: "text-success"
  defp type_icon_class(:warning), do: "text-warning"
  defp type_icon_class(:error), do: "text-error"

  defp type_title(:info), do: gettext("Information")
  defp type_title(:success), do: gettext("Success")
  defp type_title(:warning), do: gettext("Warning")
  defp type_title(:error), do: gettext("Error")
end
