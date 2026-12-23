defmodule PhoenixKitWeb.Live.Settings.ConsoleTranslationsTest do
  use ExUnit.Case, async: true

  @catalogues Path.expand("../../../../priv/gettext", __DIR__)
  # The page, and the titles and descriptions of core's own shared items it shows.
  @pages [
    "lib/phoenix_kit_web/live/settings/console.ex",
    "lib/phoenix_kit/console_agent/core_items.ex"
  ]

  test "every translated locale covers the Console page and keeps its placeholders" do
    {:ok, template} = Expo.PO.parse_file(Path.join(@catalogues, "default.pot"))

    ids =
      for %Expo.Message.Singular{} = message <- template.messages,
          Enum.any?(List.flatten(message.references), fn {file, _} -> file in @pages end),
          do: IO.iodata_to_binary(message.msgid)

    assert "Confirm and link" in ids
    assert "Site details" in ids

    for locale <- Gettext.known_locales(PhoenixKitWeb.Gettext) -- ["en"] do
      {:ok, po} = Expo.PO.parse_file(Path.join(@catalogues, "#{locale}/LC_MESSAGES/default.po"))

      translations =
        for %Expo.Message.Singular{} = message <- po.messages, into: %{} do
          {IO.iodata_to_binary(message.msgid), IO.iodata_to_binary(message.msgstr)}
        end

      for id <- ids do
        value = Map.get(translations, id, "")
        assert String.trim(value) != "", "#{locale} lacks #{inspect(id)}"

        assert placeholders(value) == placeholders(id),
               "#{locale} changed placeholders in #{inspect(id)}"
      end
    end
  end

  defp placeholders(text), do: ~r/%\{[^}]+\}/ |> Regex.scan(text) |> Enum.sort()
end
