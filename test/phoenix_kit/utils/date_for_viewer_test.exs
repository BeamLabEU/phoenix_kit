defmodule PhoenixKit.Utils.DateForViewerTest do
  @moduledoc """
  `for_viewer/3`: a moment in the viewer's zone (their own, else the site's),
  in the site's date and time formats, read from the real settings table.
  """
  use PhoenixKit.DataCase, async: false

  alias PhoenixKit.Settings
  alias PhoenixKit.Users.Auth.{Scope, User}
  alias PhoenixKit.Utils.Date, as: UtilsDate

  @keys ["time_zone", "date_format", "time_format", "format_country"]

  defp put(key, value) do
    {:ok, _} = Settings.update_setting(key, value)
    PhoenixKit.Cache.invalidate_now(:settings, [key])
  end

  setup do
    on_exit(fn -> PhoenixKit.Cache.invalidate_now(:settings, @keys) end)
    # No format country: the `date_format` setting decides.
    put("format_country", "")
    put("time_zone", "0")
    put("date_format", "Y-m-d")
    put("time_format", "H:i")
    :ok
  end

  # 22:30 UTC on the last day of the year is 00:30 the next day in Tallinn.
  # A past year, so `:short` never meets it as "today".
  @late ~U[2025-12-31 22:30:15Z]

  test "with no viewer: the site zone and formats" do
    assert UtilsDate.for_viewer(@late, nil) == "2025-12-31 22:30"

    put("time_zone", "Europe/Tallinn")
    assert UtilsDate.for_viewer(@late, nil) == "2026-01-01 00:30"
  end

  test "the viewer's own zone wins over the site's" do
    put("time_zone", "Europe/Tallinn")
    user = %User{user_timezone: "America/New_York"}

    assert UtilsDate.for_viewer(@late, user) == "2025-12-31 17:30"
    assert UtilsDate.for_viewer(@late, %Scope{user: user}) == "2025-12-31 17:30"
  end

  test "a viewer without a zone of their own gets the site's" do
    put("time_zone", "Europe/Tallinn")

    assert UtilsDate.for_viewer(@late, %Scope{user: %User{user_timezone: nil}}) ==
             "2026-01-01 00:30"
  end

  test "a NaiveDateTime is read as UTC" do
    put("time_zone", "Europe/Tallinn")
    assert UtilsDate.for_viewer(~N[2025-12-31 22:30:00], nil) == "2026-01-01 00:30"
  end

  test ":as picks the part, :seconds adds seconds" do
    assert UtilsDate.for_viewer(@late, nil, as: :date) == "2025-12-31"
    assert UtilsDate.for_viewer(@late, nil, as: :time) == "22:30"
    assert UtilsDate.for_viewer(@late, nil, as: :time, seconds: true) == "22:30:15"

    put("time_format", "h:i A")
    assert UtilsDate.for_viewer(@late, nil, as: :time, seconds: true) == "10:30:15 PM"

    Gettext.with_locale(PhoenixKitWeb.Gettext, "zh", fn ->
      assert UtilsDate.for_viewer(@late, nil, as: :time) == "10:30 下午"
    end)
  end

  test ":short is the time today and the date otherwise" do
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    short = UtilsDate.for_viewer(now, nil, as: :short)

    # The site zone is UTC here; skip the check if midnight passed meanwhile.
    if Date.utc_today() == DateTime.to_date(now),
      do: assert(short == UtilsDate.for_viewer(now, nil, as: :time))

    assert UtilsDate.for_viewer(@late, nil, as: :short) == "2025-12-31"
  end

  test "the date format and month names follow settings and locale" do
    put("date_format", "F j, Y")

    Gettext.with_locale(PhoenixKitWeb.Gettext, "et", fn ->
      assert UtilsDate.for_viewer(@late, nil, as: :date) == "Detsember 31, 2025"
    end)
  end

  test "format_time/2 knows the seconds formats" do
    assert UtilsDate.format_time(~T[15:30:09], "H:i:s") == "15:30:09"
    assert UtilsDate.format_time(~T[15:30:09], "h:i:s A") == "03:30:09 PM"
  end

  test "nil is the :empty text" do
    assert UtilsDate.for_viewer(nil, nil) == ""
    assert UtilsDate.for_viewer(nil, nil, empty: "—") == "—"
  end
end
