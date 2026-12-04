defmodule PhoenixKit.Modules.Shared.Components.CTA do
  @moduledoc """
  Call-to-action button component.

      <CTA action="/signup">Start free trial</CTA>
      <CTA style="primary" size="lg" action="/signup">Start free trial</CTA>
      <CTA style="banner" title="Ready to try it?" action="/signup">Start free trial</CTA>

  Attributes (all strings, as they come from the markup):

  - `action` — where the button goes. Empty or `"#"`: no link, the button
    does nothing.
  - `style` — `"outline"` (the default), `"primary"`, `"secondary"`,
    `"accent"`, `"soft"`, `"link"` (looks like a link) or `"banner"` (a
    full-width rounded panel holding `title` and a primary button). An
    unknown value is `"outline"`. See `styles/0`.
  - `primary="true"` — the older spelling of `style="primary"`; `style`
    wins when both are given.
  - `size` — `"sm"`, `"md"` (the default) or `"lg"`; anything else is
    `"md"`. See `sizes/0`.
  - `title` — the banner's heading line; ignored by the other styles. A
    banner without one shows the button alone in the panel.

  The content is the button's label.

  Rendered inside a centring block. The button itself shrinks to its content,
  so left in the flow it sits flush against the left margin of the text
  column — which reads as a mistake for something whose whole job is to be
  the one thing you look at.
  """
  use Phoenix.Component

  @styles ~w(outline primary secondary accent soft link banner)
  @sizes ~w(sm md lg)

  @doc "The `style` values the component knows, the default first."
  @spec styles() :: [String.t()]
  def styles, do: @styles

  @doc "The `size` values the component knows; `\"md\"` is the default."
  @spec sizes() :: [String.t()]
  def sizes, do: @sizes

  attr :content, :string, required: true
  attr :attributes, :map, default: %{}
  attr :variant, :string, default: "default"

  def render(assigns) do
    attributes = assigns.attributes
    # Only text is a destination: anything else (a stray map or boolean
    # from hand-written markup) would crash the page or link to itself.
    action =
      case Map.get(attributes, "action") do
        action when is_binary(action) -> String.trim(action)
        _other -> ""
      end

    assigns =
      assigns
      |> assign(:style, style(attributes))
      |> assign(:size, size(attributes))
      |> assign(:title, blank_to_nil(Map.get(attributes, "title")))
      # "#" is not a destination — it is a link to the top of the page. A CTA
      # with nothing to point at should look like a button and do nothing, not
      # silently scroll the reader away from what they were reading.
      |> assign(:action, if(action in ["", "#"], do: nil, else: action))

    ~H"""
    <%= if @style == "banner" do %>
      <div
        class={
          [
            "my-6 rounded-box bg-primary/10 px-6 py-5 flex flex-col sm:flex-row items-center justify-center gap-4 text-center",
            # With a title the two sit at either end; a lone button stays
            # centred rather than flush left.
            @title && "sm:justify-between sm:text-left"
          ]
        }
        data-cta-style="banner"
      >
        <p :if={@title} class="m-0 text-lg sm:text-xl font-semibold text-base-content">
          {@title}
        </p>
        <a
          href={@action}
          class={[
            "btn btn-primary text-primary-content rounded-lg font-semibold transition-all shrink-0",
            size_class(@size)
          ]}
        >
          {@content}
        </a>
      </div>
    <% else %>
      <div class="my-6 text-center" data-cta-style={@style}>
        <a
          href={@action}
          class={[
            "btn rounded-lg font-semibold transition-all",
            size_class(@size),
            style_class(@style)
          ]}
        >
          {@content}
        </a>
      </div>
    <% end %>
    """
  end

  # Case and surrounding spaces are forgiven ("Primary " is primary); an
  # empty value counts as not given, so `primary="true"` still applies.
  defp style(attributes) do
    case normalize(Map.get(attributes, "style")) do
      style when style in @styles ->
        style

      nil ->
        if normalize(Map.get(attributes, "primary")) == "true", do: "primary", else: "outline"

      _unknown ->
        "outline"
    end
  end

  defp size(attributes) do
    case normalize(Map.get(attributes, "size")) do
      size when size in @sizes -> size
      _ -> "md"
    end
  end

  defp normalize(value) when is_binary(value) do
    case value |> String.trim() |> String.downcase() do
      "" -> nil
      normalized -> normalized
    end
  end

  defp normalize(_value), do: nil

  defp blank_to_nil(value) when is_binary(value) do
    if String.trim(value) == "", do: nil, else: value
  end

  defp blank_to_nil(_value), do: nil

  # Literal class strings, so Tailwind's scanner finds every one.
  defp style_class("primary"), do: "btn-primary text-primary-content"
  defp style_class("secondary"), do: "btn-secondary text-secondary-content"
  defp style_class("accent"), do: "btn-accent text-accent-content"
  defp style_class("soft"), do: "btn-soft btn-primary"
  defp style_class("link"), do: "btn-link"
  defp style_class(_outline), do: "btn-outline"

  defp size_class("sm"), do: "btn-sm px-5"
  defp size_class("lg"), do: "btn-lg px-10 py-4"
  defp size_class(_md), do: "px-8 py-3"
end
