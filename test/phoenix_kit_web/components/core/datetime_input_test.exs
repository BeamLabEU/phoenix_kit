defmodule PhoenixKitWeb.Components.Core.DatetimeInputTest do
  use ExUnit.Case, async: true

  import Phoenix.Component, only: [sigil_H: 2, to_form: 2]
  import Phoenix.LiveViewTest, only: [rendered_to_string: 1]
  import PhoenixKitWeb.Components.Core.DatetimeInput

  alias PhoenixKit.Utils.Date, as: UtilsDate
  alias PhoenixKit.Utils.TimeZone
  alias PhoenixKitWeb.Components.Core.DatetimeInput

  defp render(template), do: rendered_to_string(template)

  defp tag(html, attr) do
    [tag] =
      Regex.run(~r/<(?:input|div|p|label)\b[^>]*\s#{Regex.escape(attr)}(?=[\s>=\/])[^>]*>/s, html)

    tag
  end

  defp value_tag(html), do: tag(html, "data-dt-value")
  defp time_tag(html), do: tag(html, "data-dt-time")
  defp hook_tag(html), do: tag(html, ~s(phx-hook="PkDateTimeInput"))

  # What a browser submits: every named, enabled control with its value.
  defp submitted(html) do
    html
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("input[name], select[name], textarea[name]")
    |> Enum.reject(&(LazyHTML.attribute(&1, "disabled") != []))
    |> Map.new(fn node ->
      {hd(LazyHTML.attribute(node, "name")), List.first(LazyHTML.attribute(node, "value")) || ""}
    end)
  end

  defp dt(extra \\ []) do
    assigns = %{
      extra:
        Keyword.merge(
          [
            id: "starts",
            name: "event[starts_at]",
            value: ~N[2026-12-12 19:05:00],
            format: "d.m.Y",
            time_format: "H:i",
            locale: "en",
            zone: nil,
            today: ~D[2026-12-11]
          ],
          extra
        )
    }

    render(~H"""
    <.datetime_input {@extra} />
    """)
  end

  defp tm(extra \\ []) do
    assigns = %{
      extra:
        Keyword.merge(
          [
            id: "opens",
            name: "shop[opens]",
            value: ~T[09:30:00],
            time_format: "H:i",
            locale: "en"
          ],
          extra
        )
    }

    render(~H"""
    <.time_input {@extra} />
    """)
  end

  describe "datetime_input markup" do
    test "submits the wall clock through one named datetime-local input" do
      html = dt()
      assert value_tag(html) =~ ~s(type="datetime-local")
      assert value_tag(html) =~ ~s(id="starts-datetime")
      assert value_tag(html) =~ ~s(value="2026-12-12T19:05")
      # The site-format parts carry no name: only the value is submitted.
      assert submitted(html) == %{"event[starts_at]" => "2026-12-12T19:05"}
    end

    test "the date part is a date_input with the caller's id, in the site format" do
      html = dt()
      assert html =~ ~s(phx-hook="PkDateInput")
      assert tag(html, "data-date-text") =~ ~s(id="starts")
      assert tag(html, "data-date-text") =~ ~s(value="12.12.2026")
      assert time_tag(html) =~ ~s(id="starts-time")
      assert time_tag(html) =~ ~s(value="19:05")
    end

    test "12-hour sites see AM/PM, as format_time/2 writes it" do
      html = dt(time_format: "h:i A")
      assert time_tag(html) =~ ~s(value="07:05 PM")
      assert hook_tag(html) =~ ~s(data-time-format="h:i A")
      assert html =~ ~s(data-dt-option="00:00")
      assert html =~ "12:00 AM"
      # The submitted value stays 24-hour ISO.
      assert value_tag(html) =~ ~s(value="2026-12-12T19:05")
    end

    test "an unknown time format falls back to 24 hours" do
      assert hook_tag(dt(time_format: "G:i")) =~ ~s(data-time-format="H:i")
    end

    test "the label points at the date part; required marks it and stays on the value" do
      html = dt(label: "Starts", required: true)
      assert tag(html, ~s(class="label mb-2")) =~ ~s(for="starts")
      assert html =~ ~s(<span class="text-error ml-0.5" aria-hidden="true">*</span>)
      assert value_tag(html) =~ ~s(required)
      refute time_tag(html) =~ ~s(required)
    end

    test "disabled reaches every part" do
      html = dt(disabled: true)
      assert value_tag(html) =~ "disabled"
      assert time_tag(html) =~ "disabled"
      assert tag(html, "data-date-text") =~ "disabled"
    end

    test "min and max go to the value, the date part (as dates) and the range message" do
      html = dt(min: ~N[2026-12-01 08:00:00], max: "2026-12-31T18:00")
      assert value_tag(html) =~ ~s(min="2026-12-01T08:00")
      assert value_tag(html) =~ ~s(max="2026-12-31T18:00")
      assert hook_tag(html) =~ ~s(data-min="2026-12-01T08:00")

      assert hook_tag(html) =~
               ~s(data-range-message="Pick a time between 01.12.2026 08:00 and 31.12.2026 18:00")

      assert tag(html, "data-date-value") =~ ~s(min="2026-12-01")
    end

    test "rest: phx-change goes to the value element, other attributes to the time text" do
      html = dt("phx-change": "changed", title: "When", "data-x": "1")
      assert value_tag(html) =~ ~s(phx-change="changed")
      assert value_tag(html) =~ ~s(data-x="1")
      refute time_tag(html) =~ "phx-change"
      assert time_tag(html) =~ ~s(title="When")
    end

    test "bare renders the control alone, the label as accessible names" do
      html = dt(bare: true, label: "From")
      refute html =~ "phx-feedback-for"
      refute html =~ ~s(class="label mb-2")
      assert value_tag(html) =~ ~s(aria-label="From")
      assert time_tag(html) =~ ~s(aria-label="Time for From")
    end

    test "a form field: name, id, value and errors" do
      form =
        to_form(%{"starts_at" => "2026-12-12T08:00"},
          as: :event,
          errors: [starts_at: {"is bad", []}]
        )

      assigns = %{form: form}

      html =
        render(~H"""
        <.datetime_input field={@form[:starts_at]} format="Y-m-d" time_format="H:i" />
        """)

      assert submitted(html) == %{"event[starts_at]" => "2026-12-12T08:00"}
      assert tag(html, "data-date-text") =~ ~s(id="event_starts_at")
      assert html =~ "is bad"
      assert time_tag(html) =~ ~s(data-has-errors="true")
    end
  end

  describe "values and zones" do
    test "a DateTime is shown in the zone, daylight saving per instant" do
      winter = dt(value: ~U[2026-12-12 17:00:00Z], zone: "Europe/Tallinn")
      assert value_tag(winter) =~ ~s(value="2026-12-12T19:00")
      summer = dt(value: ~U[2026-07-12 17:00:00Z], zone: "Europe/Tallinn")
      assert value_tag(summer) =~ ~s(value="2026-07-12T20:00")
    end

    test "a legacy offset zone shifts by its hours and goes to the hook as minutes" do
      html = dt(value: ~U[2026-12-12 17:00:00Z], zone: "-5")
      assert value_tag(html) =~ ~s(value="2026-12-12T12:00")
      assert hook_tag(html) =~ ~s(data-offset="-300")
      refute hook_tag(html) =~ "data-zone="
      assert hook_tag(dt(zone: "5.5")) =~ ~s(data-offset="330")
      assert hook_tag(dt(zone: "+2")) =~ ~s(data-offset="120")
      assert hook_tag(dt(zone: "0")) =~ ~s(data-offset="0")
    end

    test "an IANA zone goes to the hook by name" do
      html = dt(zone: "America/New_York")
      assert hook_tag(html) =~ ~s(data-zone="America/New_York")
      refute hook_tag(html) =~ "data-offset"
    end

    test "with no zone given the site's is used (unconfigured: UTC) and the notice says site time" do
      html = dt()
      assert hook_tag(html) =~ ~s(data-offset="0")
      assert hook_tag(html) =~ ~s|data-notice-prefix="Site time (UTC)."|
      assert hook_tag(html) =~ ~s|data-notice-value="Your time: {time} ({zone})."|
      assert hook_tag(html) =~ ~s(data-notice-empty="You are in {zone}.")
    end

    test "a given zone is named in the notice as such" do
      html = dt(zone: "America/New_York")
      assert hook_tag(html) =~ ~s(data-notice-prefix="Time in America/New York.")
    end

    test "notice: on by default, off with notice={false}" do
      assert hook_tag(dt()) =~ ~s(data-notice="true")
      assert dt() =~ ~s(id="starts-zone")
      assert time_tag(dt()) =~ ~s(aria-describedby="starts-time-hint starts-zone")
      html = dt(notice: false)
      refute hook_tag(html) =~ ~s(data-notice=")
      refute html =~ ~s(id="starts-zone")
    end

    test "zone_label puts the zone after the label" do
      html = dt(label: "Starts", zone: "Europe/Tallinn", zone_label: true)
      assert html =~ "(Europe/Tallinn)"
      assert dt(label: "Starts", zone_label: "site time") =~ "(site time)"
      refute tag(dt(label: "Starts"), ~s(class="label mb-2")) =~ "UTC"
      refute dt(label: "Starts") =~ ~s(<span class="text-base-content/60">)
    end

    test "a date alone is midnight; empty is empty" do
      assert value_tag(dt(value: ~D[2026-12-12])) =~ ~s(value="2026-12-12T00:00")
      assert value_tag(dt(value: "2026-12-12")) =~ ~s(value="2026-12-12T00:00")
      assert submitted(dt(value: nil)) == %{"event[starts_at]" => ""}
      refute time_tag(dt(value: "")) =~ "value="
    end

    test "an ISO string with an offset is an instant, shown in the zone" do
      html = dt(value: "2026-12-12T17:00:00Z", zone: "Europe/Tallinn")
      assert value_tag(html) =~ ~s(value="2026-12-12T19:00")
    end

    test "bad input echoed by a changeset stays visible to be corrected" do
      html = dt(value: "2026-12-12Tlate")
      assert tag(html, "data-date-text") =~ ~s(value="12.12.2026")
      assert time_tag(html) =~ ~s(value="late")
      assert value_tag(html) =~ ~s(value="2026-12-12Tlate")
    end
  end

  describe "empty state and the list of times" do
    test "empty_text goes to the date part; the time part stays blank" do
      html = dt(value: nil, empty_text: "Now")
      assert tag(html, "data-date-text") =~ ~s(placeholder="Now")
      refute time_tag(html) =~ "placeholder="
    end

    test "live_clock shows the time now in the zone in the empty time part" do
      html = dt(value: nil, empty_text: "Now", live_clock: true, zone: "Europe/Tallinn")
      assert hook_tag(html) =~ ~s(data-live-clock="true")
      [_, shown] = Regex.run(~r/placeholder="(\d{2}:\d{2})"/, time_tag(html))

      at = fn d ->
        DateTime.utc_now()
        |> DateTime.add(d * 60)
        |> TimeZone.shift("Europe/Tallinn")
        |> Calendar.strftime("%H:%M")
      end

      assert shown in [at.(-1), at.(0)]
    end

    test "a time_input puts empty_text and the clock together" do
      html = tm(value: nil, empty_text: "Now", live_clock: true)
      assert time_tag(html) =~ ~r/placeholder="Now · \d{2}:\d{2}"/
      assert hook_tag(html) =~ ~s(data-empty-text="Now")
      assert time_tag(tm(value: nil, empty_text: "Any time")) =~ ~s(placeholder="Any time")
    end

    test "default_time goes to the hook; \"now\" is passed as such" do
      assert hook_tag(dt(default_time: "now")) =~ ~s(data-default-time="now")
    end

    test "the clock button and the list: every time_step minutes" do
      html = dt(time_step: 15)
      assert html =~ ~s(data-dt-open)
      assert html =~ ~s(id="starts-time-times")
      assert length(Regex.scan(~r/data-dt-option=/, html)) == 96
      assert html =~ ~s(data-dt-option="23:45")
      assert length(Regex.scan(~r/data-dt-option=/, dt())) == 48
    end

    test "no list without suggestions, or on a disabled field" do
      refute dt(suggestions: false) =~ "data-dt-option"
      refute dt(disabled: true) =~ "data-dt-open"
    end
  end

  describe "time_input" do
    test "submits HH:MM through a named time input; the text has the caller's id" do
      html = tm()
      assert value_tag(html) =~ ~s(type="time")
      assert value_tag(html) =~ ~s(id="opens-value")
      assert time_tag(html) =~ ~s(id="opens")
      assert time_tag(html) =~ ~s(value="09:30")
      assert submitted(html) == %{"shop[opens]" => "09:30"}
      refute html =~ "PkDateInput"
    end

    test "12-hour" do
      assert time_tag(tm(time_format: "h:i A")) =~ ~s(value="09:30 AM")
    end

    test "the notice reads the time on `date`" do
      assert hook_tag(tm(date: ~D[2026-07-01])) =~ ~s(data-date="2026-07-01")
      assert hook_tag(tm()) =~ ~r/data-date="\d{4}-\d{2}-\d{2}"/
    end

    test "a DateTime gives its time in the zone; strings with seconds read" do
      assert time_tag(tm(value: ~U[2026-07-01 06:15:00Z], zone: "Europe/Tallinn")) =~
               ~s(value="09:15")

      assert value_tag(tm(value: "18:45:10")) =~ ~s(value="18:45")
    end

    test "min, max and the range message" do
      html = tm(min: ~T[08:00:00], max: "17:00")
      assert value_tag(html) =~ ~s(min="08:00")
      assert hook_tag(html) =~ ~s(data-range-message="Pick a time between 08:00 and 17:00")
    end

    test "text that is not a time is kept" do
      html = tm(value: "noonish")
      assert time_tag(html) =~ ~s(value="noonish")
    end
  end

  describe "helpers" do
    test "zone_name" do
      assert DatetimeInput.zone_name("America/New_York") == "America/New York"
      assert DatetimeInput.zone_name("0") == "UTC"
      assert DatetimeInput.zone_name("2") == "UTC+2"
      assert DatetimeInput.zone_name("-5") == "UTC−5"
      assert DatetimeInput.zone_name("5.5") == "UTC+5:30"
    end

    test "Utils.Date parse/format_datetime_local in the site zone (unconfigured: UTC)" do
      assert {:ok, ~U[2026-12-12 19:00:00Z]} =
               UtilsDate.parse_datetime_local("2026-12-12T19:00")

      assert UtilsDate.format_datetime_local(~U[2026-12-12 19:00:00Z]) ==
               "2026-12-12T19:00"

      assert UtilsDate.site_time_zone() == "0"
    end
  end
end
