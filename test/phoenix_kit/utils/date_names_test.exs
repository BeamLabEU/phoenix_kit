defmodule PhoenixKit.Utils.DateNamesTest do
  @moduledoc """
  Month and weekday names in the current Gettext locale.
  """
  use ExUnit.Case, async: true

  alias PhoenixKit.Utils.Date, as: UtilsDate

  @backend PhoenixKitWeb.Gettext

  doctest PhoenixKit.Utils.Date, only: [month_name: 2, weekday_name: 2]

  defp in_locale(locale, fun), do: Gettext.with_locale(@backend, locale, fun)

  @months ~w(January February March April May June July August September October November December)
  @weekdays ~w(Monday Tuesday Wednesday Thursday Friday Saturday Sunday Mon Tue Wed Thu Fri Sat Sun)

  # Gettext falls back to the msgid when a translation is missing, which an
  # English-looking name (de "August") can't tell apart; read the catalogs.
  test "every locale core ships translates every name" do
    for locale <- Gettext.known_locales(@backend), locale != "en" do
      po = Expo.PO.parse_file!(Path.join(["priv/gettext", locale, "LC_MESSAGES/default.po"]))

      translated =
        for %Expo.Message.Singular{obsolete: false} = m <- po.messages,
            Enum.join(m.msgstr) != "",
            into: MapSet.new(),
            do: {m.msgctxt && Enum.join(m.msgctxt), Enum.join(m.msgid)}

      for name <- @months,
          do: assert({"month", name} in translated, "#{locale}: month #{name}")

      for name <- @months,
          do: assert({"month in a date", name} in translated, "#{locale}: in-date #{name}")

      for name <- ~w(Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec),
          do: assert({"short month in a date", name} in translated, "#{locale}: short #{name}")

      for name <- ~w(AM PM),
          do: assert({"time of day", name} in translated, "#{locale}: #{name}")

      for name <- @weekdays,
          do: assert({nil, name} in translated, "#{locale}: #{name}")
    end
  end

  describe "month_name/2" do
    test "the full English names" do
      assert Enum.map(1..12, &UtilsDate.month_name/1) ==
               ~w(January February March April May June July August September October November December)
    end

    test "the short style is short_month/1" do
      for m <- 1..12, do: assert(UtilsDate.month_name(m, :short) == UtilsDate.short_month(m))
    end

    test "takes anything with a month" do
      assert UtilsDate.month_name(~D[2026-07-04]) == "July"
      assert UtilsDate.month_name(~U[2026-11-04 10:00:00Z]) == "November"
      assert UtilsDate.month_name(~N[2026-02-04 10:00:00], :short) == "Feb"
    end

    test "is translated, and the full May is not the short one" do
      in_locale("et", fn ->
        assert UtilsDate.month_name(1) == "Jaanuar"
        assert UtilsDate.month_name(12) == "Detsember"
      end)

      in_locale("es", fn ->
        assert UtilsDate.month_name(5) == "mayo"
        assert UtilsDate.month_name(5, :short) == "may"
      end)
    end

    test ":in_date is the standalone name in English and declines where the language does" do
      assert Enum.map(1..12, &UtilsDate.month_name(&1, :in_date)) ==
               Enum.map(1..12, &UtilsDate.month_name/1)

      in_locale("ru", fn ->
        assert UtilsDate.month_name(~D[2026-09-01], :in_date) == "сентября"
      end)

      for locale <- Gettext.known_locales(@backend), locale != "en" do
        in_locale(locale, fn ->
          names = Enum.map(1..12, &UtilsDate.month_name(&1, :in_date))
          assert Enum.uniq(names) == names, "#{locale}: #{inspect(names)}"
          refute "January" in names, "#{locale}: #{inspect(names)}"
        end)
      end
    end

    test "every locale core ships has all twelve" do
      for locale <- Gettext.known_locales(@backend), locale != "en" do
        in_locale(locale, fn ->
          names = Enum.map(1..12, &UtilsDate.month_name/1)
          assert Enum.uniq(names) == names, "#{locale}: #{inspect(names)}"
          # Some names are English words too (de "August"); January is not.
          refute "January" in names, "#{locale}: #{inspect(names)}"
        end)
      end
    end
  end

  describe "weekday_name/2" do
    test "ISO numbering, Monday first" do
      assert Enum.map(1..7, &UtilsDate.weekday_name/1) ==
               ~w(Monday Tuesday Wednesday Thursday Friday Saturday Sunday)

      assert Enum.map(1..7, &UtilsDate.weekday_name(&1, :short)) ==
               ~w(Mon Tue Wed Thu Fri Sat Sun)
    end

    test "takes a date, a DateTime or a NaiveDateTime" do
      # 2026-12-30 is a Wednesday.
      assert UtilsDate.weekday_name(~D[2026-12-30]) == "Wednesday"
      assert UtilsDate.weekday_name(~U[2026-12-30 23:00:00Z], :short) == "Wed"
      assert UtilsDate.weekday_name(~N[2026-12-27 00:00:00]) == "Sunday"
    end

    test "is translated" do
      in_locale("de", fn ->
        assert UtilsDate.weekday_name(1) == "Montag"
        assert UtilsDate.weekday_name(1, :short) == "Mo."
      end)

      in_locale("ru", fn -> assert UtilsDate.weekday_name(7) == "Воскресенье" end)
    end

    test "every locale core ships has all seven, both styles" do
      for locale <- Gettext.known_locales(@backend), locale != "en", style <- [:full, :short] do
        in_locale(locale, fn ->
          names = Enum.map(1..7, &UtilsDate.weekday_name(&1, style))
          assert Enum.uniq(names) == names, "#{locale} #{style}: #{inspect(names)}"
          refute "Monday" in names or "Mon" in names, "#{locale} #{style}: #{inspect(names)}"
        end)
      end
    end
  end
end
