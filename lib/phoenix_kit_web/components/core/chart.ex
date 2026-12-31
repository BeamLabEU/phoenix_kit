defmodule PhoenixKitWeb.Components.Core.Chart do
  @moduledoc """
  Server-rendered SVG chart primitives — no JavaScript, no external
  libraries. Charts re-render whenever LiveView assigns change, so they
  are live by construction. (They snap rather than tween: SVG geometry
  attributes are not CSS-transitionable.)

  All charts draw in `currentColor`: set a text colour on the component
  (`class="text-primary"`) and stroke, fill and gradient all follow it in
  light and dark themes.

  ## Sizing

  Each chart fills its container. The SVG uses `preserveAspectRatio="none"`,
  so it stretches to whatever box you give it while strokes stay crisp via
  `vector-effect="non-scaling-stroke"`. **Give the wrapper a height** —
  otherwise you inherit the viewBox's intrinsic ratio, which is rarely what
  you want:

      <div class="h-48 w-full">
        <.line_chart id="p" data={@points} class="text-primary" />
      </div>

  Heavy stretching still distorts anything measured in user space: dash
  patterns and the bars' rounded corners. Strokes are protected; those are
  not.

  ## Data

  Values are plain numbers — callers map their domain (time, money, watts)
  to x/y first, which is what keeps these primitives generic: a price
  curve, a CPU graph and a signup funnel are all just `{x, y}` pairs.

  Points may be `{x, y}` tuples or `%{x: x, y: y}` maps, and `Decimal`
  values are converted automatically (money and metrics arrive that way
  from Ecto). Points that aren't numeric are dropped rather than crashing
  the page; if nothing usable is left, the `:empty` slot renders.

  Series are sorted by x, so out-of-order data plots correctly instead of
  zigzagging.

  Origin: extracted from NordSwitch's live price charts; also intended as
  the drawing layer for `phoenix_kit_dashboards` widgets.
  """

  use Phoenix.Component

  require Logger

  alias PhoenixKitWeb.Components.Core.ChartScale

  # `bar_chart`'s `y_axis` draws at most this many steps.
  @max_y_ticks 20

  @doc """
  A line chart for a numeric series, optionally filled.

  ## Examples

      <%!-- a day of prices: x = minute of day, y = EUR/MWh --%>
      <.line_chart
        id="price-day"
        data={Enum.map(@slots, &{minute_of_day(&1.starts_at), &1.eur_mwh})}
        x_domain={{0, 1440}}
        step
        marker_x={minute_of_day(@now)}
        aria_label="Electricity price today"
        class="text-primary"
      />

      <%!-- a bare line, auto domains --%>
      <.line_chart id="signups" data={@signups} area={false} />

      <%!-- hover readout: native tooltips, no JavaScript --%>
      <.line_chart
        id="price-today"
        data={Enum.map(@slots, &{minute_of_day(&1.starts_at), &1.eur_kwh})}
        x_domain={{0, 1440}}
        step
        hover
        value_format={&"€\#{&1}/kWh"}
        x_format={&clock_label/1}
      />

  ## Crosshair readout

  `hover={:crosshair}` swaps the native tooltips for a crosshair that
  snaps to the datum under the pointer (the slot, with `step`) and a
  readout beside it: the x (`x_format`), the value (`value_format`), an
  optional note of your own (`point_note`, which is handed the point's rank
  in the series), and which `rows` are active at that x — the pairing
  `chart_lanes/1` implies:

      <.line_chart
        id="price-today"
        data={@points}
        x_domain={{0, 1440}}
        step
        hover={:crosshair}
        value_format={&"€\#{&1}/kWh"}
        x_format={&clock_label/1}
        point_note={&"\#{ordinal(&1.rank)} cheapest of \#{&1.count}"}
        rows={[%{label: "Boiler", color: "var(--color-warning)", bands: [{360, 420}]}]}
      />

  Everything the readout says is computed here, on the server; the
  `PkChartCrosshair` hook (shipped in `phoenix_kit.js`) only places it. The
  native per-point tooltips are still rendered underneath, so a page whose
  JavaScript has not loaded keeps the plain readout; the hook turns them
  off when it mounts.

  The chart takes focus: ArrowLeft / ArrowRight step through the points,
  Home / End jump to the ends, Escape hides the readout, and each reading is
  announced through a polite live region. On a touch screen a tap shows the
  readout and leaves it up until a tap elsewhere; a vertical swipe still
  scrolls the page, a horizontal drag scrubs.

  `x_format` gets the plotted NUMBER, never the struct it came from — a
  time axis formats back from the number it plotted (`clock_label(810)` →
  `"13:30"` here), since a `DateTime` x is not a point and is dropped.

  With `step` each point holds its y until the next x (right-open steps —
  the correct reading for slot/interval data like prices). `marker_x`
  draws a dashed vertical "now" line. Domains default to the data's
  min/max, y padded by 10%; a reversed domain is normalised.
  """
  attr :id, :string, required: true, doc: "Unique id (namespaces the SVG gradient defs)"

  attr :data, :list,
    required: true,
    doc: "Points as {x, y} tuples or %{x: _, y: _} maps. Non-numeric points are dropped."

  attr :step, :boolean, default: false, doc: "Step interpolation (interval data)"
  attr :area, :boolean, default: true, doc: "Fill a gradient area under the line"
  attr :x_domain, :any, default: nil, doc: "{min, max} for x, or nil to fit data"
  attr :y_domain, :any, default: nil, doc: "{min, max} for y, or nil to fit data (10% padded)"
  attr :marker_x, :any, default: nil, doc: "x position for a dashed vertical marker, or nil"

  attr :y_invert, :boolean,
    default: false,
    doc:
      "Flip the y axis so SMALLER values plot higher. For rank-like data " <>
        "(search position, race place, leaderboard) where 1 is the best " <>
        "result and belongs at the top. Without it callers had to negate " <>
        "their own values, which flips the sign of every domain and marker " <>
        "they pass too."

  attr :hover, :any,
    default: false,
    values: [false, true, :native, :crosshair],
    doc:
      "`true` (or `:native`) adds a hover readout: an invisible band per data point, spanning the " <>
        "stretch of x the point stands for (its step with `step`, otherwise " <>
        "half-way to each neighbour), with a native tooltip. No JavaScript. Each " <>
        "band also carries `data-x` / `data-y` with the raw values, so a host's " <>
        "own hook (a crosshair, a richer popover) can snap to points without " <>
        "reverse-engineering the stretched SVG. `:crosshair` adds a snapping " <>
        "crosshair and a richer readout on top (see \"Crosshair readout\")."

  attr :point_note, :any,
    default: nil,
    doc:
      "With `hover={:crosshair}`: 1-arity fun given `%{x, y, index, rank, count}` " <>
        "returning an extra line for the readout (or `nil`). `rank` is the point's " <>
        "1-based place with the series sorted ascending by y (ties share a " <>
        "place), `count` the number of points, `index` its position by x."

  attr :rows, :list,
    default: [],
    doc:
      "With `hover={:crosshair}`: things that run over stretches of x, as " <>
        "`%{label: _, color: _, bands: [{from, to}]}` (bands right-open, in " <>
        "the same units as x; `color` any CSS colour). The readout lists the " <>
        "rows active at the hovered x, in the order given."

  attr :value_format, :any,
    default: nil,
    doc:
      "With `hover`: 1-arity fun formatting a y value for the tooltip. It " <>
        "receives the NUMBER. Defaults to a compact numeric rendering, as in `bar_chart/1`."

  attr :x_format, :any,
    default: nil,
    doc:
      "With `hover`: 1-arity fun formatting an x value; when given, the tooltip " <>
        "reads `\"<x>: <y>\"` (a time slot and its price, say). Like " <>
        "`value_format` it receives the NUMBER that was plotted — map it back " <>
        "yourself (minutes of the day to a clock time, say)."

  attr :width, :integer, default: 960, doc: "viewBox width (the SVG scales to its container)"
  attr :height, :integer, default: 240, doc: "viewBox height"
  attr :gridlines, :integer, default: 3, doc: "Number of horizontal gridlines (0 disables)"
  attr :class, :any, default: nil, doc: "Classes for the wrapper (set text-* for colour)"

  attr :aria_label, :string,
    default: nil,
    doc:
      "Accessible name. `role=\"img\"` without one is an unlabelled graphic to a " <>
        "screen reader; pass what the chart shows. Unlabelled charts are marked decorative."

  attr :rest, :global, doc: "Extra attributes for the wrapper"

  slot :empty, doc: "Rendered instead of the SVG when there is no usable data"

  def line_chart(assigns) do
    assigns = assign(assigns, :geometry, line_geometry(assigns))

    ~H"""
    <div
      class={[
        "pk-chart w-full h-full",
        @hover == :crosshair &&
          "relative touch-pan-y focus-visible:outline-2 focus-visible:outline-offset-2",
        @class
      ]}
      data-pk-crosshair={@hover == :crosshair && @geometry && "true"}
      tabindex={@hover == :crosshair && @geometry && "0"}
      role={@hover == :crosshair && @geometry && "group"}
      aria-label={@hover == :crosshair && @geometry && @aria_label}
      {@rest}
    >
      <svg
        :if={@geometry}
        viewBox={"0 0 #{@width} #{@height}"}
        preserveAspectRatio="none"
        class="w-full h-full block"
        role="img"
        aria-label={@aria_label}
        aria-hidden={is_nil(@aria_label) && "true"}
      >
        <title :if={@aria_label}>{@aria_label}</title>
        <defs>
          <linearGradient id={"#{@id}-fill"} x1="0" y1="0" x2="0" y2="1">
            <stop offset="0%" stop-color="currentColor" stop-opacity="0.35" />
            <stop offset="100%" stop-color="currentColor" stop-opacity="0.02" />
          </linearGradient>
        </defs>

        <line
          :for={y <- @geometry.gridlines}
          x1="0"
          y1={y}
          x2={@width}
          y2={y}
          stroke="currentColor"
          stroke-opacity="0.08"
          stroke-width="1"
          vector-effect="non-scaling-stroke"
        />

        <path :if={@area} d={@geometry.area_path} fill={"url(##{@id}-fill)"} />

        <path
          d={@geometry.line_path}
          fill="none"
          stroke="currentColor"
          stroke-width="2.5"
          stroke-linejoin="round"
          vector-effect="non-scaling-stroke"
        />

        <circle
          :if={@geometry.dot}
          cx={@geometry.dot.x}
          cy={@geometry.dot.y}
          r="3"
          fill="currentColor"
          vector-effect="non-scaling-stroke"
        />

        <line
          :if={@geometry.marker_x}
          x1={@geometry.marker_x}
          y1="0"
          x2={@geometry.marker_x}
          y2={@height}
          stroke="currentColor"
          stroke-opacity="0.6"
          stroke-width="1.5"
          stroke-dasharray="4 4"
          vector-effect="non-scaling-stroke"
        />

        <%!-- Hover bands last, so they sit on top. `fill="transparent"`, not
             "none": an unfilled shape takes no pointer events, and the
             tooltip would never show. --%>
        <rect
          :for={band <- @geometry.hover_bands}
          x={band.x}
          y="0"
          width={band.w}
          height={@height}
          fill="transparent"
          data-x={band.raw_x}
          data-y={band.raw_y}
        >
          <title>{band.title}</title>
        </rect>
      </svg>

      <%!-- The crosshair layer. `phx-update="ignore"` keeps the hook's
           placement across patches; its own attributes (the payload) still
           update. It never takes pointer events: the hook listens on the
           wrapper. --%>
      <div
        :if={@hover == :crosshair && @geometry}
        id={"#{@id}-crosshair"}
        phx-hook="PkChartCrosshair"
        phx-update="ignore"
        data-points={Phoenix.json_library().encode!(@geometry.crosshair)}
        class="absolute inset-0 pointer-events-none"
      >
        <div data-crosshair-live aria-live="polite" class="sr-only"></div>
        <div
          data-crosshair-line
          aria-hidden="true"
          hidden
          class="absolute top-0 bottom-0 w-px -translate-x-1/2 bg-current opacity-50"
        >
        </div>
        <div
          data-crosshair-dot
          aria-hidden="true"
          hidden
          class="absolute w-2.5 h-2.5 -translate-x-1/2 -translate-y-1/2 rounded-full bg-current ring-2 ring-base-100"
        >
        </div>
        <div
          data-crosshair-tip
          aria-hidden="true"
          hidden
          class="absolute top-1 z-10 min-w-max max-w-64 rounded-box border border-base-300 bg-base-100 px-2.5 py-1.5 text-xs text-base-content shadow-md"
        >
        </div>
      </div>

      <div :if={!@geometry}>{render_slot(@empty)}</div>
    </div>
    """
  end

  @doc """
  A minimal inline sparkline for a list of values.

  ## Examples

      <.sparkline values={Enum.map(@upcoming, & &1.eur_mwh)} class="w-full h-12 text-info" />

  A single value draws a flat line rather than nothing — one sample is a
  real state, and an empty box reads as a rendering bug.
  """
  attr :values, :list, required: true, doc: "Numbers, in order. Non-numeric values are dropped."
  attr :width, :integer, default: 200, doc: "viewBox width"
  attr :height, :integer, default: 48, doc: "viewBox height"

  attr :y_invert, :boolean,
    default: false,
    doc: "Flip the y axis so SMALLER values plot higher — rank-like data."

  attr :class, :any, default: nil, doc: "Classes for the wrapper (set text-* for colour)"

  attr :aria_label, :string,
    default: nil,
    doc: "Accessible name. Left unset the sparkline is marked decorative."

  attr :rest, :global, doc: "Extra attributes for the wrapper"

  slot :empty, doc: "Rendered instead of the SVG when there is no usable data"

  def sparkline(assigns) do
    assigns = assign(assigns, :points, sparkline_points(assigns))

    ~H"""
    <div class={["pk-chart", @class]} {@rest}>
      <svg
        :if={@points}
        viewBox={"0 0 #{@width} #{@height}"}
        preserveAspectRatio="none"
        class="w-full h-full block"
        role="img"
        aria-label={@aria_label}
        aria-hidden={is_nil(@aria_label) && "true"}
      >
        <title :if={@aria_label}>{@aria_label}</title>
        <polyline
          points={@points}
          fill="none"
          stroke="currentColor"
          stroke-width="2"
          stroke-linejoin="round"
          vector-effect="non-scaling-stroke"
        />
      </svg>

      <div :if={!@points}>{render_slot(@empty)}</div>
    </div>
    """
  end

  @doc """
  A vertical bar chart, measured from a zero baseline.

  ## Examples

      <.bar_chart
        id="daily-kwh"
        data={Enum.map(@days, &%{label: &1.date, value: &1.kwh})}
        aria_label="Daily consumption"
        class="text-secondary"
      />

  Bars carry a native `<title>`, so hovering one shows its label and value
  with no JS. Negative values hang below the baseline instead of
  disappearing. A datum may set `class:` to colour one bar differently
  (`%{label: "Fri", value: 22, class: "text-error"}`).

  ## Stacked bars

  A datum with `parts:` is drawn as one bar of several segments, bottom to
  top in the order given — hours per day by person, spend per month by
  category. Each part is `%{value: number, class: string, label: term}`;
  the bar's height is the sum of its parts, and its tooltip lists them.

      <.bar_chart
        id="hours"
        y_max={480}
        data={[
          %{label: "Mon", parts: [
            %{label: "Ada", value: 120, class: "text-primary"},
            %{label: "Bot", value: 300, class: "text-secondary"}
          ]}
        ]}
      />

  A part with a value of zero or less, or one that is not a number, is
  left out. `y_max` fixes the top of the scale (a round figure the page
  also prints beside its own axis); without it the tallest bar touches the
  top.

  ## Readout, axes and keyboard

  Four options, each off by default, turn the bare bars into a trend chart.
  Labels and figures are HTML beside the SVG, never `<text>` inside it, so
  the stretched viewBox cannot distort them.

      <div class="h-48">
        <.bar_chart
          id="daily-views"
          data={Enum.map(@days, &%{label: &1.date, value: &1.views})}
          hover={:overlay}
          focusable
          x_labels={:auto}
          x_format={&Calendar.strftime(&1, "%-d.%m")}
          y_axis
          aria_label="Page views per day"
          class="text-primary"
        />
      </div>

  - `hover={:overlay}` lays one column per bar over the chart, its whole
    height, so hovering anywhere above a bar (an empty one with a value of
    zero included) shows its label and value at once, in a CSS tooltip with
    no browser delay and no JavaScript. The bars' native `<title>`s are
    dropped, so no second tooltip follows; each column is a list item named
    with its label and value for a screen reader instead.
  - `focusable` makes every bar with a non-zero value a Tab stop that shows
    the same readout on keyboard focus (empty bars are skipped, so a month of
    days is not thirty stops). It brings the columns with it, with or without
    `hover={:overlay}`.
  - `x_labels` writes labels under the bars, each centred under its own bar:
    `:auto` names about `x_ticks` of them (7 by default), counted from the
    last bar so the latest is always named; a list gives one label per bar
    (`nil` for none). `x_format` formats each label term for the axis (a
    `Date` to `"2.01"`), while the readout keeps the label as given.
    `show_labels` is the older "every label, truncated" row and is ignored
    when `x_labels` is set.
  - `y_axis` puts the scale on round steps (`0, 5, 10, 15` — about `y_ticks`
    of them, whole numbers while every value is), with a figure per step to
    the left and a gridline across, the zero line solid. The top is the
    tallest bar (or `y_max`) rounded up to a whole step. `y_format` formats
    the figures (default: `value_format`, then the compact rendering).
  """
  attr :id, :string, required: true, doc: "Unique id (applied to the SVG element)"

  attr :data, :list,
    required: true,
    doc:
      "List of %{label: term, value: number, class: optional_string}, or — stacked — " <>
        "%{label: term, parts: [%{value: number, class: string, label: term}]}"

  attr :width, :integer, default: 960
  attr :height, :integer, default: 200
  attr :show_labels, :boolean, default: false, doc: "Render labels beneath the bars"

  attr :y_max, :any,
    default: nil,
    doc: "The value at the top of the scale. Default: the tallest bar."

  attr :baseline, :boolean,
    default: true,
    doc: "Draw the zero line when any value is negative (its position is not otherwise implied)"

  attr :class, :any, default: nil, doc: "Classes for the wrapper (set text-* for colour)"

  attr :aria_label, :string, default: nil, doc: "Accessible name for the chart"

  attr :value_format, :any,
    default: nil,
    doc:
      "1-arity fun formatting a value for its tooltip. No generic chart can infer " <>
        "units or locale, so pass your own. It receives the NUMBER, not your " <>
        "original struct — non-numeric values are dropped before this runs — so " <>
        "write `&\"$\#{&1}\"`, not `&Money.to_string/1`. Defaults to a compact " <>
        "numeric rendering."

  attr :hover, :atom,
    default: :native,
    values: [:native, :overlay],
    doc:
      "`:native` (the bars' SVG `<title>`s) or `:overlay` (an instant HTML readout over " <>
        "each bar's whole column, empty bars included). Any other value keeps the native " <>
        "titles, so a `hover` shared with `line_chart` (where `true` is the idiom) loses " <>
        "nothing."

  attr :focusable, :boolean,
    default: false,
    doc: "A Tab stop per non-empty bar, showing its readout on keyboard focus"

  attr :x_labels, :any,
    default: nil,
    doc:
      "Labels under the bars: `:auto` (about `x_ticks` of the bars' labels, the last " <>
        "always named) or a list with one label per bar (`nil` for none)"

  attr :x_ticks, :integer, default: 7, doc: "How many labels `x_labels={:auto}` aims for"

  attr :x_format, :any,
    default: nil,
    doc: "1-arity fun formatting a label term for the axis under the bars"

  attr :y_axis, :boolean,
    default: false,
    doc: "A scale on round steps with a figure per step and gridlines"

  attr :y_ticks, :integer,
    default: 4,
    doc: "About how many steps `y_axis` divides the scale into (1 to #{@max_y_ticks})"

  attr :y_format, :any,
    default: nil,
    doc: "1-arity fun formatting the scale's figures (default: `value_format`)"

  attr :rest, :global, doc: "Extra attributes for the wrapper"

  slot :empty, doc: "Rendered instead of the SVG when there is no usable data"

  def bar_chart(assigns) do
    assigns = assign(assigns, :geometry, bar_geometry(assigns))

    if enhanced_bars?(assigns),
      do: enhanced_bar_chart(assigns),
      else: plain_bar_chart(assigns)
  end

  # Any of the readout / axis options. Without one the chart renders exactly
  # the markup it always did, from its own template.
  defp enhanced_bars?(assigns) do
    assigns.hover == :overlay or assigns.focusable or not is_nil(assigns.x_labels) or
      assigns.y_axis
  end

  defp plain_bar_chart(assigns) do
    ~H"""
    <div class={["pk-chart w-full h-full flex flex-col", @class]} {@rest}>
      <svg
        :if={@geometry}
        id={@id}
        viewBox={"0 0 #{@width} #{@height}"}
        preserveAspectRatio="none"
        class="w-full flex-1 min-h-0 block"
        role="img"
        aria-label={@aria_label}
        aria-hidden={is_nil(@aria_label) && "true"}
      >
        <title :if={@aria_label}>{@aria_label}</title>

        <line
          :if={@baseline && @geometry.show_baseline?}
          x1="0"
          y1={@geometry.baseline}
          x2={@width}
          y2={@geometry.baseline}
          stroke="currentColor"
          stroke-opacity="0.25"
          stroke-width="1"
          vector-effect="non-scaling-stroke"
        />

        <%= for bar <- @geometry.bars do %>
          <rect
            :if={bar.segments == []}
            x={bar.x}
            y={bar.y}
            width={bar.w}
            height={bar.h}
            rx="2"
            fill="currentColor"
            fill-opacity="0.75"
            class={bar.class}
          >
            <title>{bar.title}</title>
          </rect>
          <%!-- A stacked bar: one group (one tooltip), a rect per part. --%>
          <g :if={bar.segments != []}>
            <title>{bar.title}</title>
            <rect
              :for={seg <- bar.segments}
              x={bar.x}
              y={seg.y}
              width={bar.w}
              height={seg.h}
              fill="currentColor"
              class={seg.class}
            />
          </g>
        <% end %>
      </svg>

      <div :if={@geometry && @show_labels} class="flex text-xs opacity-60 font-mono mt-1 shrink-0">
        <%!-- Each label owns exactly its bar's slot so it stays under the bar.
             `justify-between` drifted: it pinned the first and last labels to
             the container edges while the bars sit at slot centres. --%>
        <span
          :for={bar <- @geometry.bars}
          class="text-center truncate px-0.5"
          style={"width: #{@geometry.slot_percent}%"}
        >
          {bar.label}
        </span>
      </div>

      <div :if={!@geometry}>{render_slot(@empty)}</div>
    </div>
    """
  end

  # The readout / axis variant: the SVG keeps drawing the bars, and every
  # word and figure is HTML laid over or beside it. The plot area is one
  # positioned box, so gridlines, bars and columns share its percentages.
  defp enhanced_bar_chart(assigns) do
    columns? = assigns.hover == :overlay or assigns.focusable

    assigns =
      assign(assigns,
        columns?: columns?,
        x_ticks_row: x_tick_labels(assigns),
        y_scale: assigns.geometry && assigns.y_axis && y_scale_labels(assigns)
      )

    ~H"""
    <div
      class={["pk-chart w-full h-full flex flex-col", @class]}
      role={@columns? && "group"}
      aria-label={@columns? && @aria_label}
      {@rest}
    >
      <div :if={@geometry} class="flex flex-1 min-h-0 gap-2">
        <div
          :if={@y_scale}
          class="relative w-10 shrink-0 text-[11px] leading-none text-base-content/60 tabular-nums"
          aria-hidden="true"
        >
          <span
            :for={tick <- @y_scale}
            class="absolute right-0 -translate-y-1/2 whitespace-nowrap"
            style={"top: #{tick.top}%"}
          >
            {tick.label}
          </span>
        </div>

        <div class="relative flex-1 min-w-0">
          <div
            :for={tick <- @y_scale || []}
            class={[
              "absolute inset-x-0 border-t pointer-events-none",
              if(tick.value == 0,
                do: "border-base-content/25",
                else: "border-dashed border-base-content/10"
              )
            ]}
            style={"top: #{tick.top}%"}
          >
          </div>

          <svg
            id={@id}
            viewBox={"0 0 #{@width} #{@height}"}
            preserveAspectRatio="none"
            class="absolute inset-0 w-full h-full block"
            role={!@columns? && "img"}
            aria-label={!@columns? && @aria_label}
            aria-hidden={(@columns? || is_nil(@aria_label)) && "true"}
          >
            <title :if={!@columns? && @aria_label}>{@aria_label}</title>
            <line
              :if={@baseline && @geometry.show_baseline? && !@y_scale}
              x1="0"
              y1={@geometry.baseline}
              x2={@width}
              y2={@geometry.baseline}
              stroke="currentColor"
              stroke-opacity="0.25"
              stroke-width="1"
              vector-effect="non-scaling-stroke"
            />
            <%= for bar <- @geometry.bars do %>
              <rect
                :if={bar.segments == []}
                x={bar.x}
                y={bar.y}
                width={bar.w}
                height={bar.h}
                rx="2"
                fill="currentColor"
                fill-opacity="0.75"
                class={bar.class}
              >
                <title :if={@hover != :overlay}>{bar.title}</title>
              </rect>
              <g :if={bar.segments != []}>
                <title :if={@hover != :overlay}>{bar.title}</title>
                <rect
                  :for={seg <- bar.segments}
                  x={bar.x}
                  y={seg.y}
                  width={bar.w}
                  height={seg.h}
                  fill="currentColor"
                  class={seg.class}
                />
              </g>
            <% end %>
          </svg>

          <%!-- One column per bar, the plot's whole height, so the readout
               shows wherever the pointer is above a bar, an empty one too.
               `focus-visible`, so a column clicked earlier keeps no second
               readout open beside the hovered one. --%>
          <div
            :if={@columns?}
            class={["absolute inset-0 flex", @hover != :overlay && "pointer-events-none"]}
            role="list"
          >
            <div
              :for={bar <- @geometry.bars}
              role="listitem"
              tabindex={@focusable && bar.value != 0 && "0"}
              aria-label={String.replace(bar.title, "\n", ", ")}
              data-chart-bar
              class={[
                "group/bar relative h-full min-w-0 flex-1 outline-none focus-visible:bg-base-content/5 focus-visible:ring-2 focus-visible:ring-primary/60",
                @hover == :overlay && "hover:bg-base-content/5"
              ]}
            >
              <div
                aria-hidden="true"
                class={[
                  "pointer-events-none absolute left-1/2 z-10 mb-1.5 hidden -translate-x-1/2 whitespace-nowrap rounded-md bg-neutral px-2 py-1 text-xs text-neutral-content shadow group-focus-visible/bar:block",
                  @hover == :overlay && "group-hover/bar:block"
                ]}
                style={"bottom: #{bar.top_percent}%"}
              >
                <div :if={bar.label} class="text-neutral-content/70">{bar.label}</div>
                <div :for={line <- bar.readout} class="font-semibold tabular-nums">{line}</div>
              </div>
            </div>
          </div>
        </div>
      </div>

      <div
        :if={@geometry && @x_ticks_row}
        class={[
          "flex mt-1 shrink-0 text-[11px] text-base-content/60 tabular-nums",
          @y_scale && "pl-12"
        ]}
        aria-hidden="true"
      >
        <span
          :for={tick <- @x_ticks_row}
          class="flex justify-center whitespace-nowrap"
          style={"width: #{@geometry.slot_width}%"}
        >
          {tick}
        </span>
      </div>

      <div
        :if={@geometry && !@x_ticks_row && @show_labels}
        class={["flex text-xs opacity-60 font-mono mt-1 shrink-0", @y_scale && "pl-12"]}
      >
        <span
          :for={bar <- @geometry.bars}
          class="text-center truncate px-0.5"
          style={"width: #{@geometry.slot_width}%"}
        >
          {bar.label}
        </span>
      </div>

      <div :if={!@geometry}>{render_slot(@empty)}</div>
    </div>
    """
  end

  # `:auto`: about `x_ticks` labels, counted from the last bar so the latest
  # (today, on a trend) is always named. A list: one entry per bar, padded or
  # cut to the bars. Each label goes through `x_format` when given.
  defp x_tick_labels(%{geometry: nil}), do: nil
  defp x_tick_labels(%{x_labels: nil}), do: nil

  defp x_tick_labels(%{x_labels: :auto, geometry: %{bars: bars}} = assigns) do
    n = length(bars)
    every = max(ceil(n / max(assigns.x_ticks, 1)), 1)

    bars
    |> Enum.with_index()
    |> Enum.map(fn {bar, i} ->
      if rem(n - 1 - i, every) == 0, do: axis_label(bar.raw_label, assigns.x_format)
    end)
  end

  defp x_tick_labels(%{x_labels: labels, geometry: %{bars: bars}} = assigns)
       when is_list(labels) do
    labels
    |> Stream.concat(Stream.repeatedly(fn -> nil end))
    |> Enum.take(length(bars))
    |> Enum.map(&axis_label(&1, assigns.x_format))
  end

  defp x_tick_labels(_assigns), do: nil

  defp axis_label(nil, _format), do: nil

  defp axis_label(label, format) when is_function(format, 1) do
    label_text(format.(label))
  rescue
    _ -> label_text(label)
  end

  defp axis_label(label, _format), do: label_text(label)

  defp y_scale_labels(%{geometry: %{scale_ticks: []}}), do: nil

  defp y_scale_labels(%{geometry: %{scale_ticks: ticks}} = assigns) do
    formatter = assigns.y_format || assigns.value_format

    Enum.map(ticks, fn tick -> Map.put(tick, :label, display(tick.value, formatter)) end)
  end

  ## Data normalisation ---------------------------------------------------

  # A library primitive must not take the page down over one bad point. An
  # Ecto-backed caller hands us Decimals; a JSON-backed one hands us strings
  # and nils. Coerce what we can, drop what we can't, and let the :empty slot
  # handle "nothing usable left".
  defp numeric(value), do: ChartScale.numeric(value)

  defp normalize_points(data) when is_list(data) do
    data
    |> Enum.map(&point/1)
    |> Enum.reject(&is_nil/1)
    |> Enum.sort_by(&elem(&1, 0))
  end

  defp normalize_points(_), do: []

  defp point({x, y}), do: pair(numeric(x), numeric(y))
  defp point(%{x: x, y: y}), do: pair(numeric(x), numeric(y))
  defp point(%{"x" => x, "y" => y}), do: pair(numeric(x), numeric(y))
  defp point(_), do: nil

  defp pair(nil, _), do: nil
  defp pair(_, nil), do: nil
  defp pair(x, y), do: {x, y}

  ## Geometry -------------------------------------------------------------

  defp line_geometry(assigns) do
    %{width: width, height: height} = assigns

    case normalize_points(assigns.data) do
      [] ->
        nil

      data ->
        # The public scale, so an overlay aligned with `ChartScale` cannot
        # drift from what is drawn here.
        {x_min, x_max} = ChartScale.domain(assigns.x_domain, Enum.map(data, &elem(&1, 0)))
        {y_min, y_max} = normalize_domain(assigns.y_domain, padded_y_domain(data))

        to_x = axis_scale(x_min, x_max, width)
        to_y = axis_scale(y_min, y_max, height)

        px = fn x -> round1(to_x.(x)) end

        py =
          if assigns.y_invert,
            do: fn y -> round1(to_y.(y)) end,
            else: fn y -> round1(height - to_y.(y)) end

        points = plot_points(data, assigns.step, px, py, x_max)
        bands = hover_bands(assigns, data, x_min, x_max, px)
        line_path = to_path(points)
        {first_x, _} = List.first(points)
        {last_x, _} = List.last(points)

        %{
          line_path: line_path,
          area_path: "#{line_path} L#{last_x},#{height} L#{first_x},#{height} Z",
          gridlines: gridline_positions(assigns.gridlines, height),
          marker_x: marker_position(assigns.marker_x, x_min, x_max, px),
          # A path whose points all coincide is a valid `M x,y` that paints
          # NOTHING, and one datum is a real state (the day's first slot, a
          # metric with a single sample). Marking the point is the honest fix:
          # widening it into a full-width line asserts a reading across a range
          # that was never measured, and did exactly that for out-of-domain
          # data too.
          dot: collapsed_point(points),
          hover_bands: bands,
          crosshair: crosshair_points(assigns, bands, data, py)
        }
    end
  end

  # One band per datum, covering the x the datum stands for.
  #
  # With `step`, a value holds from its x to the next x (the last to the
  # domain's right edge) — the same right-open reading the line draws. Without
  # it, each band reaches half-way to its neighbours, so the nearest point wins
  # wherever the pointer is. A datum sharing its x with the next one has no
  # stretch of its own; it gets no band rather than a zero-width one, and the
  # later datum at that x answers for it.
  #
  # A domain with no width (one x, no `x_domain`) draws every x at the
  # centre, so no datum has a stretch of its own: the whole chart answers for
  # the last one, in both modes.
  defp hover_bands(%{hover: hover} = assigns, [_ | _] = data, x_min, x_max, px)
       when hover in [true, :native, :crosshair] and x_min == x_max do
    {x, y} = List.last(data)
    [hover_band(assigns, {x, y, length(data) - 1}, px.(x), 0, assigns.width)]
  end

  defp hover_bands(%{hover: hover} = assigns, data, _x_min, x_max, px)
       when hover in [true, :native, :crosshair] do
    xs = Enum.map(data, fn {x, _} -> px.(x) end)
    edges = band_edges(xs, assigns.step, px.(x_max), assigns.width)

    data
    |> Enum.with_index()
    |> Enum.zip(edges)
    |> Enum.flat_map(fn {{{x, y}, i}, {left, right}} ->
      if round1(right - left) > 0,
        do: [hover_band(assigns, {x, y, i}, px.(x), left, right)],
        else: []
    end)
  end

  defp hover_bands(_assigns, _data, _x_min, _x_max, _px), do: []

  defp hover_band(assigns, {x, y, index}, x_pos, left, right) do
    %{
      x: round1(left),
      w: round1(right - left),
      raw_x: x,
      raw_y: y,
      x_pos: x_pos,
      index: index,
      title: hover_title(x, y, Map.get(assigns, :x_format), Map.get(assigns, :value_format))
    }
  end

  defp band_edges(xs, true = _step, right_edge, _width) do
    xs
    |> Enum.chunk_every(2, 1)
    |> Enum.map(fn
      [x, next] -> {x, next}
      [x] -> {x, max(x, right_edge)}
    end)
  end

  defp band_edges(xs, false = _step, _right_edge, width) do
    mids = xs |> Enum.chunk_every(2, 1, :discard) |> Enum.map(fn [a, b] -> (a + b) / 2 end)
    lefts = [0 | mids]
    rights = mids ++ [width]
    Enum.zip(lefts, rights)
  end

  # The crosshair's payload: the rows once, as `[[label, colour]]`, and one
  # entry per hover band, `[left%, right%, x%, y%, x_label, y_label, note,
  # [row index]]`. Rows go by index so a long series doesn't repeat every
  # label per point. Positions are percentages of the chart box, so the hook
  # needs no scale of its own; every label is already formatted.
  defp crosshair_points(%{hover: :crosshair} = assigns, bands, data, py) do
    %{width: width, height: height} = assigns
    ys = data |> Enum.map(&elem(&1, 1)) |> Enum.sort()
    count = length(ys)
    rows = normalize_rows(Map.get(assigns, :rows, [])) |> Enum.with_index()
    x_format = Map.get(assigns, :x_format)
    value_format = Map.get(assigns, :value_format)
    note = Map.get(assigns, :point_note)

    points =
      Enum.map(bands, fn band ->
        [
          pct(band.x, width),
          pct(band.x + band.w, width),
          pct(band.x_pos, width),
          pct(py.(band.raw_y), height),
          x_format && display(band.raw_x, x_format),
          display(band.raw_y, value_format),
          point_note(note, band, ys, count),
          for({row, i} <- rows, row_active?(row, band.raw_x), do: i)
        ]
      end)

    %{rows: Enum.map(rows, fn {row, _} -> [row.label, row.color] end), points: points}
  end

  defp crosshair_points(_assigns, _bands, _data, _py), do: %{rows: [], points: []}

  defp pct(value, extent) when extent > 0, do: Float.round(value / extent * 100, 3)
  defp pct(_value, _extent), do: 0.0

  defp point_note(fun, band, ys, count) when is_function(fun, 1) do
    rank = Enum.count(ys, &(&1 < band.raw_y)) + 1

    case fun.(%{x: band.raw_x, y: band.raw_y, index: band.index, rank: rank, count: count}) do
      nil -> nil
      text -> to_string(text)
    end
  rescue
    error ->
      # A host's broken point_note drops the line rather than the chart, but
      # it should not vanish without a trace.
      Logger.warning("[Chart] point_note raised: #{Exception.message(error)}")
      nil
  end

  defp point_note(_fun, _band, _ys, _count), do: nil

  defp normalize_rows(rows) when is_list(rows) do
    Enum.flat_map(rows, fn row ->
      with true <- is_map(row),
           label when not is_nil(label) <- field(row, :label) do
        [
          %{
            label: to_string(label),
            color: row |> field(:color) |> css_color(),
            bands: row |> field(:bands) |> normalize_row_bands()
          }
        ]
      else
        _ -> []
      end
    end)
  end

  defp normalize_rows(_rows), do: []

  defp field(map, key), do: Map.get(map, key, Map.get(map, Atom.to_string(key)))

  # Only what a colour can look like reaches `style.background` in the hook;
  # anything else falls back to the chart's own colour. The characters alone
  # would pass `url(//host/x)` — a request the page never meant to make — so
  # every function in it must also be a colour function.
  @css_color_functions ~w(var rgb rgba hsl hsla hwb lab lch oklab oklch color color-mix)

  defp css_color(color) when is_binary(color) do
    functions =
      ~r/([a-zA-Z-]+)\s*\(/ |> Regex.scan(color) |> Enum.map(&String.downcase(List.last(&1)))

    if Regex.match?(~r/\A[#a-zA-Z0-9(),.%\s\/-]{1,64}\z/, color) and
         Enum.all?(functions, &(&1 in @css_color_functions)),
       do: color,
       else: nil
  end

  defp css_color(_color), do: nil

  defp normalize_row_bands(bands) when is_list(bands) do
    Enum.flat_map(bands, fn band ->
      {from, to} =
        case band do
          {from, to} -> {from, to}
          [from, to] -> {from, to}
          %{} -> {field(band, :from), field(band, :to)}
          _ -> {nil, nil}
        end

      case {numeric(from), numeric(to)} do
        {from, to} when is_number(from) and is_number(to) -> [{from, to}]
        _ -> []
      end
    end)
  end

  defp normalize_row_bands(_bands), do: []

  defp row_active?(%{bands: bands}, x),
    do: Enum.any?(bands, fn {from, to} -> from <= x and x < to end)

  defp hover_title(_x, y, nil, value_format), do: display(y, value_format)

  defp hover_title(x, y, x_format, value_format),
    do: "#{display(x, x_format)}: #{display(y, value_format)}"

  # Right-open steps: each y holds until the next x, and the last extends to
  # the domain's right edge — the correct reading for interval data.
  defp plot_points(data, true = _step, px, py, x_max) do
    data
    |> Enum.chunk_every(2, 1)
    |> Enum.flat_map(fn
      [{x, y}, {x2, _}] -> [{px.(x), py.(y)}, {px.(x2), py.(y)}]
      # The tail runs to the domain's right EDGE, but never backwards: when the
      # last datum itself overshoots an explicit x_domain, extending to the
      # edge would draw a segment back leftward across the chart.
      [{x, y}] -> [{px.(x), py.(y)}, {max(px.(x), px.(x_max)), py.(y)}]
    end)
  end

  defp plot_points(data, false = _step, px, py, _x_max) do
    Enum.map(data, fn {x, y} -> {px.(x), py.(y)} end)
  end

  # A degenerate domain (one x, or an explicit zero-span) has no left or right:
  # every value belongs at the CENTRE, exactly as a flat y series centres
  # vertically. Dividing by a 1.0e-9 floor instead pinned everything to the
  # left edge, where half of each stroke is clipped away.
  defp axis_scale(lo, hi, extent), do: fn v -> ChartScale.fraction({lo, hi}, v) * extent end

  # Only a path whose points ALL coincide paints nothing. Two points sharing an
  # x still draw a vertical segment, and collapsing that to one y silently
  # threw the other value away.
  defp collapsed_point(points) do
    case Enum.uniq(points) do
      [{x, y}] -> %{x: x, y: y}
      _ -> nil
    end
  end

  defp to_path(points) do
    points
    |> Enum.with_index()
    |> Enum.map_join(" ", fn {{x, y}, i} -> "#{if i == 0, do: "M", else: "L"}#{x},#{y}" end)
  end

  defp gridline_positions(count, _height) when not is_integer(count) or count <= 0, do: []

  defp gridline_positions(count, height) do
    Enum.map(1..count, &round1(height * &1 / (count + 1)))
  end

  defp marker_position(nil, _x_min, _x_max, _px), do: nil

  defp marker_position(x, x_min, x_max, px) do
    case numeric(x) do
      nil -> nil
      n -> if n >= x_min and n <= x_max, do: px.(n)
    end
  end

  # A reversed domain ({10, 0}) otherwise drove the span negative, which the
  # 1.0e-9 floor turned into coordinates around 1.0e12 — the chart vanished
  # off-canvas instead of simply drawing.
  #
  # An unusable bound falls back to the DATA's own domain, never to a constant:
  # a {0, 1} fallback recreated exactly that failure, because every real x range
  # then scaled by a factor of thousands and left the canvas just as finally.
  defp normalize_domain(explicit, fallback), do: ChartScale.domain(explicit, []) || fallback

  defp padded_y_domain(data) do
    {y_min, y_max} = data |> Enum.map(&elem(&1, 1)) |> Enum.min_max()
    pad = y_pad(y_min, y_max)

    # Values within a hair of the float ceiling overflow on the way to
    # Infinity, which raises. Falling back to the unpadded domain draws a
    # clipped stroke; it does not take the page down.
    try do
      {y_min - pad, y_max + pad}
    rescue
      ArithmeticError -> {y_min, y_max}
    end
  end

  # A tenth of the range whenever there IS a range — a magnitude-relative pad
  # would swamp it, so a series of 1.0e12 counts differing by 100 flattened to
  # a single row of pixels. The magnitude term is the fallback for a genuinely
  # flat series, where an absolute 1.0e-9 is below one ULP past roughly 1.0e7
  # and disappears into the float, sinking the line onto the axis.
  defp y_pad(y_min, y_max) when y_max > y_min do
    range_pad = (y_max - y_min) * 0.1

    if y_max + range_pad > y_max, do: range_pad, else: magnitude_pad(y_min, y_max)
  end

  defp y_pad(y_min, y_max), do: magnitude_pad(y_min, y_max)

  defp magnitude_pad(y_min, y_max) do
    max(max(abs(y_max), abs(y_min)) * 1.0e-6, 1.0e-9)
  end

  defp sparkline_points(%{values: values, width: width, height: height} = assigns) do
    invert = Map.get(assigns, :y_invert, false)

    raw = List.wrap(values)
    n = length(raw)

    # Index BEFORE dropping: a survivor must keep the x it had. Rejecting first
    # re-spaced the whole axis, so removing one bad sample silently changed the
    # SHAPE of the line rather than leaving a gap in it.
    kept =
      raw
      |> Enum.with_index()
      |> Enum.filter(fn {v, _i} -> not is_nil(numeric(v)) end)
      |> Enum.map(fn {v, i} -> {numeric(v), i} end)

    case kept do
      [] ->
        nil

      [{_v, _i}] ->
        # One sample is a real state; an empty box reads as a broken chart.
        y = round1(height / 2)
        "0.0,#{y} #{round1(width * 1.0)},#{y}"

      kept ->
        {v_min, v_max} = kept |> Enum.map(&elem(&1, 0)) |> Enum.min_max()
        # Pad like the line chart, so a steady metric centres instead of
        # reading as "pinned at its minimum".
        pad = y_pad(v_min, v_max)
        lo = v_min - pad
        span = max(v_max + pad - lo, 1.0e-9)
        last = max(n - 1, 1)

        Enum.map_join(kept, " ", fn {v, i} ->
          x = round1(i / last * width)
          offset = (v - lo) / span * (height - 8)
          y = if invert, do: round1(4 + offset), else: round1(height - 4 - offset)
          "#{x},#{y}"
        end)
    end
  end

  # Bars are measured from a zero baseline, not from the smallest value, so
  # signed data works: negatives hang below the line, positives rise above it.
  # Scaling by `max(value)` alone produced a NEGATIVE rect height for negative
  # values — which SVG discards outright, so the bar silently vanished — and
  # an all-negative series divided by a 1.0e-9 floor, throwing the geometry to
  # astronomical numbers.
  defp bar_geometry(%{data: data, width: width, height: height} = assigns) do
    formatter = Map.get(assigns, :value_format)

    case normalize_bars(data) do
      [] ->
        nil

      bars ->
        values = Enum.map(bars, & &1.value)

        # The baseline is always inside the domain, even when every value sits
        # on one side of it.
        v_min = values |> Enum.min() |> min(0)
        v_max = values |> Enum.max() |> max(0) |> top_of(numeric(Map.get(assigns, :y_max)))

        # A round scale widens the domain to whole steps, so the bars and the
        # figures beside them are drawn on one scale.
        {v_min, v_max, step} =
          if Map.get(assigns, :y_axis),
            do: round_scale(v_min, v_max, Map.get(assigns, :y_ticks, 4), values),
            else: {v_min, v_max, nil}

        span = if v_max > v_min, do: v_max - v_min, else: 1.0

        plot_h = height - 4
        scale = fn v -> (v - v_min) / span * plot_h end
        baseline = height - scale.(0)

        n = length(bars)
        slot_w = width / n
        bar_w = max(round1(slot_w * 0.7), 0.5)

        %{
          baseline: round1(baseline),
          # Any negative value needs the zero line drawn: for an all-negative
          # series the baseline sits at the TOP, which nothing else implies.
          show_baseline?: v_min < 0,
          slot_percent: round1(100 / n),
          # The enhanced chart's label slots: four places, as at 120 bars one
          # place drifts a label five bars off.
          slot_width: Float.round(100 / n, 4),
          bars:
            position_bars(
              bars,
              slot_w,
              bar_w,
              height,
              baseline,
              scale,
              formatter,
              enhanced_bars?(assigns)
            ),
          scale_ticks: scale_ticks(step, v_min, v_max, height, scale)
        }
    end
  end

  defp position_bars(bars, slot_w, bar_w, height, baseline, scale, formatter, enhanced?) do
    bars
    |> Enum.with_index()
    |> Enum.map(fn {bar, i} ->
      y_value = height - scale.(bar.value)

      # A zero value has zero height, and SVG paints nothing at all for that —
      # an all-zero series rendered as a completely blank chart from perfectly
      # valid data. Keep a hairline so the category stays visible.
      h = max(round1(abs(y_value - baseline)), 1.0)

      # The floor has to move `y` too. For a non-negative series the baseline
      # IS the bottom edge, so pinning y there and adding the hairline drew the
      # rect from height..height+1 — just outside the viewBox, clipped, and
      # therefore still invisible. Non-negative bars hang from the baseline
      # upward; negatives drop from it. Both then get clamped into the viewBox:
      # a small negative among large positives puts the baseline ON the bottom
      # edge, so the hairline hung from height..height+1 and was clipped away
      # again — the same disappearing bar, on the other sign.
      y =
        if bar.value < 0, do: baseline, else: baseline - h

      y = y |> max(0.0) |> min(height - h)

      %{
        x: round1(i * slot_w + (slot_w - bar_w) / 2),
        y: round1(y),
        w: bar_w,
        h: h,
        label: label_text(bar.label),
        raw_label: bar.label,
        value: bar.value,
        class: bar.class,
        title: bar_title(bar, formatter),
        # The overlay readout and where it sits (just above the bar's top
        # edge), only for the chart that draws one: `value_format` runs once
        # per bar on the plain chart, as it always did.
        readout: enhanced? && readout_lines(bar, formatter),
        top_percent: enhanced? && percent_of(height - y, height),
        segments: segments(bar, round1(y), h)
      }
    end)
  end

  # The value lines of the overlay readout: the figure, then a stacked bar's
  # parts, one per line.
  defp readout_lines(%{parts: [_ | _] = parts, value: total}, formatter) do
    [
      display(total, formatter)
      | Enum.map(parts, fn part ->
          case label_text(part.label) do
            nil -> display(part.value, formatter)
            label -> "#{label}: #{display(part.value, formatter)}"
          end
        end)
    ]
  end

  defp readout_lines(%{value: value}, formatter), do: [display(value, formatter)]

  # `y_axis`: a step of 1, 2, 2.5 or 5 times a power of ten giving about
  # `ticks` steps, and the domain widened to whole steps on both sides (zero
  # always among them). While every value is whole, so is every step: no
  # "2.5 visits".
  #
  # A scale it cannot draw sensibly (values past ±1e300, or a span too small
  # for a float step to survive rounding) is left off: the bars are drawn
  # as without `y_axis`.
  defp round_scale(v_min, v_max, ticks, values) do
    whole? = Enum.all?(values, &is_integer/1)
    ticks = ticks |> max(1) |> min(@max_y_ticks)

    with true <- abs(v_min) < 1.0e300 and abs(v_max) < 1.0e300,
         step = nice_step((v_max - v_min) / ticks, whole?),
         clean_step when clean_step > 0 <- clean(step, whole?) do
      lo = Float.floor(v_min / step) * step
      hi = Float.ceil(v_max / step) * step
      # All zeros still need a step to draw; an all-negative series ends at zero.
      hi = if lo == hi, do: step, else: hi
      {clean(lo, whole?, step), clean(hi, whole?, step), clean_step}
    else
      _ -> {v_min, v_max, nil}
    end
  end

  defp nice_step(raw, whole?) when raw <= 0, do: if(whole?, do: 1, else: 1.0)

  defp nice_step(raw, whole?) do
    magnitude = :math.pow(10, Float.floor(:math.log10(raw)))

    [1, 2, 2.5, 5, 10]
    |> Enum.map(&(&1 * magnitude))
    |> Enum.reject(&(whole? and (&1 < 1 or &1 != Float.round(&1))))
    |> Enum.find(&(&1 >= raw))
    |> Kernel.||(if whole?, do: 1, else: raw)
  end

  # Float steps carry noise (0.1 * 3); whole scales are integers. A step is
  # cleaned to twelve significant digits; a value on the scale to six past
  # its step's first, so the zero of `-0.3 + 3 * 0.1` is zero.
  defp clean(value, true), do: round(value)
  defp clean(value, false), do: round_places(value, 11 - exponent(value))

  defp clean(value, true, _step), do: round(value)
  defp clean(value, false, step), do: round_places(value, 5 - exponent(step))

  defp exponent(value) when value == 0, do: 0
  defp exponent(value), do: value |> abs() |> :math.log10() |> Float.floor() |> trunc()

  # Beyond what `Float.round/2` takes, the value as it is.
  defp round_places(value, places) do
    rounded = if places in 0..15, do: Float.round(value * 1.0, places), else: value * 1.0
    if rounded == 0, do: 0.0, else: rounded
  end

  defp scale_ticks(nil, _lo, _hi, _height, _scale), do: []

  defp scale_ticks(step, lo, hi, height, scale) do
    count = round((hi - lo) / step)

    for i <- 0..count do
      value = clean(lo + i * step, is_integer(step), step)
      %{value: value, top: percent_of(height - scale.(value), height)}
    end
  end

  defp percent_of(_part, height) when height <= 0, do: 0.0
  defp percent_of(part, height), do: round1(part / height * 100)

  # The scale's top: the caller's `y_max` when it clears the tallest bar (a
  # smaller one would push bars out of the box, so it is ignored).
  defp top_of(v_max, y_max) when is_number(y_max) and y_max > v_max, do: y_max
  defp top_of(v_max, _y_max), do: v_max

  # A stacked bar's parts as rects inside the bar's own box, bottom first:
  # each takes its share of the bar's height.
  defp segments(%{parts: [_ | _] = parts, value: total}, y, h) when total > 0 do
    {segs, _top} =
      Enum.map_reduce(parts, y + h, fn part, bottom ->
        seg_h = round1(h * part.value / total)
        top = bottom - seg_h
        {%{y: round1(top), h: seg_h, class: part.class}, top}
      end)

    segs
  end

  defp segments(_bar, _y, _h), do: []

  # Accepts the same shapes as line_chart's points, plus {label, value} tuples —
  # a caller who reaches for one and gets a silently blank chart has no way to
  # tell the difference from "no data".
  defp normalize_bars(data) when is_list(data) do
    data
    |> Enum.map(&bar/1)
    |> Enum.reject(&is_nil/1)
  end

  defp normalize_bars(_), do: []

  # Stacked: the bar's value is the sum of its usable parts.
  defp bar(%{parts: parts} = datum) when is_list(parts) do
    parts =
      for part <- parts,
          is_map(part),
          value = numeric(Map.get(part, :value) || Map.get(part, "value")),
          is_number(value) and value > 0 do
        %{
          value: value,
          class: Map.get(part, :class) || Map.get(part, "class"),
          label: Map.get(part, :label) || Map.get(part, "label")
        }
      end

    total = parts |> Enum.map(& &1.value) |> Enum.sum()

    %{value: total, label: Map.get(datum, :label), class: Map.get(datum, :class), parts: parts}
  end

  defp bar(%{"parts" => parts} = datum) when is_list(parts),
    do: bar(%{parts: parts, label: datum["label"], class: datum["class"]})

  defp bar(%{value: value} = datum),
    do: build_bar(value, Map.get(datum, :label), Map.get(datum, :class))

  defp bar(%{"value" => value} = datum),
    do: build_bar(value, Map.get(datum, "label"), Map.get(datum, "class"))

  defp bar({label, value}), do: build_bar(value, label, nil)
  defp bar(value) when is_number(value), do: build_bar(value, nil, nil)
  defp bar(_), do: nil

  defp build_bar(value, label, class) do
    case numeric(value) do
      nil -> nil
      n -> %{value: n, label: label, class: class, parts: []}
    end
  end

  # A stacked bar says its total, then each part on its own line.
  defp bar_title(%{parts: [_ | _] = parts} = bar, formatter) do
    lines =
      Enum.map(parts, fn part ->
        case label_text(part.label) do
          nil -> display(part.value, formatter)
          label -> "#{label}: #{display(part.value, formatter)}"
        end
      end)

    Enum.join([bar_title(%{bar | parts: []}, formatter) | lines], "\n")
  end

  defp bar_title(%{label: nil, value: value}, formatter), do: display(value, formatter)

  defp bar_title(%{label: label, value: value}, formatter),
    do: "#{label_text(label)}: #{display(value, formatter)}"

  # `:label` is documented as `term`, and `bar/1` accepts anything — so a tuple
  # or a map would raise Protocol.UndefinedError from the interpolation and
  # take the page down. The module's contract is to survive one bad datum.
  #
  # The rescue is deliberately broad: `to_string/1` raises ArgumentError, not
  # Protocol.UndefinedError, for a keyword list — List.Chars IS implemented for
  # lists, it just fails on anything that isn't iodata. Naming one exception
  # left the most plausible bad label of all still crashing.
  defp label_text(nil), do: nil
  defp label_text(label) when is_binary(label), do: label

  defp label_text(label) do
    to_string(label)
  rescue
    _ -> inspect(label)
  end

  defp display(value, formatter) when is_function(formatter, 1) do
    to_string(formatter.(value))
  rescue
    _ -> format_value(value)
  end

  defp display(value, _formatter), do: format_value(value)

  # Tooltips show a computed number, and float arithmetic surfaces its own
  # noise: `0.1 + 0.2` renders as "0.30000000000000004". Round for DISPLAY only
  # — the geometry keeps full precision — and drop a trailing ".0" so whole
  # numbers read as whole numbers.
  defp format_value(value) when is_integer(value), do: Integer.to_string(value)

  defp format_value(value) when is_float(value) do
    rounded = Float.round(value, 4)

    cond do
      # Rounding a small magnitude to 4dp collapses it to "0" — a rate, a
      # fractional percentage or a sub-cent price would read as nothing.
      rounded == 0.0 and value != 0.0 -> :erlang.float_to_binary(value, [:short])
      value == trunc(value) and abs(value) < 1.0e15 -> value |> trunc() |> Integer.to_string()
      true -> :erlang.float_to_binary(rounded, [:short])
    end
  end

  defp format_value(value), do: to_string(value)

  # `Float.round/2` raises on an integer. Every current call site is protected
  # because `/` always yields a float in Elixir, but that is a property of the
  # arithmetic rather than of this function — one refactor to integer division
  # would turn it into a crash, so normalise here instead.
  defp round1(value), do: Float.round(value * 1.0, 1)
end
