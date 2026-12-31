defmodule PhoenixKitWeb.Components.Core.ChartBarOptionsTest do
  @moduledoc """
  `bar_chart`'s readout and axis options: the HTML overlay readout, Tab
  stops, labels under the bars and the round-step scale. Without them the
  chart renders the markup it always did (`chart_test.exs`).
  """
  use ExUnit.Case, async: true

  import Phoenix.Component, only: [sigil_H: 2]
  import Phoenix.LiveViewTest, only: [rendered_to_string: 1]
  import PhoenixKitWeb.Components.Core.Chart

  defp render(template), do: rendered_to_string(template)

  defp days do
    [
      %{label: ~D[2026-01-01], value: 3},
      %{label: ~D[2026-01-02], value: 0},
      %{label: ~D[2026-01-03], value: 12},
      %{label: ~D[2026-01-04], value: 7}
    ]
  end

  # Everything between <svg …> and </svg>.
  defp svg(html), do: html |> String.split("<svg") |> Enum.at(1) |> String.split("</svg>") |> hd()

  describe "hover={:overlay}" do
    test "a column per bar, an empty one included, with its readout" do
      assigns = %{data: days()}
      html = render(~H|<.bar_chart id="t" data={@data} hover={:overlay} aria_label="Views" />|)

      assert length(Regex.scan(~r/data-chart-bar/, html)) == 4
      assert html =~ ~s(aria-label="2026-01-02: 0")
      assert html =~ ~s(role="list")
      assert html =~ ~s(role="group")
      assert html =~ ~s(aria-label="Views")
      assert html =~ "group-hover/bar:block"
      assert html =~ ~r/<div class="font-semibold tabular-nums">\s*12\s*<\/div>/
    end

    test "drops the native titles, so no second tooltip follows" do
      assigns = %{data: days()}
      html = render(~H|<.bar_chart id="t" data={@data} hover={:overlay} />|)

      refute svg(html) =~ "<title>"
      assert svg(html) =~ "<rect"
    end

    test "any hover but :overlay keeps the native titles" do
      # line_chart's idiom is hover={true}; passed through an assign it reaches
      # the template without the attr's values check, and must not cost the
      # tooltips an enhanced option would otherwise drop.
      assigns = %{data: days(), hover: true}
      html = render(~H|<.bar_chart id="t" data={@data} hover={@hover} y_axis />|)

      assert svg(html) =~ "<title>"
    end

    test "the readout sits on the bar's top edge" do
      assigns = %{data: [%{label: "a", value: 10}, %{label: "b", value: 5}]}
      html = render(~H|<.bar_chart id="t" data={@data} hover={:overlay} height={100} />|)

      # The tallest bar reaches the top of the 4-unit-padded plot.
      assert html =~ "bottom: 96.0%"
      assert html =~ "bottom: 48.0%"
    end

    test "a stacked bar's readout lists its parts" do
      assigns = %{
        data: [%{label: "Mon", parts: [%{label: "Ada", value: 2}, %{label: "Bo", value: 3}]}]
      }

      html = render(~H|<.bar_chart id="t" data={@data} hover={:overlay} />|)

      assert html =~ ~s(aria-label="Mon: 5, Ada: 2, Bo: 3")
      assert html =~ "Ada: 2"
    end

    test "value_format reaches the readout" do
      assigns = %{data: days(), fmt: &"#{&1} views"}
      html = render(~H|<.bar_chart id="t" data={@data} hover={:overlay} value_format={@fmt} />|)

      assert html =~ "12 views"
    end
  end

  describe "focusable" do
    test "a Tab stop per non-empty bar" do
      assigns = %{data: days()}
      html = render(~H|<.bar_chart id="t" data={@data} focusable />|)

      assert length(Regex.scan(~r/tabindex="0"/, html)) == 3
      assert html =~ "group-focus-visible/bar:block"
      # The columns come along and the native titles stay: hover is :native.
      assert svg(html) =~ "<title>"
    end

    test "overlay columns without focusable take no Tab stops" do
      assigns = %{data: days()}
      refute render(~H|<.bar_chart id="t" data={@data} hover={:overlay} />|) =~ "tabindex"
    end
  end

  describe "x_labels" do
    test ":auto names the last bar and every few before it" do
      assigns = %{data: Enum.map(1..10, &%{label: "d#{&1}", value: &1})}
      html = render(~H|<.bar_chart id="t" data={@data} x_labels={:auto} x_ticks={3} />|)

      # 10 bars, at most 3 labels: every 4th from the end (d10, d6, d2).
      for name <- ~w(d10 d6 d2), do: assert(html =~ ~r/>\s*#{name}\s*</)
      for name <- ~w(d9 d5 d1), do: refute(html =~ ~r/>\s*#{name}\s*</)
    end

    test "x_format formats the axis while the readout keeps the label" do
      assigns = %{data: days(), fmt: &Calendar.strftime(&1, "%-d.%m")}

      html =
        render(
          ~H|<.bar_chart id="t" data={@data} x_labels={:auto} x_format={@fmt} hover={:overlay} />|
        )

      assert html =~ ~r/>\s*3\.01\s*</
      assert html =~ "2026-01-03"
    end

    test "a list gives one label per bar, padded to the bars" do
      assigns = %{data: days()}
      html = render(~H|<.bar_chart id="t" data={@data} x_labels={["Jan", nil]} />|)

      assert length(Regex.scan(~r/justify-center whitespace-nowrap/, html)) == 4
      assert html =~ ~r/>\s*Jan\s*</
    end

    test "a list longer than the bars is cut to them" do
      assigns = %{data: days()}

      html =
        render(
          ~H|<.bar_chart id="t" data={@data} x_labels={["la", "lb", "lc", "ld", "le", "lf"]} />|
        )

      assert length(Regex.scan(~r/justify-center whitespace-nowrap/, html)) == 4
      refute html =~ ~r/>\s*le\s*</
      refute html =~ ~r/>\s*lf\s*</
    end

    test "an x_format that raises falls back to the label itself" do
      assigns = %{data: [%{label: "raw", value: 1}], fmt: fn _ -> raise "bad format" end}

      html =
        render(~H|<.bar_chart id="t" data={@data} x_labels={["raw"]} x_format={@fmt} />|)

      assert html =~ ~r/>\s*raw\s*</
    end

    test "labels are HTML under the bars, never SVG text" do
      assigns = %{data: days()}
      html = render(~H|<.bar_chart id="t" data={@data} x_labels={:auto} y_axis />|)

      refute html =~ "<text"
      assert html =~ ~s(aria-hidden="true")
    end
  end

  describe "y_axis" do
    test "round whole steps up past the tallest bar, with gridlines" do
      assigns = %{data: days()}
      html = render(~H|<.bar_chart id="t" data={@data} y_axis />|)

      # max 12, about 4 steps: 3 -> a step of 5 (2.5 is not whole).
      for v <- ~w(0 5 10 15), do: assert(html =~ ~r/>\s*#{v}\s*<\/span>/)
      refute html =~ ~r/>\s*20\s*<\/span>/
      assert length(Regex.scan(~r/border-dashed/, html)) == 3
      assert html =~ "border-base-content/25"
    end

    test "fractional data takes fractional steps" do
      assigns = %{data: [%{label: "a", value: 0.3}, %{label: "b", value: 0.9}]}
      html = render(~H|<.bar_chart id="t" data={@data} y_axis />|)

      assert html =~ ~r/>\s*0\.25\s*<\/span>/
      assert html =~ ~r/>\s*1\s*<\/span>/
    end

    test "an all-zero series still gets a scale" do
      assigns = %{data: [%{label: "a", value: 0}, %{label: "b", value: 0}]}
      html = render(~H|<.bar_chart id="t" data={@data} y_axis />|)

      assert html =~ ~r/>\s*1\s*<\/span>/
      refute html =~ "NaN"
    end

    test "negative values extend the scale below zero" do
      assigns = %{data: [%{label: "a", value: -4}, %{label: "b", value: 9}]}
      html = render(~H|<.bar_chart id="t" data={@data} y_axis />|)

      assert html =~ ~r/>\s*-5\s*<\/span>/
      assert html =~ ~r/>\s*10\s*<\/span>/
    end

    test "a series with no positive value ends its scale at zero" do
      assigns = %{}
      html = render(~H|<.bar_chart id="t" data={[-10, -5]} y_axis height={100} />|)

      figures = Regex.scan(~r/top: [\d.]+%">\s*(-?\d+)\s*<\/span>/, html, capture: :all_but_first)
      assert List.flatten(figures) == ["-10", "-5", "0"]
    end

    test "y_format formats the figures" do
      assigns = %{data: days(), fmt: &"#{&1}k"}
      assert render(~H|<.bar_chart id="t" data={@data} y_axis y_format={@fmt} />|) =~ "15k"
    end

    test "a y_format that raises falls back to the plain figure" do
      assigns = %{data: days(), fmt: fn _ -> raise "bad format" end}
      html = render(~H|<.bar_chart id="t" data={@data} y_axis y_format={@fmt} />|)

      assert html =~ ~r/>\s*15\s*<\/span>/
    end

    test "the bars are drawn on the same scale as the figures" do
      # Top tick 15, plot height 96 of 100: a bar of 12 is 12/15 of it.
      assigns = %{data: [%{label: "a", value: 12}]}
      html = render(~H|<.bar_chart id="t" data={@data} y_axis height={100} />|)

      assert html =~ ~s(height="76.8")
    end
  end

  describe "edge input" do
    test "the plain chart formats each value once and survives a zero height" do
      counter = :counters.new(1, [])
      fmt = fn v -> :counters.add(counter, 1, 1) && "#{v}" end
      assigns = %{fmt: fmt}

      render(~H|<.bar_chart id="t" data={[1, 2]} value_format={@fmt} />|)
      assert :counters.get(counter, 1) == 2

      assert render(~H|<.bar_chart id="t" data={[1]} height={0} />|) =~ "<svg"

      assert render(~H|<.bar_chart id="t" data={[1]} height={0} hover={:overlay} y_axis />|) =~
               "<svg"
    end

    test "odd scales render instead of raising" do
      assigns = %{}

      for html <- [
            render(~H|<.bar_chart id="t" data={[1]} y_axis y_ticks={11} />|),
            render(~H|<.bar_chart id="t" data={[0]} y_axis y_max={0.1} />|),
            render(~H|<.bar_chart id="t" data={[1.0e-11]} y_axis />|),
            render(~H|<.bar_chart id="t" data={[1.6e308]} y_axis />|),
            render(~H|<.bar_chart id="t" data={[-1.0e-9]} y_axis />|)
          ] do
        assert html =~ "<svg"
        refute html =~ "NaN"
      end
    end

    test "the zero tick of a float scale is zero, and a dropped scale leaves no axis" do
      assigns = %{}
      html = render(~H|<.bar_chart id="t" data={[-0.3, 0.1]} y_axis />|)
      assert html =~ ~r/>\s*0\s*<\/span>/
      refute html =~ "e-17"

      html = render(~H|<.bar_chart id="t" data={[1.6e308]} y_axis y_ticks={1} />|)
      refute html =~ "w-10"

      html = render(~H|<.bar_chart id="t" data={[-1.6e308]} y_axis />|)
      refute html =~ "w-10"
    end

    test "tiny values keep a top tick above the bar, and y_ticks is capped" do
      assigns = %{}
      html = render(~H|<.bar_chart id="t" data={[1.0e-9]} y_axis height={100} />|)
      assert html =~ ~s(top: 4.0%)

      tiny = render(~H|<.bar_chart id="t" data={[1.0e-11]} y_axis height={100} />|)
      assert tiny =~ ~s(top: 4.0%)

      html = render(~H|<.bar_chart id="t" data={[1.0]} y_axis y_ticks={1_000_000} />|)
      assert length(Regex.scan(~r/border-dashed/, html)) <= 20
    end

    test "focusable with native hover keeps SVG titles reachable for mouse hover" do
      assigns = %{data: days()}
      html = render(~H|<.bar_chart id="t" data={@data} focusable />|)
      assert html =~ "pointer-events-none"
      assert html =~ "group-focus-visible/bar:block"
      refute html =~ "group-hover/bar:block"
    end

    test "labels stay under their bars on a long series" do
      assigns = %{data: Enum.map(1..120, &%{label: "d#{&1}", value: 1})}
      html = render(~H|<.bar_chart id="t" data={@data} x_labels={:auto} />|)
      assert html =~ "width: 0.8333%"
    end

    test "the readout shows for its own bar only, inside any outer group" do
      assigns = %{data: days()}
      html = render(~H|<.bar_chart id="t" data={@data} hover={:overlay} />|)
      assert html =~ "group/bar"
      assert html =~ "group-hover/bar:block"
      refute html =~ ~r/[" ]group-hover:block/
    end
  end

  test "empty data still renders the :empty slot" do
    assigns = %{}

    html =
      render(~H"""
      <.bar_chart id="t" data={[]} hover={:overlay} y_axis>
        <:empty>Nothing yet</:empty>
      </.bar_chart>
      """)

    assert html =~ "Nothing yet"
    refute html =~ "<svg"
  end
end
