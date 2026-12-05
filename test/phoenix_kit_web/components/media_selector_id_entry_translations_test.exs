defmodule PhoenixKitWeb.Live.Components.MediaSelectorIdEntryTranslationsTest do
  @moduledoc """
  The media selector's "Enter a media ID…" lines: each is in the source, in
  the template (.pot), and translated in every shipped locale. A missing entry
  would only show as English text. `en` is the source language and keeps an
  empty msgstr.
  """
  use ExUnit.Case, async: true

  @sources ~w(
    lib/phoenix_kit_web/live/components/media_selector_modal.ex
    lib/phoenix_kit_web/live/components/media_selector_modal.html.heex
  )
  @msgids [
    "More options",
    "Enter a media ID…",
    "Media ID",
    "Use",
    "Enter a media ID.",
    "That is not a valid media ID.",
    "No file with that ID",
    "That file is not an image.",
    "That file is not a video.",
    "That file is not an audio file.",
    "That file is not the right type."
  ]
  @locales ~w(de es et fr it pl ru uk zh)
  @root Path.expand("../../..", __DIR__)

  defp catalogue(path) do
    {:ok, po} = Expo.PO.parse_file(Path.join(@root, path))

    for %Expo.Message.Singular{} = message <- po.messages, into: %{} do
      {IO.iodata_to_binary(message.msgid),
       {IO.iodata_to_binary(message.msgstr), Expo.Message.has_flag?(message, "fuzzy")}}
    end
  end

  test "every line is a gettext call in the picker's source" do
    source = Enum.map_join(@sources, "\n", &File.read!(Path.join(@root, &1)))

    for msgid <- @msgids,
        do: assert(source =~ ~s{gettext("#{msgid}"}, "#{inspect(msgid)} is not in the source")
  end

  test "the template (.pot) has every line" do
    template = catalogue("priv/gettext/default.pot")
    for msgid <- @msgids, do: assert(Map.has_key?(template, msgid), msgid)
  end

  test "en keeps every msgstr empty" do
    catalogue = catalogue("priv/gettext/en/LC_MESSAGES/default.po")
    for msgid <- @msgids, do: assert(Map.fetch!(catalogue, msgid) == {"", false}, msgid)
  end

  for locale <- @locales do
    test "#{locale} translates every line, none fuzzy" do
      catalogue = catalogue("priv/gettext/#{unquote(locale)}/LC_MESSAGES/default.po")

      for msgid <- @msgids do
        assert {msgstr, false} = Map.get(catalogue, msgid, {nil, false}),
               "#{unquote(locale)}: #{inspect(msgid)} is fuzzy"

        assert is_binary(msgstr) and msgstr != "", "#{unquote(locale)} lacks #{inspect(msgid)}"
      end
    end
  end
end
