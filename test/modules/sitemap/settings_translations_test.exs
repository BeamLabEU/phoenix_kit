defmodule PhoenixKit.Modules.Sitemap.SettingsTranslationsTest do
  use ExUnit.Case, async: true

  @catalogues Path.expand("../../../priv/gettext", __DIR__)
  @pages [
    "lib/modules/sitemap/web/settings.ex",
    "lib/modules/sitemap/web/settings.html.heex"
  ]

  test "every translated locale covers the Sitemap settings page and keeps its placeholders" do
    {:ok, template} = Expo.PO.parse_file(Path.join(@catalogues, "default.pot"))

    ids =
      for message <- template.messages,
          Enum.any?(List.flatten(message.references), fn {file, _} -> file in @pages end),
          do: message

    assert Enum.any?(ids, &(msgid(&1) == "IndexNow"))

    for locale <- Gettext.known_locales(PhoenixKitWeb.Gettext) -- ["en"] do
      {:ok, po} = Expo.PO.parse_file(Path.join(@catalogues, "#{locale}/LC_MESSAGES/default.po"))
      translations = Map.new(po.messages, &{msgid(&1), &1})

      for message <- ids do
        id = msgid(message)
        values = message_strings(Map.get(translations, id))

        assert values != [] and Enum.all?(values, &(String.trim(&1) != "")),
               "#{locale} lacks #{inspect(id)}"

        for value <- values do
          assert placeholders(value) == placeholders(id),
                 "#{locale} changed placeholders in #{inspect(id)}"
        end
      end
    end
  end

  defp msgid(message), do: IO.iodata_to_binary(message.msgid)

  defp message_strings(nil), do: []
  defp message_strings(%Expo.Message.Singular{msgstr: s}), do: [IO.iodata_to_binary(s)]

  defp message_strings(%Expo.Message.Plural{msgstr: forms}),
    do: forms |> Map.values() |> Enum.map(&IO.iodata_to_binary/1)

  defp placeholders(text), do: ~r/%\{[^}]+\}/ |> Regex.scan(text) |> Enum.sort()
end
