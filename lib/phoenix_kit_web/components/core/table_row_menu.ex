defmodule PhoenixKitWeb.Components.Core.TableRowMenu do
  @moduledoc """
  Dropdown action menu for table rows.

  Provides a compact "⋮" trigger button that opens a floating menu with action items.
  Uses `position: fixed` via the `RowMenu` JS hook to escape `overflow-clip` table
  containers — a common DaisyUI issue when dropdowns are nested inside tables.

  The menu is automatically positioned to stay within the viewport: it opens below
  the trigger by default, flips above if there's no space below, and aligns to the
  right edge of the trigger (shifting left if that would clip off-screen).

  Works on mobile and desktop. On mobile the menu is full-width clamped to viewport.

  ## Right-click (opt-in)

  An element flagged `data-row-menu-context` opens the menu rendered INSIDE it
  at the pointer:

      <.table_default_row data-row-menu-context>
        …
        <.table_row_menu id={"item-menu-\#{item.uuid}"}> … </.table_row_menu>
      </.table_default_row>

  A flag, not the menu's id, because the row element is usually rendered by a
  shared table component that never sees the id its caller built for the menu
  in the actions slot — so the row says "right-click me" and the menu is found
  within it.

  Put it on the whole row, or on one cell to confine the gesture. Nested rows
  resolve to the innermost one (`Element.closest/1`), and a menu belonging to
  a nested row is never opened by a right-click on its parent. A right-click
  that matches nothing — page background, a header, a row whose menu is behind
  an `:if` and so absent from the DOM — leaves the browser's own menu alone;
  suppressing it with nothing to show in its place would cost the user Copy
  and Inspect for no gain. **Omit the attribute to disable the gesture**, which
  is how a setting turns it off.

  Not `Core.ContextMenu`, deliberately: that component's single menu element
  serves every row, so it stamps `phx-value-*` onto its items and an item's
  `navigate`/`href` cannot vary by row. This component already renders one
  menu per row, so per-row destinations keep working and no item is written
  twice. Use `Core.ContextMenu` when the rows have no `⋮` menu of their own
  (a tree, a grid of tiles) — the two cost the same right-click.

  ## Components

  - `table_row_menu/1` — wrapper with trigger button, accepts items as inner_block
  - `table_row_menu_link/1` — navigation item (`navigate`, `patch`, or `href`)
  - `table_row_menu_button/1` — action item (`phx-click` and other events)
  - `table_row_menu_divider/1` — visual separator between groups
  - `table_row_menu_submenu/1` — an entry that opens a side list of items
  - `table_row_menu_choice/1` — one of several values, the current one ticked

  ## A value picker on the row

  A row's field with a few possible values (a status) can be changed from the
  row's own ⋮ menu, through a side list, and from the value's badge, which
  opens a small menu of the same choices — the whole row clickable:

      <.table_row_menu id={"status-\#{post.uuid}"} label={gettext("Change status")}>
        <:trigger><.status_badge status={post.status} /></:trigger>
        <.table_row_menu_choice
          :for={s <- ~w(published draft archived)}
          label={label(s)}
          dot_class={dot(s)}
          selected={s == post.status}
          phx-click="change_status"
          phx-value-uuid={post.uuid}
          phx-value-status={s}
        />
      </.table_row_menu>

      <.table_row_menu id={"menu-\#{post.uuid}"}>
        <.table_row_menu_submenu label={gettext("Change status")} icon="hero-arrow-path">
          <.table_row_menu_choice :for={s <- ...} ... />
        </.table_row_menu_submenu>
      </.table_row_menu>

  The side list opens on hover, and a click (a tap, the keyboard's Enter or →)
  toggles it and focuses its first item; ← or Esc inside it goes back to its
  entry. It opens to the left when there is no room on the right, and closes
  with the menu. Dropdown mode only.

  ## Example

      <.table_row_menu id={"menu-\#{user.uuid}"}>
        <.table_row_menu_link
          navigate={Routes.path("/admin/users/view/\#{user.uuid}")}
          icon="hero-eye"
          label={gettext("View")}
        />
        <.table_row_menu_link
          navigate={Routes.path("/admin/users/edit/\#{user.uuid}")}
          icon="hero-pencil"
          label={gettext("Edit")}
          variant="secondary"
        />
        <.table_row_menu_divider />
        <.table_row_menu_button
          phx-click="delete"
          phx-value-id={user.uuid}
          icon="hero-trash"
          label={gettext("Delete")}
          variant="error"
          confirm={gettext("Delete this user?")}
        />
      </.table_row_menu>
  """

  use Phoenix.Component
  use Gettext, backend: PhoenixKitWeb.Gettext

  import PhoenixKitWeb.Components.Core.Icon, only: [icon: 1]

  alias Phoenix.LiveView.JS
  alias PhoenixKitWeb.Components.Core.ConfirmButton

  # ---------------------------------------------------------------------------
  # table_row_menu — wrapper
  # ---------------------------------------------------------------------------

  @doc """
  Renders the dropdown trigger and menu container.

  ## Attributes

  * `id` - Unique element ID (required). Used by the JS hook.
  * `label` - Accessible label for the trigger button (optional, default: "Actions")
  * `mode` - Display mode (optional, default: "dropdown"):
    - `"dropdown"` — always show the ⋮ dropdown menu (original behavior)
    - `"inline"` — always show actions as inline buttons (no dropdown)
    - `"auto"` — inline buttons on `md+` screens, dropdown on mobile
  * `class` - Additional CSS classes for the wrapper (optional)
  * `trigger_class` - Additional CSS classes appended to the trigger button (optional)
  * `trigger_size` - Size of the ⋮ trigger (optional, default: "xs"):
    - `"xs"` — 24px, compact (table rows; the original size)
    - `"sm"` — 32px
    - `"md"` — 40px, a comfortable touch target

    Pass this instead of a `btn-sm` in `trigger_class`: the trigger's size class
    is *replaced*, not appended, because in the built CSS `.btn-xs` sorts after
    `.btn-sm` and would win if both were present.

  ## Slots

  * `inner_block` - Menu items (use `table_row_menu_link`, `table_row_menu_button`,
    `table_row_menu_divider`, `table_row_menu_submenu`, `table_row_menu_choice`)
  * `trigger` - Optional. What the trigger button shows instead of the ⋮ — a
    status badge, say, so the value itself opens its menu. It is still the
    same `<button>`, so placement and closing work as for the ⋮; `label` is
    kept for screen readers after the slot's own text, and is the tooltip.
    `trigger_size` does not apply; `trigger_class` is appended. Such a menu
    is never the one a right-click on a `data-row-menu-context` row opens
    (`data-row-menu-no-context`): that stays the row's ⋮ menu.
  """
  attr :id, :string, required: true
  attr :label, :string, default: "Actions"
  attr :mode, :string, default: "dropdown", values: ["dropdown", "inline", "auto"]
  attr :class, :string, default: nil
  attr :trigger_class, :string, default: nil
  attr :trigger_size, :string, default: "xs", values: ["xs", "sm", "md"]

  slot :inner_block, required: true
  slot :trigger

  def table_row_menu(%{mode: "inline"} = assigns) do
    ~H"""
    <div
      class={[
        "inline-flex flex-nowrap items-center gap-0.5 row-menu-inline",
        "[&>li]:list-none [&>li]:inline-flex",
        @class
      ]}
      role="group"
      aria-label={@label}
    >
      {render_slot(@inner_block)}
    </div>
    """
  end

  def table_row_menu(%{mode: "auto"} = assigns) do
    # Auto mode is intended to show inline buttons when they fit and collapse
    # to the ⋮ dropdown when they overflow. The RowMenuAuto JS hook exists in
    # phoenix_kit_admin.js but doesn't work reliably — DaisyUI table cells have minimum
    # widths that prevent proper overflow detection. For now, auto mode falls through
    # to the default dropdown-only behaviour.
    table_row_menu(%{assigns | mode: "dropdown"})
  end

  def table_row_menu(assigns) do
    ~H"""
    <div
      id={@id}
      phx-hook="RowMenu"
      class={["relative inline-block", @class]}
      data-row-menu-wrapper
      data-row-menu-no-context={@trigger != []}
    >
      <%!-- Trigger button --%>
      <button
        :if={@trigger == []}
        type="button"
        data-row-menu-trigger
        aria-label={@label}
        aria-expanded="false"
        aria-haspopup="menu"
        class={[trigger_base_class(@trigger_size), @trigger_class]}
      >
        <.icon name="hero-ellipsis-vertical" class={trigger_icon_class(@trigger_size)} />
      </button>
      <%!-- A custom trigger (a badge): its own text is the button's name, the
           label follows it for screen readers ("Published, Change status"). --%>
      <button
        :if={@trigger != []}
        type="button"
        data-row-menu-trigger
        title={@label}
        aria-expanded="false"
        aria-haspopup="menu"
        class={[
          "inline-flex items-center max-w-full cursor-pointer rounded-box",
          "focus-visible:outline focus-visible:outline-2 focus-visible:outline-primary",
          @trigger_class
        ]}
      >
        {render_slot(@trigger)}<span class="sr-only">, {@label}</span>
      </button>

      <%!-- Floating menu — hidden by default, positioned via JS hook.
           Stable id: the RowMenu hook portals this <ul> to <body> while
           open (so `position: fixed` escapes table containing blocks). A
           server diff to this row while the menu is open would otherwise
           make morphdom re-create a duplicate <ul> inside the wrapper —
           the hook's `updated()` callback drops that duplicate. --%>
      <ul
        id={"#{@id}-content"}
        data-row-menu-content
        role="menu"
        class="hidden fixed z-[9999] min-w-[10rem] rounded-box bg-base-100 border border-base-200 shadow-xl p-1 focus:outline-none has-[[data-pk-submenu]]:overflow-visible"
        tabindex="-1"
      >
        {render_slot(@inner_block)}
      </ul>
    </div>
    """
  end

  # ---------------------------------------------------------------------------
  # table_row_menu_link — navigation item
  # ---------------------------------------------------------------------------

  @doc """
  Renders a navigation link item inside the menu.

  ## Attributes

  * `navigate` - LiveView navigate path (optional)
  * `patch` - LiveView patch path for same-LiveView navigation (optional)
  * `href` - Regular href (optional)
  * `icon` - Heroicon name, e.g. "hero-eye" (optional)
  * `label` - Item label text (required)
  * `variant` - Color variant: "default", "primary", "secondary", "info", "success",
    "warning", "error" (optional, default: "default")
  * `rest` - Additional HTML attributes passed to the `<a>` element. Includes
    `target` and `rel` (e.g. `target="_blank" rel="noopener noreferrer"` for
    external links opening in a new tab), plus `method`, `csrf_token` and
    `data-confirm` so an item can drive a non-GET action. Anything that
    rewrites the session — signing in as another user, for one — has to leave
    LiveView and go through a real request, which `href` + `method="post"`
    does; a `phx-click` cannot, because it never touches the session cookie.
  """
  attr :navigate, :string, default: nil
  attr :patch, :string, default: nil, doc: "push_patch destination (same-LiveView navigation)"
  attr :href, :string, default: nil
  attr :icon, :string, default: nil
  attr :label, :string, required: true
  attr :variant, :string, default: "default"

  attr :confirm, :string,
    default: nil,
    doc: "Ask first, in the kit's own dialog: the question. As `table_row_menu_button/1`'s."

  attr :rest, :global, include: ~w(target rel method csrf_token data-confirm)

  def table_row_menu_link(assigns) do
    assigns =
      assigns
      |> assign_new(:confirm, fn -> nil end)
      |> then(&assign(&1, :asks, confirm_rest(Map.put(&1, :two_step, false))))

    ~H"""
    <li role="none">
      <.link
        navigate={@navigate}
        patch={@patch}
        href={@href}
        role="menuitem"
        class={[
          "flex items-center gap-2 px-3 py-2 rounded-lg text-sm",
          "hover:bg-base-200 transition-colors cursor-pointer",
          item_color_class(@variant)
        ]}
        {@asks}
        {@rest}
      >
        <.icon :if={@icon} name={@icon} class="w-4 h-4 shrink-0 opacity-70" />
        <span>{@label}</span>
      </.link>
    </li>
    """
  end

  # ---------------------------------------------------------------------------
  # table_row_menu_button — action button item
  # ---------------------------------------------------------------------------

  @doc """
  Renders an action button item inside the menu.

  ## Attributes

  * `icon` - Heroicon name, e.g. "hero-trash" (optional)
  * `label` - Item label text (required)
  * `variant` - Color variant: "default", "primary", "secondary", "info", "success",
    "warning", "error" (optional, default: "default")
  * `confirm` - Ask first, in the kit's own dialog: the question
    ("Delete this user?"). The dialog's confirm button says `label`, red for
    `variant="error"`. For an irreversible action. (optional)
  * `two_step` - Ask by a second click instead: the item turns into a red
    `confirm_label` ("Confirm?") and fires on the next click. For a
    reversible one (Move to trash). (optional, default false)
  * `confirm_label` - What an armed `two_step` item says (optional)
  * `rest` - Additional HTML attributes (phx-click, phx-value-*, etc.)

  Put a destructive item last, after a `table_row_menu_divider/1`.
  """
  attr :icon, :string, default: nil
  attr :label, :string, required: true
  attr :variant, :string, default: "default"
  attr :disabled, :boolean, default: false
  attr :confirm, :string, default: nil
  attr :two_step, :boolean, default: false
  attr :confirm_label, :string, default: nil
  attr :rest, :global

  def table_row_menu_button(assigns) do
    # `context_menu_button/1` renders through here with its own attrs.
    assigns =
      assigns
      |> assign_new(:confirm, fn -> nil end)
      |> assign_new(:two_step, fn -> false end)
      |> assign_new(:confirm_label, fn -> nil end)

    assigns =
      assigns
      |> assign(:asks, confirm_rest(assigns))
      |> assign(:armed_text, assigns.confirm_label || gettext("Confirm?"))

    ~H"""
    <li role="none">
      <button
        type="button"
        role="menuitem"
        disabled={@disabled}
        class={[
          "flex items-center gap-2 px-3 py-2 rounded-lg text-sm w-full text-left",
          "hover:bg-base-200 transition-colors cursor-pointer disabled:opacity-50 disabled:cursor-not-allowed",
          item_color_class(@variant),
          @two_step &&
            "group/pk2s data-[pk-armed]:bg-error data-[pk-armed]:text-error-content"
        ]}
        {@asks}
        {@rest}
      >
        <.icon :if={@icon} name={@icon} class="w-4 h-4 shrink-0 opacity-70" />
        <span :if={!@two_step}>{@label}</span>
        <span :if={@two_step} class="inline-grid">
          <span class="col-start-1 row-start-1 group-data-[pk-armed]/pk2s:invisible">{@label}</span>
          <span
            data-pk-two-step-armed
            class="col-start-1 row-start-1 invisible group-data-[pk-armed]/pk2s:visible"
          >
            {@armed_text}
          </span>
        </span>
      </button>
    </li>
    """
  end

  defp confirm_rest(%{two_step: true} = assigns) do
    %{
      "data-pk-two-step" => "#{assigns.confirm_label || gettext("Confirm?")} #{assigns.label}",
      "phx-mounted" => JS.ignore_attributes(["data-pk-armed"])
    }
  end

  defp confirm_rest(%{confirm: message} = assigns) when is_binary(message) do
    ConfirmButton.confirm_attrs(message,
      label: assigns.label,
      danger: assigns.variant == "error"
    )
  end

  defp confirm_rest(_assigns), do: %{}

  # ---------------------------------------------------------------------------
  # table_row_menu_divider — separator
  # ---------------------------------------------------------------------------

  @doc """
  Renders a visual separator between menu item groups.
  """
  def table_row_menu_divider(assigns) do
    ~H"""
    <li role="separator" aria-hidden="true" class="my-1 h-px bg-base-200 mx-1"></li>
    """
  end

  # ---------------------------------------------------------------------------
  # table_row_menu_submenu — an entry with a side list
  # ---------------------------------------------------------------------------

  @doc """
  Renders an entry that opens a side list of items ("Change status ›").

  The list opens on hover; a click, Enter or → toggles it and focuses its
  first item, ← or Esc inside it goes back to the entry (with the list
  closed: focus on the entry alone never opens it). It opens on the inline
  end side (the right, the left on a `dir="rtl"` page, where ← and → swap),
  or on the other side when there is no room there, and closes with the
  menu. Opening one side list closes any other. The behaviour is a document listener next to the `RowMenu` hook in
  `phoenix_kit_admin.js`; the markup alone still opens on hover.

  ## Attributes

  * `label` - Entry text (required)
  * `icon` - Heroicon name shown before the label (optional)
  * `variant` - Colour of the entry, as for `table_row_menu_button` (optional)
  * `class` - Extra classes for the side list (optional)

  ## Slots

  * `inner_block` - The side list's items (`table_row_menu_choice`,
    `table_row_menu_button`, `table_row_menu_link`, `table_row_menu_divider`)
  """
  attr :label, :string, required: true
  attr :icon, :string, default: nil
  attr :variant, :string, default: "default"
  attr :class, :string, default: nil

  slot :inner_block, required: true

  def table_row_menu_submenu(assigns) do
    ~H"""
    <li role="none" class="relative group/pksub" data-pk-submenu>
      <button
        type="button"
        role="menuitem"
        aria-haspopup="menu"
        aria-expanded="false"
        data-pk-submenu-toggle
        class={[
          "flex items-center gap-2 px-3 py-2 rounded-lg text-sm w-full text-left",
          "hover:bg-base-200 transition-colors cursor-pointer group-data-[open]/pksub:bg-base-200",
          item_color_class(@variant)
        ]}
      >
        <.icon :if={@icon} name={@icon} class="w-4 h-4 shrink-0 opacity-70" />
        <span class="flex-1">{@label}</span>
        <.icon
          name="hero-chevron-right"
          class="w-4 h-4 shrink-0 opacity-70 rtl:-scale-x-100 group-data-[flip]/pksub:rotate-180"
        />
      </button>
      <ul
        role="menu"
        aria-label={@label}
        data-pk-submenu-list
        class={[
          "hidden absolute start-full top-0 z-10 min-w-[10rem] rounded-box bg-base-100",
          "border border-base-200 shadow-xl p-1",
          "group-hover/pksub:block group-data-[open]/pksub:block",
          "group-data-[flip]/pksub:start-auto group-data-[flip]/pksub:end-full",
          "group-data-[up]/pksub:top-auto group-data-[up]/pksub:bottom-0",
          @class
        ]}
      >
        {render_slot(@inner_block)}
      </ul>
    </li>
    """
  end

  # ---------------------------------------------------------------------------
  # table_row_menu_choice — one of several values
  # ---------------------------------------------------------------------------

  @doc """
  Renders one of several values to choose from (a status), as a
  `menuitemradio`: a coloured dot, the label, and a ✓ on the current one,
  which is `aria-checked="true"` and `aria-disabled="true"`. The current one
  stays focusable (not `disabled`), so arrow keys and screen readers reach
  the value in force; it is rendered without its `phx-*` bindings and
  `data-confirm`, and a click on it does nothing.

  ## Attributes

  * `label` - The value's name (required)
  * `dot_class` - Classes for the dot, its colour (`"bg-success"`); no dot
    when nil (optional)
  * `selected` - The current value (optional, default false)
  * `disabled` - Disabled although not selected (optional)
  * `rest` - `phx-click`, `phx-value-*`, `data-confirm`, `id` …
  """
  attr :label, :string, required: true
  attr :dot_class, :any, default: nil
  attr :selected, :boolean, default: false
  attr :disabled, :boolean, default: false
  attr :rest, :global

  def table_row_menu_choice(assigns) do
    ~H"""
    <li role="none">
      <button
        type="button"
        role="menuitemradio"
        aria-checked={to_string(@selected)}
        aria-disabled={@selected && "true"}
        disabled={@disabled and not @selected}
        class={[
          "flex items-center gap-2 px-3 py-2 rounded-lg text-sm w-full text-left text-base-content",
          "hover:bg-base-200 transition-colors cursor-pointer",
          "disabled:cursor-default disabled:hover:bg-transparent disabled:opacity-50",
          "aria-disabled:cursor-default aria-disabled:hover:bg-transparent"
        ]}
        {choice_rest(@rest, @selected or @disabled)}
      >
        <span
          :if={@dot_class}
          class={["inline-block w-2.5 h-2.5 rounded-full shrink-0", @dot_class]}
          aria-hidden="true"
        ></span>
        <span class="flex-1">{@label}</span>
        <.icon :if={@selected} name="hero-check" class="w-4 h-4 shrink-0 text-primary" />
      </button>
    </li>
    """
  end

  # ---------------------------------------------------------------------------
  # Private helpers
  # ---------------------------------------------------------------------------

  # The current value does nothing: its event bindings are left off.
  defp choice_rest(rest, false), do: rest

  defp choice_rest(rest, true) do
    rest
    |> Enum.reject(fn {k, _} ->
      k = to_string(k)
      String.starts_with?(k, "phx-") or k == "data-confirm"
    end)
    |> Map.new()
  end

  # Whole literal class strings, never one built by interpolating the size:
  # Tailwind's scanner only emits classes it can read verbatim in the source.
  defp trigger_base_class("sm"), do: "btn btn-sm btn-ghost btn-circle"
  defp trigger_base_class("md"), do: "btn btn-md btn-ghost btn-circle"
  defp trigger_base_class(_), do: "btn btn-xs btn-ghost btn-circle"

  defp trigger_icon_class("sm"), do: "w-5 h-5"
  defp trigger_icon_class("md"), do: "w-6 h-6"
  defp trigger_icon_class(_), do: "w-4 h-4"

  defp item_color_class("primary"), do: "text-primary"
  defp item_color_class("secondary"), do: "text-secondary"
  defp item_color_class("info"), do: "text-info"
  defp item_color_class("success"), do: "text-success"
  defp item_color_class("warning"), do: "text-warning"
  defp item_color_class("error"), do: "text-error"
  defp item_color_class(_), do: "text-base-content"
end
