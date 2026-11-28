defmodule PhoenixKitWeb.Components.Core.Input do
  @moduledoc """
  Provides inputs UI components.
  """

  use Phoenix.Component
  use Gettext, backend: PhoenixKitWeb.Gettext

  alias Phoenix.LiveView.JS

  import PhoenixKitWeb.Components.Core.FormFieldError, only: [error: 1]
  import PhoenixKitWeb.Components.Core.FormFieldHint, only: [field_hint: 1, describe_by_hint: 2]
  import PhoenixKitWeb.Components.Core.Icon, only: [icon: 1]

  # A revealed password is a plain text input: without these a browser's
  # enhanced spellcheck sends it to a server, and a phone capitalizes it.
  @revealable_attrs %{spellcheck: "false", autocapitalize: "none", autocorrect: "off"}

  @doc """
  Renders an input with label and error messages.

  A `Phoenix.HTML.FormField` may be passed as argument,
  which is used to retrieve the input name, ID, and values.
  Otherwise all attributes may be passed explicitly.

  ## Types

  This function accepts all HTML input types, considering that:

    * For live file uploads, see `Phoenix.Component.live_file_input/1`

  See https://developer.mozilla.org/en-US/docs/Web/HTML/Element/input
  for more information.

  ## Examples

      <.input field={@form[:email]} type="email" />
      <.input name="my-input" errors={["oh no!"]} />
      <.input field={@form[:password]} type="password" password_toggle />
  """
  attr :id, :any, default: nil
  attr :name, :any
  attr :label, :string, default: nil
  attr :value, :any

  attr :type, :string,
    default: "text",
    values:
      ~w(color date datetime-local email file hidden month number password range search tel text time url week)

  attr :class, :any,
    default: nil,
    doc:
      "extra classes merged onto the `<input>` element — use this for daisyUI modifiers like `input-sm`, `input-primary`, or project-specific focus styles. Matches the Phoenix 1.7 generator convention."

  attr :wrapper_class, :any,
    default: nil,
    doc: "extra classes for the outer `<div phx-feedback-for>` wrapper"

  attr :field, Phoenix.HTML.FormField,
    doc: "a form field struct retrieved from the form, for example: @form[:email]"

  attr :errors, :list, default: []

  attr :hint, :string,
    default: nil,
    doc:
      "help text under the field, linked to it with `aria-describedby` (the `<p>` gets the id `\"<id>-help\"`)"

  attr :wrap_label, :boolean,
    default: false,
    doc:
      "let a long label wrap inside its column (daisyUI's `.label` does not wrap): for fields in a grid or a narrow dialog, whose labels can be longer in another language. Not for `type=\"date\"`, whose widget draws its own label"

  attr :native, :boolean,
    default: false,
    doc:
      "`type=\"date\"` only: render the browser's own date input instead of `date_input/1` (a page with no LiveView). Host-wide: `config :phoenix_kit, native_date_inputs: true`"

  attr :password_toggle, :boolean,
    default: false,
    doc:
      "`type=\"password\"` only: an eye button at the end of the field that shows and hides what was typed. It runs in the browser, so it costs no server round trip and survives a re-render. `phoenix_kit.js` hides the password again when its form is sent. Without a field or an `id`, the id is derived from `name`"

  attr :checked, :boolean, doc: "the checked flag for checkbox inputs"
  attr :prompt, :string, default: nil, doc: "the prompt for select inputs"
  attr :options, :list, doc: "the options to pass to Phoenix.HTML.Form.options_for_select/2"
  attr :multiple, :boolean, default: false, doc: "the multiple flag for select inputs"

  attr :rest, :global,
    include: ~w(accept autocomplete capture cols disabled form list max maxlength min minlength
                multiple pattern placeholder readonly required rows size step)

  slot :inner_block

  slot :icon,
    doc:
      "an icon rendered *inside* the field (daisyUI 5 `<label class=\"input\">` wrapper). Size it with `h-[1em] w-[1em] opacity-50` to match daisyUI. A `type=\"date\"` input given an icon stays the browser's date input (the date widget's own buttons fill that place)."

  def input(%{field: %Phoenix.HTML.FormField{} = field} = assigns) do
    assigns
    |> assign(field: nil, id: assigns.id || field.id)
    |> assign(:errors, field_errors(field))
    |> assign_new(:name, fn -> if assigns.multiple, do: field.name <> "[]", else: field.name end)
    |> assign_new(:value, fn -> field.value end)
    |> input()
  end

  # `type="date"` is a `date_input/1` (text in the site's date format, with a
  # clear button and a calendar) unless the call or the host opts out, or the
  # call gives an `:icon`, which the widget has no place for.
  def input(%{type: "date"} = assigns) do
    if assigns[:native] || assigns[:icon] not in [nil, []] ||
         Application.get_env(:phoenix_kit, :native_date_inputs, false) do
      native_input(assigns)
    else
      {own, rest} = Map.split(assigns.rest, [:min, :max, :placeholder])

      assigns =
        assigns
        |> assign(:date_rest, rest |> Map.delete(:size) |> describe_by_hint(assigns))
        |> assign(:date_attrs, own)
        |> assign_new(:value, fn -> nil end)

      ~H"""
      <PhoenixKitWeb.Components.Core.DateInput.date_input
        id={@id}
        name={@name}
        label={@label}
        value={@value}
        errors={@errors}
        class={@class}
        wrapper_class={@wrapper_class}
        min={@date_attrs[:min]}
        max={@date_attrs[:max]}
        placeholder={@date_attrs[:placeholder]}
        html={@date_rest}
      />
      <.field_hint id={@id} hint={@hint} />
      """
    end
  end

  def input(assigns), do: native_input(assigns)

  defp native_input(assigns) do
    assigns = assigns |> with_password_toggle() |> with_draft_skip()
    assigns = assign(assigns, :rest, describe_by_hint(assigns.rest, assigns))

    ~H"""
    <div phx-feedback-for={@name} class={@wrapper_class}>
      <label
        :if={@label && @label != ""}
        class={if @wrap_label, do: "label mb-2 whitespace-normal", else: "label mb-2"}
        for={@id}
      >
        <span class="font-semibold">{@label}</span>
        <%!-- Required marker, rendered by the component so callers don't have to
             append " *" to the label string — a plain string cannot carry the
             error colour, and the hand-rolled markup this component replaced did. --%>
        <span :if={@rest[:required]} class="text-error ml-0.5" aria-hidden="true">*</span>
      </label>
      <.password_toggle_box enabled={@password_toggle} input_id={@id}>
        <%!-- Icon-inside variant: daisyUI 5 puts the `input` class on a <label>
             wrapper so the icon sits inside the field. Focus color comes from
             `focus-within` since the wrapping label never receives focus. --%>
        <label
          :if={@icon != []}
          class={[
            "input w-full transition-colors focus-within:input-primary",
            @errors != [] && "input-error",
            @password_toggle && "pe-11",
            @class
          ]}
        >
          {render_slot(@icon)}
          <input
            type={@type}
            name={@name}
            id={@id}
            value={Phoenix.HTML.Form.normalize_value(@type, @value)}
            class={["grow", @password_toggle && "[&::-ms-reveal]:hidden"]}
            {@rest}
          />
        </label>
        <input
          :if={@icon == []}
          type={@type}
          name={@name}
          id={@id}
          value={Phoenix.HTML.Form.normalize_value(@type, @value)}
          class={[
            "input w-full transition-colors focus:input-primary",
            @errors != [] && "input-error",
            @password_toggle && "pe-11 [&::-ms-reveal]:hidden",
            @class
          ]}
          {@rest}
        />
      </.password_toggle_box>
      <.field_hint id={@id} hint={@hint} />
      <.error :for={msg <- @errors}>{msg}</.error>
    </div>
    """
  end

  defp with_password_toggle(%{type: "password", password_toggle: true} = assigns) do
    assigns
    |> assign(:id, assigns.id || String.replace(to_string(assigns.name), ~r/[^\w-]+/, "_"))
    |> assign(:rest, Map.merge(@revealable_attrs, assigns.rest))
  end

  defp with_password_toggle(assigns), do: assign(assigns, :password_toggle, false)

  # A form draft (`FormDraft`) skips password fields by their type, but a
  # revealed password is `type="text"` until the form is submitted: the
  # marker keeps it out of the draft either way.
  defp with_draft_skip(%{type: "password"} = assigns),
    do: assign(assigns, :rest, Map.put_new(assigns.rest, :"data-draft-skip", true))

  defp with_draft_skip(assigns), do: assigns

  # The button lies over the end of the field, beside its markup and not in it:
  # inside the icon variant's `<label>` its name would join the input's, and
  # the label may not hold a second control anyway.
  attr :enabled, :boolean, required: true
  attr :input_id, :string, default: nil
  slot :inner_block, required: true

  defp password_toggle_box(%{enabled: false} = assigns) do
    ~H"""
    {render_slot(@inner_block)}
    """
  end

  defp password_toggle_box(assigns) do
    ~H"""
    <div class="relative">
      {render_slot(@inner_block)}
      <button
        type="button"
        class="absolute inset-y-0 end-0 flex items-center px-3 cursor-pointer text-base-content/50 hover:text-base-content"
        aria-label={gettext("Show password")}
        aria-pressed="false"
        aria-controls={@input_id}
        data-pk-password-toggle
        phx-click={toggle_password(@input_id)}
      >
        <.icon name="hero-eye" class="w-5 h-5" />
        <.icon name="hero-eye-slash" class="w-5 h-5 hidden" />
      </button>
    </div>
    """
  end

  # JS commands, so the state outlives a patch: the server keeps rendering
  # `type="password"` and LiveView puts these changes back on top of it.
  defp toggle_password(input_id) do
    JS.toggle_attribute({"type", "text", "password"}, to: ~s([id="#{input_id}"]))
    |> JS.toggle_attribute({"aria-pressed", "true", "false"})
    |> JS.toggle_class("hidden", to: {:inner, "span"})
  end

  @doc """
  The translated errors to show under a form field.

  None while LiveView reports the field as untouched. Its `phx-change` (and the
  form recovery after a reconnect) sends `_unused_<field>` next to every input
  the person has not typed in yet, so one keystroke in the email field (or a
  dropped connection) does not paint the empty password field red. A field that
  sends no value at all (a radio group with nothing picked, an empty multiple
  select, a disabled input) gets no marker either: while other fields carry
  markers, the form is still being filled in, and its errors wait too.

  A submit sends no markers, so every error shows then, as do the errors of a
  form that never went through LiveView. `Phoenix.Component.used_input?/1` is
  not used: it hides the errors of a field missing from the params on submit
  too, where the person has to see why the save failed.
  """
  def field_errors(%Phoenix.HTML.FormField{field: field, form: form, errors: errors}) do
    # A `FormField` built by hand may have no form behind it.
    params = if is_struct(form, Phoenix.HTML.Form), do: form.params, else: %{}
    if field_untouched?(params, field), do: [], else: Enum.map(errors, &translate_error/1)
  end

  @doc """
  Whether the person has not touched `field` yet, going by the params of a
  `phx-change` (`changeset.params` or `form.params`). The rule of
  `field_errors/1`, for a template that renders a field's errors itself.
  """
  def field_untouched?(params, field) when is_map(params) do
    key = to_string(field)

    Map.has_key?(params, "_unused_" <> key) or
      (not Map.has_key?(params, key) and Enum.any?(Map.keys(params), &unused_marker?/1))
  end

  def field_untouched?(_params, _field), do: false

  defp unused_marker?("_unused_" <> _), do: true
  defp unused_marker?(_key), do: false

  @doc """
  Translates an error message using gettext.
  """
  def translate_error({msg, opts}) do
    # When using gettext, we typically pass the strings we want
    # to translate as a static argument:
    #
    #     # Translate the number of files with plural rules
    #     dngettext("errors", "1 file", "%{count} files", count)
    #
    # However the error messages in our forms and APIs are generated
    # dynamically, so we need to translate them by calling Gettext
    # with our gettext backend as first argument. Translations are
    # available in the errors.po file (as we use the "errors" domain).
    if count = opts[:count] do
      Gettext.dngettext(PhoenixKitWeb.Gettext, "errors", msg, msg, count, opts)
    else
      Gettext.dgettext(PhoenixKitWeb.Gettext, "errors", msg, opts)
    end
  end

  def translate_error(msg), do: msg
end
