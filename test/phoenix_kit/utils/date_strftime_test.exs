defmodule PhoenixKit.Utils.DateStrftimeTest do
  @moduledoc """
  `strftime/3` writes month and weekday names in the current Gettext locale,
  and `format_date/2`'s `"F j, Y"` goes through it (it used to print English
  month names on every translated page).
  """
  use ExUnit.Case, async: true

  alias PhoenixKit.Utils.Date, as: UtilsDate

  @backend PhoenixKitWeb.Gettext

  doctest PhoenixKit.Utils.Date, only: [strftime: 3, am_pm: 1]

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
                 "Kolmapäev 30. detsember 2026"
      end)

      in_locale("de", fn ->
        assert UtilsDate.strftime(~D[2026-03-02], "%a, %-d. %b") == "Mo., 2. März"
      end)
    end

    test "an explicit option wins" do
      assert UtilsDate.strftime(~D[2026-03-02], "%B", month_names: fn _ -> "M" end) == "M"
      assert UtilsDate.strftime(~D[2026-03-02], "%-d %B", month_names: fn _ -> "M" end) == "2 M"
    end
  end

  describe "strftime/3: the month inside a date" do
    test "ru, uk and et read as a date after the day, as a heading without it" do
      for {locale, date, heading} <- [
            {"ru", "15 января 2024", "Январь 2024"},
            {"uk", "15 січня 2024", "січень 2024"},
            {"et", "15. jaanuar 2024", "Jaanuar 2024"},
            {"pl", "15 stycznia 2024", "styczeń 2024"}
          ] do
        in_locale(locale, fn ->
          format = if locale == "et", do: "%-d. %B %Y", else: "%-d %B %Y"
          assert UtilsDate.strftime(~D[2024-01-15], format) == date
          assert UtilsDate.strftime(~D[2024-01-15], "%B %Y") == heading
        end)
      end
    end

    test "every day directive counts: padded, unpadded and space-padded" do
      in_locale("ru", fn ->
        assert UtilsDate.strftime(~D[2024-03-05], "%d %B") == "05 марта"
        assert UtilsDate.strftime(~D[2024-03-05], "%_d %B") == " 5 марта"
        assert UtilsDate.strftime(~D[2024-03-05], "%A, %-d %B") == "Вторник, 5 марта"
      end)
    end

    test "a month before the day stays the standalone name" do
      in_locale("ru", fn ->
        assert UtilsDate.strftime(~D[2024-01-15], "%B %-d, %Y") == "Январь 15, 2024"
      end)
    end

    test "each %B looks at the day before it, and %% is not a day" do
      in_locale("ru", fn ->
        assert UtilsDate.strftime(~D[2024-01-15], "%B %Y / %d %B") == "Январь 2024 / 15 января"
        assert UtilsDate.strftime(~D[2024-01-15], "%%d %B") == "%d Январь"
        assert UtilsDate.strftime(~D[2024-01-15], "%-d %B, %B") == "15 января, Январь"
        assert UtilsDate.strftime(~D[2024-01-15], "") == ""
        assert UtilsDate.strftime(~D[2024-01-15], "%1%d %B") == "%d Январь"
        assert UtilsDate.strftime(~D[2024-01-15], "%1%%d %B") == "%15 января"

        assert UtilsDate.strftime(~D[2024-01-15], "%d %B / %x", preferred_date: "%d %B") ==
                 "15 января / 15 января"

        assert UtilsDate.strftime(~D[2024-01-15], "%x") == "2024-01-15"
      end)
    end

    test "in_date: forces it either way" do
      in_locale("ru", fn ->
        assert UtilsDate.strftime(~D[2024-01-15], "%-d %B", in_date: false) == "15 Январь"
        assert UtilsDate.strftime(~D[2024-01-15], "%B", in_date: true) == "января"
      end)
    end

    test "English is the same either way" do
      for format <- ["%-d %B %Y", "%B %-d, %Y", "%d %B"] do
        assert UtilsDate.strftime(~D[2024-01-15], format) ==
                 Calendar.strftime(~D[2024-01-15], format)
      end
    end
  end

  describe "AM / PM" do
    test "English is Calendar.strftime's, and format_time stays English everywhere" do
      for t <- [~T[03:30:00], ~T[15:30:00]], format <- ["%I:%M %p", "%I:%M %P"] do
        assert UtilsDate.strftime(t, format) == Calendar.strftime(t, format)
      end

      # The date-time field reads this text back, and its hook knows only AM/PM.
      for locale <- ["en", "uk", "zh"] do
        in_locale(locale, fn ->
          assert UtilsDate.format_time(~T[15:30:00], "h:i A") == "03:30 PM"
        end)
      end
    end

    test "follows the locale in strftime" do
      in_locale("uk", fn ->
        assert UtilsDate.strftime(~T[09:05:00], "%I:%M %p") == "09:05 ДП"
        assert UtilsDate.strftime(~T[15:30:00], "%I:%M %P") == "03:30 пп"
      end)

      in_locale("es", fn ->
        assert UtilsDate.am_pm(:pm) == "p. m."
      end)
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
