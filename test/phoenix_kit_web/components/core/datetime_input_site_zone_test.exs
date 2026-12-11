defmodule PhoenixKitWeb.Components.Core.DatetimeInputSiteZoneTest do
  @moduledoc """
  `<.datetime_input>` / `<.time_input>` read the site's `time_zone` and
  `time_format` from the real settings table (IANA ids and legacy offsets).
  """

  use PhoenixKit.DataCase, async: false

  import Phoenix.Component, only: [sigil_H: 2]
  import Phoenix.LiveViewTest, only: [rendered_to_string: 1]
  import PhoenixKitWeb.Components.Core.DatetimeInput

  alias PhoenixKit.Settings
  alias PhoenixKit.Utils.Date, as: UtilsDate

  @keys ["time_zone", "time_format"]

  defp put(key, value) do
    {:ok, _} = Settings.update_setting(key, value)
    PhoenixKit.Cache.invalidate_now(:settings, [key])
  end

  setup do
    on_exit(fn -> PhoenixKit.Cache.invalidate_now(:settings, @keys) end)
    :ok
  end

  defp dt(value) do
    assigns = %{value: value}
    rendered_to_string(~H|<.datetime_input id="s" name="s" value={@value} format="Y-m-d" />|)
  end

  test "an IANA site zone: the instant shown in it, the hook told its name" do
    put("time_zone", "Europe/Tallinn")
    html = dt(~U[2026-07-01 06:00:00Z])
    assert html =~ ~s(value="2026-07-01T09:00")
    assert html =~ ~s(data-zone="Europe/Tallinn")
    assert html =~ ~s|data-notice-prefix="Site time (Europe/Tallinn)."|
  end

  test "a legacy offset site zone: 0 and -5" do
    put("time_zone", "0")
    assert dt(~U[2026-07-01 06:00:00Z]) =~ ~s(value="2026-07-01T06:00")
    assert dt(nil) =~ ~s(data-offset="0")

    put("time_zone", "-5")
    html = dt(~U[2026-07-01 06:00:00Z])
    assert html =~ ~s(value="2026-07-01T01:00")
    assert html =~ ~s(data-offset="-300")
    assert html =~ ~s|Site time (UTC−5).|
  end

  test "the site's 12-hour clock" do
    put("time_format", "h:i A")
    html = dt(~N[2026-07-01 18:05:00])
    assert html =~ ~s(value="06:05 PM")
    assert html =~ ~s(data-time-format="h:i A")
  end

  test "Utils.Date parse/format_datetime_local/1 use the site zone" do
    put("time_zone", "Europe/Tallinn")

    assert {:ok, ~U[2026-07-01 06:00:00Z]} =
             UtilsDate.parse_datetime_local("2026-07-01T09:00")

    assert UtilsDate.format_datetime_local(~U[2026-12-01 06:00:00Z]) ==
             "2026-12-01T08:00"
  end

  test "a stored zone that is neither an IANA id nor an offset reads as UTC on both sides" do
    # Settings.update_setting/2 does not validate; the admin form does.
    # Shown as UTC and parsed as UTC, not shown as UTC and refused on save.
    put("time_zone", "+5:45")
    assert UtilsDate.site_time_zone() == "0"
    assert dt(~U[2026-07-01 06:00:00Z]) =~ ~s(value="2026-07-01T06:00")
    assert {:ok, ~U[2026-07-01 06:00:00Z]} = UtilsDate.parse_datetime_local("2026-07-01T06:00")
  end
end
