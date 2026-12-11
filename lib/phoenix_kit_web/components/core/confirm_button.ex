defmodule PhoenixKitWeb.Components.Core.ConfirmButton do
  @moduledoc """
  Confirmations without the browser's box.

    * `confirm_button/1` — a **two-step** button for a reversible
      destructive action in a dense row or card (Move to trash, Remove from
      list, Detach): the first click arms it and it turns into a red
      "Confirm?" for about three seconds; a second click does the action.
    * `confirm_attrs/2` — the attributes that make any clickable element ask
      first in the kit's own dialog (an irreversible or wide action).

  Both are handled in the browser by `phoenix_kit.js`, with no round trip to
  the server before the real event, and both keep `phx-click` and its
  `phx-value-*` as they are: the action's own event fires only on the
  confirming click. The rules for when to use which are in the core
  components guide, "Buttons and confirmations".

  ## `data-confirm` asks in the kit's dialog

  A plain `data-confirm="Delete this?"` anywhere in a page that loads
  `phoenix_kit.js` (a `phx-click`, a `<.link>`, a submit button, a
  `method="delete"` link) already asks in the kit's dialog, not in the
  browser's: `confirm_attrs/2` only adds the dialog's title, button label
  and colour. `<html data-pk-native-confirm>` hands plain `data-confirm`
  back to `phoenix_html` (`data-pk-confirm` still asks in-app).
  """

  use Phoenix.Component
  use Gettext, backend: PhoenixKitWeb.Gettext

  import PhoenixKitWeb.Components.Core.Icon, only: [icon: 1]

  alias Phoenix.LiveView.JS

  @doc """
  A button that asks for a second click before it acts.

  The first click (or Enter/Space) arms it: it turns red and shows
  `confirm_label` in place of its label, keeping its width (the wider of the
  two labels is reserved; an icon-only button shows the confirm label as an
  overlay instead of growing), and a screen reader hears it. A second click
  at least 350 ms later fires the button's `phx-click` with its
  `phx-value-*` and `phx-target`; a double-click never does. Escape, moving
  focus or pressing elsewhere, or `timeout` disarm it.

  ## Examples

      <.confirm_button
        phx-click="trash"
        phx-value-uuid={file.uuid}
        icon="hero-trash"
        label={gettext("Move to trash")}
      />

      <.confirm_button
        phx-click="detach"
        phx-value-uuid={item.uuid}
        phx-target={@myself}
        icon="hero-link-slash"
        label={gettext("Detach")}
        icon_only
        size="xs"
      />

  For an irreversible action use a confirmation dialog instead
  (`confirm_attrs/2` or `<.confirm_modal>`).
  """
  attr :label, :string,
    required: true,
    doc: "The action, a specific verb. With `icon_only` it is the accessible name only."

  attr :icon, :string, default: nil, doc: "Heroicon shown before the label."

  attr :icon_only, :boolean,
    default: false,
    doc: "Show the icon alone (`label` stays for screen readers)."

  attr :confirm_label, :string,
    default: nil,
    doc: ~s(What the armed button says. Default: "Confirm?".)

  attr :variant, :string,
    default: "ghost",
    values: ~w(primary secondary accent neutral ghost link outline info success warning error),
    doc: "As `<.button>`'s, before the button is armed; armed it is always red."

  attr :size, :string, default: "sm", values: [nil | ~w(xs sm md lg)]

  attr :timeout, :integer,
    default: 3000,
    doc: "Milliseconds an armed button waits before disarming."

  attr :type, :string, default: "button"
  attr :class, :any, default: nil

  attr :rest, :global,
    include: ~w(disabled form name value),
    doc: "`phx-click`, `phx-value-*`, `phx-target`, `id`, `title` …"

  def confirm_button(assigns) do
    assigns =
      assign(assigns, :armed_text, assigns.confirm_label || gettext("Confirm?"))

    ~H"""
    <button
      type={@type}
      class={[
        "btn group/pk2s relative",
        variant_class(@variant),
        size_class(@size),
        "data-[pk-armed]:bg-error data-[pk-armed]:text-error-content data-[pk-armed]:border-error",
        @class
      ]}
      data-pk-two-step={"#{@armed_text} #{@label}"}
      data-pk-two-step-timeout={@timeout}
      phx-mounted={JS.ignore_attributes(["data-pk-armed"])}
      {@rest}
    >
      <span class="inline-grid">
        <span class="col-start-1 row-start-1 inline-flex items-center justify-center gap-1.5 group-data-[pk-armed]/pk2s:invisible">
          <.icon :if={@icon} name={@icon} class={icon_class(@size)} />
          <span class={@icon_only && @icon && "sr-only"}>{@label}</span>
        </span>
        <span
          :if={!(@icon_only && @icon)}
          data-pk-two-step-armed
          class="col-start-1 row-start-1 inline-flex items-center justify-center invisible group-data-[pk-armed]/pk2s:visible"
        >
          {@armed_text}
        </span>
      </span>
      <span
        :if={@icon_only && @icon}
        data-pk-two-step-armed
        class="absolute -inset-y-px -end-px z-10 hidden group-data-[pk-armed]/pk2s:inline-flex items-center px-3 rounded-[inherit] bg-error text-error-content whitespace-nowrap"
      >
        {@armed_text}
      </span>
    </button>
    """
  end

  @doc """
  The attributes that make a clickable element ask first, in the kit's own
  dialog (Cancel on the left, the confirm button rightmost).

  `message` is the question, shown as the dialog's title; with `:title` it
  goes under the title instead. Options:

    * `:title` — the dialog's title
    * `:label` — the confirm button's label, a specific verb ("Delete
      forever"); default "Confirm"
    * `:danger` — a red confirm button and a warning icon (a red trigger,
      `btn-error` / `text-error`, is red without it)

  ## Example

      <.button
        variant="error"
        phx-click="delete"
        phx-value-uuid={@post.uuid}
        {confirm_attrs(gettext("Delete this post?"), label: gettext("Delete forever"), danger: true)}
      >
        {gettext("Delete")}
      </.button>

  The element keeps its own action; the dialog only lets the click through.
  """
  @spec confirm_attrs(String.t(), keyword()) :: map()
  def confirm_attrs(message, opts \\ []) when is_binary(message) and is_list(opts) do
    %{
      "data-confirm" => message,
      "data-pk-confirm-label" => Keyword.get(opts, :label) || gettext("Confirm"),
      "data-pk-confirm-cancel" => gettext("Cancel")
    }
    |> put_present("data-pk-confirm-title", Keyword.get(opts, :title))
    |> put_present("data-pk-confirm-danger", Keyword.get(opts, :danger) && "")
  end

  defp put_present(map, _key, nil), do: map
  defp put_present(map, _key, false), do: map
  defp put_present(map, key, value), do: Map.put(map, key, value)

  # Literal class names: Tailwind reads them from this source.
  defp variant_class("primary"), do: "btn-primary"
  defp variant_class("secondary"), do: "btn-secondary"
  defp variant_class("accent"), do: "btn-accent"
  defp variant_class("neutral"), do: "btn-neutral"
  defp variant_class("link"), do: "btn-link"
  defp variant_class("outline"), do: "btn-outline"
  defp variant_class("info"), do: "btn-info"
  defp variant_class("success"), do: "btn-success"
  defp variant_class("warning"), do: "btn-warning"
  defp variant_class("error"), do: "btn-error"
  defp variant_class(_), do: "btn-ghost"

  defp size_class("xs"), do: "btn-xs"
  defp size_class("sm"), do: "btn-sm"
  defp size_class("md"), do: "btn-md"
  defp size_class("lg"), do: "btn-lg"
  defp size_class(_), do: nil

  defp icon_class("xs"), do: "w-3.5 h-3.5"
  defp icon_class("lg"), do: "w-5 h-5"
  defp icon_class(_), do: "w-4 h-4"
end
