defmodule PhoenixKit.Utils.DateStrftimeTest do
  @moduledoc """
  `strftime/3` writes month and weekday names in the current Gettext locale,
  and `format_date/2`'s `"F j, Y"` goes through it (it used to print English
  month names on every translated page).
  """
  use ExUnit.Case, async: true

  alias PhoenixKit.Utils.Date, as: UtilsDate

  @backend PhoenixKitWeb.Gettext

  doctest PhoenixKit.Utils.Date, only: [strftime: 3]

  defp in_locale(locale, fun), do: Gettext.with_locale(@backend, locale, fun)

  describe "strftime/3" do
    test "English matches Calendar.strftime/2" do
      for value <- [~N[2026-05-09 08:07:06], ~U[2026-12-27 23:59:00Z]],
          format <- ["%B %b %A %a", "%Y-%m-%d %H:%M", "%-d %B %Y"] do
        assert UtilsDate.strftime(value, format) == Calendar.strftime(value, format)
      end

      for value <- Enum.map(0..6, &Date.add(~D[2026-01-05], &1 * 33)),
          format <- ["%B %b %A %a", "%-d %B %Y"] do
        assert UtilsDate.strftime(value, format) == Calendar.strftime(value, format)
      end
    end

    test "names follow the locale" do
      in_locale("et", fn ->
        assert UtilsDate.strftime(~D[2026-12-30], "%A %-d. %B %Y") ==
                 "Kolmapäev 30. Detsember 2026"
      end)

      in_locale("de", fn ->
        assert UtilsDate.strftime(~D[2026-03-02], "%a, %-d. %b") == "Mo., 2. März"
      end)
    end

    test "an explicit option wins" do
      assert UtilsDate.strftime(~D[2026-03-02], "%B", month_names: fn _ -> "M" end) == "M"
    end
  end

  describe "format_date/2 with F j, Y" do
    test "is unchanged in English" do
      assert UtilsDate.format_date(~D[2024-01-15], "F j, Y") == "January 15, 2024"
    end

    test "writes the month in the current locale" do
      in_locale("et", fn ->
        assert UtilsDate.format_date(~D[2024-01-15], "F j, Y") == "Jaanuar 15, 2024"
      end)

      in_locale("ru", fn ->
        assert UtilsDate.format_datetime(~N[2024-09-02 10:00:00], "F j, Y") ==
                 "Сентябрь 2, 2024"
      end)
    end

    test "the numeric formats do not change" do
      in_locale("et", fn ->
        assert UtilsDate.format_date(~D[2024-01-15], "d.m.Y") == "15.01.2024"
        assert UtilsDate.format_date(~D[2024-01-15], "Y-m-d") == "2024-01-15"
      end)
    end
  end
end
