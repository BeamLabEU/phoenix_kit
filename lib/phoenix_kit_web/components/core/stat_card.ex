defmodule PhoenixKitWeb.Components.Core.StatCard do
  @moduledoc """
  Provides a statistics card UI component for dashboard metrics.

  This component renders a gradient card with an icon, main statistic value,
  title, and subtitle. Commonly used in admin dashboards to display KPIs
  and real-time statistics.

  `variant="plain"` is the quiet tile for a row of counters on a settings or
  list page: a bordered base-100 box with the title above the value, no
  icon needed. Either variant takes an optional change against the previous
  period (`delta`) and an (i) explanation (`:info`).
  """

  use Phoenix.Component
  use Gettext, backend: PhoenixKitWeb.Gettext

  import PhoenixKitWeb.Components.Core.Icon, only: [icon: 1]

  @doc """
  Renders a statistics card with semantic background color.

  ## Examples

      <.stat_card
        value={@session_stats.total_active}
        title="Active Sessions"
        subtitle="Currently logged in"
      >
        <:icon>
          <.icon name="hero-signal" class="w-6 h-6" />
        </:icon>
      </.stat_card>

      <.stat_card
        color="primary"
        value={@stats.active_users}
        title="Active Users"
        subtitle="Currently online"
      >
        <:icon>
          <.icon name="hero-users" class="w-6 h-6" />
        </:icon>
      </.stat_card>

      <.stat_card
        color="success"
        compact={true}
        value={@stats.total_users}
        title="Total Users"
        subtitle="Registered accounts"
      >
        <:icon>
          <.icon name="hero-check-circle" class="w-5 h-5" />
        </:icon>
      </.stat_card>

  A plain tile with a change and an explanation:

      <.stat_card variant="plain" title={gettext("Visitors")} value="1,204" delta={12.5}>
        <:info>{gettext("Distinct visitors in the period.")}</:info>
      </.stat_card>

      <.stat_card variant="plain" color="primary" title={gettext("Total posts")} value={@total} />

  `delta` is a number, shown signed (`+12.5%`). On a plain tile it is green
  when it moves the good way (`delta_good`, `:up` by default) and red
  otherwise; on the gradient card it keeps the card's text colour, with an
  arrow for the direction. `delta_unit`
  is `:percent` (default), `:pp` (percentage points) or `:none`.
  """
  attr :rounded, :string,
    default: "box",
    values: ["box", "none", "sm", "md", "lg", "xl", "2xl", "3xl", "full"],
    doc:
      "Border radius. Was previously declared but ignored — the class was hardcoded. " <>
        "The values are a fixed list because Tailwind scans SOURCE for literal class " <>
        "names: an interpolated class is invisible to it, so the CSS " <>
        "would simply not exist for anything not already written literally elsewhere."

  attr :compact, :boolean, default: false, doc: "Use compact layout with reduced height"
  attr :value, :any, required: true, doc: "The main statistic value to display"
  attr :title, :string, required: true, doc: "The card title text"
  attr :subtitle, :string, default: nil, doc: "The smaller descriptive text (optional)"

  attr :variant, :string,
    default: "gradient",
    values: ["gradient", "plain"],
    doc:
      "`gradient` is the coloured card; `plain` a bordered base-100 tile whose `color`, when given, colours the value."

  attr :color, :string,
    default: nil,
    values: [
      nil,
      "info",
      "primary",
      "success",
      "secondary",
      "warning",
      "error",
      "accent",
      "neutral"
    ],
    doc:
      "Background color theme (info, primary, success, secondary, warning, error, accent, neutral). The gradient card defaults to info; a plain tile colours its value with it."

  attr :delta, :any,
    default: nil,
    doc: "Change against the previous period, a number (`12.5`, `-3`). Hidden when nil."

  attr :delta_good, :atom,
    default: :up,
    values: [:up, :down],
    doc: "Which direction is good news: `:down` for errors, bounce rate, cost."

  attr :delta_unit, :atom,
    default: :percent,
    values: [:percent, :pp, :none],
    doc: "How `delta` reads: `+12.5%`, `+1.2 pp` (percentage points) or a bare `+3`."

  attr :value_color, :string,
    default: nil,
    doc:
      "Optional CSS color for the value itself — for values whose color IS information " <>
        "(a price colored by cheapness, a temperature by severity). E.g. \"hsl(140 85% 55%)\". " <>
        "Any `;` is stripped so the value cannot append further declarations; every " <>
        "legitimate colour syntax (hsl/oklch/var/color-mix) is unaffected."

  attr :navigate, :string,
    default: nil,
    doc:
      "Optional destination. When set the whole card becomes a link to the report behind " <>
        "the number — a statistic a reader cannot drill into is a dead end. Pass a path " <>
        "already built through `PhoenixKit.Utils.Routes.path/1`; only pass one when a real " <>
        "report exists, since a link to a list that does not contain the counted rows is " <>
        "worse than no link."

  attr :info_align, :string,
    default: "start",
    values: ["start", "end"],
    doc:
      "Which edge of the (i) the explanation lines up with: `end` opens it leftward, for a card at the right of the page."

  slot :icon, doc: "Icon to display in the card header (optional)"

  slot :info,
    doc:
      "An explanation behind an (i) button beside the title (optional). Not shown on a card with `navigate`: a button cannot sit inside the link."

  def stat_card(assigns) do
    ~H"""
    <%= if @navigate do %>
      <.link
        navigate={@navigate}
        class="block focus:outline-none focus-visible:ring-2 focus-visible:ring-primary rounded-box"
      >
        <.stat_card_body {assigns} />
      </.link>
    <% else %>
      <.stat_card_body {assigns} />
    <% end %>
    """
  end

  attr :rounded, :string, default: "box"
  attr :compact, :boolean, default: false
  attr :value, :any, required: true
  attr :title, :string, required: true
  attr :subtitle, :string, default: nil
  attr :variant, :string, default: "gradient"
  attr :color, :string, default: nil
  attr :value_color, :string, default: nil
  attr :navigate, :string, default: nil
  attr :delta, :any, default: nil
  attr :delta_good, :atom, default: :up
  attr :delta_unit, :atom, default: :percent
  attr :info_align, :string, default: "start"
  slot :icon
  slot :info

  defp stat_card_body(%{variant: "plain"} = assigns) do
    assigns = assign(assigns, :info?, info?(assigns))

    ~H"""
    <div class={[
      "border border-base-300 bg-base-100",
      rounded_class(@rounded),
      @navigate && "hover:border-primary/50 transition-colors cursor-pointer",
      if(@compact, do: "p-3", else: "p-4")
    ]}>
      <div class="flex items-center gap-2">
        <span :if={@icon != []} class="text-base-content/50 shrink-0">{render_slot(@icon)}</span>
        <span class="text-xs uppercase tracking-wide text-base-content/60">{@title}</span>
        <.stat_info :if={@info?} info={@info} align={@info_align} />
      </div>
      <div class="mt-1 flex items-baseline gap-2 flex-wrap">
        <span
          class={["text-2xl font-bold tabular-nums", plain_value_class(@color)]}
          {value_style(@value_color)}
        >
          {@value}
        </span>
        <.stat_delta delta={@delta} good={@delta_good} unit={@delta_unit} />
      </div>
      <div :if={@subtitle} class="text-xs text-base-content/60 mt-1">{@subtitle}</div>
    </div>
    """
  end

  defp stat_card_body(assigns) do
    assigns = assign(assigns, :info?, info?(assigns))

    ~H"""
    <div class={
      [
        color_classes(@color),
        rounded_class(@rounded),
        "shadow-xl hover:shadow-2xl transition-all duration-300 transform hover:scale-105",
        # The card's transform is a stacking context: lift it while its tip is
        # open, or the next card paints over the tip.
        @info? && "relative hover:z-30 focus-within:z-30",
        @navigate && "cursor-pointer",
        if(@compact, do: "p-4", else: "p-6")
      ]
    }>
      <%= if @compact do %>
        <%!-- Compact horizontal layout --%>
        <div class="flex items-center gap-3">
          <div :if={@icon != []} class="p-2 bg-white/20 rounded-box flex-shrink-0">
            {render_slot(@icon)}
          </div>
          <div class="flex-1">
            <div class="text-2xl font-bold mb-1" {value_style(@value_color)}>
              {@value}
            </div>
            <.stat_delta delta={@delta} good={@delta_good} unit={@delta_unit} on_color />
            <div :if={!@info?} class="opacity-90 font-medium text-sm">{@title}</div>
            <%!-- The tip stays out of the title's opacity, or it shows through. --%>
            <div :if={@info?} class="font-medium text-sm">
              <span class="opacity-90">{@title}</span><.stat_info info={@info} align={@info_align} />
            </div>
            <div :if={@subtitle} class="opacity-70 text-xs">{@subtitle}</div>
          </div>
        </div>
      <% else %>
        <%!-- Original vertical layout --%>
        <div :if={@icon != []} class="flex items-center justify-between mb-4">
          <div class="p-2 bg-white/20 rounded-box">
            {render_slot(@icon)}
          </div>
        </div>
        <div class="text-3xl font-bold mb-2" {value_style(@value_color)}>
          {@value}
        </div>
        <.stat_delta delta={@delta} good={@delta_good} unit={@delta_unit} on_color />
        <div :if={!@info?} class="opacity-90 font-medium">{@title}</div>
        <div :if={@info?} class="font-medium">
          <span class="opacity-90">{@title}</span><.stat_info info={@info} align={@info_align} />
        </div>
        <div :if={@subtitle} class="opacity-70 text-xs mt-1">
          {@subtitle}
        </div>
      <% end %>
    </div>
    """
  end

  # The (i) shows when there is an explanation and the card is no link.
  defp info?(%{info: [_ | _], navigate: nil}), do: true
  defp info?(_assigns), do: false

  attr :delta, :any, required: true
  attr :good, :atom, required: true
  attr :unit, :atom, required: true
  attr :on_color, :boolean, default: false

  # The change against the previous period. On the gradient card the text
  # takes the card's own content colour (a green on a green card would
  # vanish) and only an arrow says which way it went.
  defp stat_delta(assigns) do
    delta = normalize_delta(assigns.delta)

    assigns =
      assigns
      |> assign(:delta, delta)
      |> assign(:tone, delta_tone(delta, assigns.good))

    ~H"""
    <span
      :if={is_number(@delta)}
      class={[
        "text-xs font-medium tabular-nums",
        if(@on_color, do: "inline-block opacity-90 mb-1", else: delta_class(@tone))
      ]}
    >
      <.icon
        :if={@on_color and @tone != :flat and @delta > 0}
        name="hero-arrow-trending-up"
        class="w-3 h-3"
      />
      <.icon
        :if={@on_color and @tone != :flat and @delta < 0}
        name="hero-arrow-trending-down"
        class="w-3 h-3"
      />
      {format_delta(@delta, @unit)}
    </span>
    """
  end

  attr :info, :list, required: true
  attr :align, :string, default: "start"

  # An (i) that opens the explanation on hover or keyboard focus (daisyUI's
  # dropdown: CSS only, no hook).
  defp stat_info(assigns) do
    ~H"""
    <span class={[
      "dropdown dropdown-hover dropdown-bottom align-middle ml-1",
      @align == "end" && "dropdown-end"
    ]}>
      <button
        type="button"
        class="inline-flex items-center align-middle opacity-60 hover:opacity-100 focus:opacity-100 cursor-help"
        aria-label={gettext("More information")}
      >
        <.icon name="hero-information-circle" class="w-4 h-4" />
      </button>
      <span
        tabindex="-1"
        class="dropdown-content block z-20 w-64 rounded-box bg-base-100 text-base-content shadow-lg border border-base-300 p-3 text-sm font-normal normal-case tracking-normal"
      >
        {render_slot(@info)}
      </span>
    </span>
    """
  end

  @doc false
  # `+12.5%`, `−3 pp`, `+4`: signed, one decimal for a fraction, a true
  # minus sign. Zero reads `0%` with no sign.
  @spec format_delta(number(), :percent | :pp | :none) :: String.t()
  def format_delta(delta, unit) do
    digits = delta_number(abs(delta))

    # The sign follows what is shown: -0.04 rounds to "0", which takes none.
    sign =
      cond do
        digits == "0" -> ""
        delta > 0 -> "+"
        true -> "−"
      end

    number = sign <> digits

    case unit do
      :percent -> number <> "%"
      :pp -> gettext("%{delta} pp", delta: number)
      _ -> number
    end
  end

  defp delta_number(n) when is_integer(n), do: Integer.to_string(n)

  defp delta_number(n) when is_float(n) do
    rounded = Float.round(n, 1)

    if rounded == Float.round(rounded),
      do: rounded |> trunc() |> Integer.to_string(),
      else: :erlang.float_to_binary(rounded, decimals: 1)
  end

  defp normalize_delta(n) when is_number(n), do: n

  defp normalize_delta(%Decimal{} = d) do
    if Decimal.nan?(d) or Decimal.inf?(d), do: nil, else: Decimal.to_float(d)
  end

  defp normalize_delta(_other), do: nil

  defp delta_tone(delta, _good) when not is_number(delta), do: :flat
  # Below what one decimal shows, it reads "0%": no colour either.
  defp delta_tone(delta, _good) when abs(delta) < 0.05, do: :flat
  defp delta_tone(delta, :down), do: if(delta < 0, do: :good, else: :bad)
  defp delta_tone(delta, _up), do: if(delta > 0, do: :good, else: :bad)

  defp delta_class(:good), do: "text-success"
  defp delta_class(:bad), do: "text-error"
  defp delta_class(_flat), do: "text-base-content/60"

  # A plain tile's value in the theme colour asked for; none by default.
  defp plain_value_class("info"), do: "text-info"
  defp plain_value_class("primary"), do: "text-primary"
  defp plain_value_class("success"), do: "text-success"
  defp plain_value_class("secondary"), do: "text-secondary"
  defp plain_value_class("warning"), do: "text-warning"
  defp plain_value_class("error"), do: "text-error"
  defp plain_value_class("accent"), do: "text-accent"
  defp plain_value_class("neutral"), do: "text-neutral"
  defp plain_value_class(_), do: nil

  # Written out in full so Tailwind's content scanner can see every one of
  # them. Interpolating the token produces a class that exists in the markup
  # but never in the stylesheet.
  defp rounded_class("box"), do: "rounded-box"
  defp rounded_class("none"), do: "rounded-none"
  defp rounded_class("sm"), do: "rounded-sm"
  defp rounded_class("md"), do: "rounded-md"
  defp rounded_class("lg"), do: "rounded-lg"
  defp rounded_class("xl"), do: "rounded-xl"
  defp rounded_class("2xl"), do: "rounded-2xl"
  defp rounded_class("3xl"), do: "rounded-3xl"
  defp rounded_class("full"), do: "rounded-full"
  defp rounded_class(_), do: "rounded-box"

  # Color class helpers
  defp color_classes("info"), do: "bg-info text-info-content"
  defp color_classes("primary"), do: "bg-primary text-primary-content"
  defp color_classes("success"), do: "bg-success text-success-content"
  defp color_classes("secondary"), do: "bg-secondary text-secondary-content"
  defp color_classes("warning"), do: "bg-warning text-warning-content"
  defp color_classes("error"), do: "bg-error text-error-content"
  defp color_classes("accent"), do: "bg-accent text-accent-content"
  defp color_classes("neutral"), do: "bg-neutral text-neutral-content"
  defp color_classes(_), do: "bg-info text-info-content"

  # Returned as a spreadable attribute list rather than a `style={...}` value:
  # HEEx renders a nil attribute value as `style=""` instead of dropping it, so
  # every unstyled card carried an empty attribute.
  #
  # The colour is usually computed (a price coloured by cheapness), so it is
  # kept to a single declaration — one stray `;` would otherwise let the value
  # write arbitrary CSS onto the element. Colour functions contain no
  # semicolons, so hsl()/oklch()/var()/color-mix() pass through untouched.
  defp value_style(nil), do: []

  defp value_style(color) do
    case color |> to_string() |> String.replace(";", "") |> String.trim() do
      "" -> []
      clean -> [style: "color: " <> clean]
    end
  end
end
