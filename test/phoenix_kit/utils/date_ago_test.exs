defmodule PhoenixKit.Utils.DateAgoTest do
  @moduledoc """
  `ago/2`: how long ago a moment was, in the short ("5m ago") and the long
  ("5 minutes ago") style.
  """
  use ExUnit.Case, async: true

  alias PhoenixKit.Utils.Date, as: UtilsDate

  @backend PhoenixKitWeb.Gettext
  @day 86_400

  doctest PhoenixKit.Utils.Date, only: [ago: 2]

  defp in_locale(locale, fun), do: Gettext.with_locale(@backend, locale, fun)
  # The catalog's Plural-Forms header where it has one, else Gettext's rule
  # for the language (as the backend reads it).
  defp plural_info(locale, po) do
    case Expo.Messages.get_header(po, "Plural-Forms") do
      [] -> Gettext.Plural.init(%{locale: locale})
      header -> Gettext.Plural.init(%{locale: locale, plural_forms_header: Enum.join(header)})
    end
  end

  defp back(seconds), do: DateTime.add(DateTime.utc_now(), -seconds, :second)

  test "the short style is the default" do
    in_locale("en", fn ->
      assert UtilsDate.ago(back(5 * 60 + 5)) == "5m ago"
      assert UtilsDate.ago(back(5 * 60 + 5), :short) == "5m ago"
      assert UtilsDate.ago(back(3 * 3_600 + 5)) == "3h ago"
      assert UtilsDate.ago(back(2 * @day + 5)) == "2d ago"
    end)
  end

  test "the long style writes the words out, singular and plural" do
    in_locale("en", fn ->
      assert UtilsDate.ago(back(5), :long) == "just now"
      assert UtilsDate.ago(back(60 + 5), :long) == "1 minute ago"
      assert UtilsDate.ago(back(5 * 60 + 5), :long) == "5 minutes ago"
      assert UtilsDate.ago(back(3_600 + 5), :long) == "1 hour ago"
      assert UtilsDate.ago(back(3 * 3_600 + 5), :long) == "3 hours ago"
      assert UtilsDate.ago(back(@day + 5), :long) == "1 day ago"
      assert UtilsDate.ago(back(6 * @day + 5), :long) == "6 days ago"
    end)
  end

  test "the long style follows the language's plural forms" do
    in_locale("ru", fn ->
      assert UtilsDate.ago(back(60 + 5), :long) == "1 минуту назад"
      assert UtilsDate.ago(back(3 * 60 + 5), :long) == "3 минуты назад"
      assert UtilsDate.ago(back(5 * 60 + 5), :long) == "5 минут назад"
      assert UtilsDate.ago(back(21 * 60 + 5), :long) == "21 минуту назад"
    end)

    in_locale("et", fn ->
      assert UtilsDate.ago(back(3_600 + 5), :long) == "1 tund tagasi"
      assert UtilsDate.ago(back(2 * 3_600 + 5), :long) == "2 tundi tagasi"
    end)
  end

  test "from a week back both styles give the date" do
    moment = back(10 * @day)
    assert UtilsDate.ago(moment, :long) == UtilsDate.ago(moment, :short)
    refute UtilsDate.ago(moment, :long) =~ "ago"
  end

  test "nil is empty in both styles" do
    assert UtilsDate.ago(nil) == ""
    assert UtilsDate.ago(nil, :long) == ""
  end

  test "every locale core ships translates the long forms" do
    for locale <- Gettext.known_locales(@backend), locale != "en" do
      po = Expo.PO.parse_file!(Path.join(["priv/gettext", locale, "LC_MESSAGES/default.po"]))

      for id <- ["%{count} minute ago", "%{count} hour ago", "%{count} day ago"] do
        message =
          Enum.find(po.messages, fn m ->
            match?(%Expo.Message.Plural{obsolete: false}, m) and Enum.join(m.msgid) == id
          end)

        assert message, "#{locale}: #{id} missing"

        forms = Gettext.Plural.nplurals(plural_info(locale, po))
        filled = for {i, s} <- message.msgstr, Enum.join(s) != "", do: i
        assert Enum.sort(filled) == Enum.to_list(0..(forms - 1)), "#{locale}: #{id} forms"
      end
    end
  end
end
