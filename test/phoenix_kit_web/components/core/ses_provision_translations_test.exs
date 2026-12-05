defmodule PhoenixKitWeb.Components.Core.SESProvisionTranslationsTest do
  @moduledoc """
  Every string of the "Temporary admin key" way (the component and the tab's
  definition in the provider list) is in the template and translated, not fuzzy,
  in the nine shipped locales, with its `%{...}` placeholders and its links
  intact. Nothing checks the catalogues on their own and a missing entry only
  shows as English in the browser, so this reads the `gettext/1` calls of the
  sources and looks each msgid up. `en` is the source language and keeps empty
  msgstr values.
  """
  use ExUnit.Case, async: true

  @locales ~w(de es et fr it pl ru uk zh)
  @root Path.expand("../../../..", __DIR__)
  @component "lib/phoenix_kit_web/components/core/ses_provision.ex"
  @providers "lib/phoenix_kit/integrations/providers.ex"

  defp read(path), do: File.read!(Path.join(@root, path))

  defp msgids(code) do
    ~r/(?<![a-z_])gettext\(\s*"((?:[^"\\]|\\.)*)"/s
    |> Regex.scan(code)
    |> Enum.map(fn [_, msgid] -> String.replace(msgid, ~S(\"), ~S(")) end)
  end

  # The tab's own definition: from its key to the next way's.
  defp tab_msgids do
    [_, after_key] = String.split(read(@providers), "key: :admin_provision", parts: 2)
    [tab, _] = String.split(after_key, "key: :by_hand", parts: 2)
    msgids(tab)
  end

  defp source_msgids, do: Enum.uniq(msgids(read(@component)) ++ tab_msgids())

  defp catalogue(path) do
    {:ok, po} = Expo.PO.parse_file(Path.join(@root, path))

    for %Expo.Message.Singular{} = message <- po.messages, into: %{} do
      {IO.iodata_to_binary(message.msgid), message}
    end
  end

  defp placeholders(text),
    do: ~r/%\{[a-z_]+\}/ |> Regex.scan(text) |> List.flatten() |> Enum.sort()

  defp links(text), do: ~r{\]\((https://[^)]+)\)} |> Regex.scan(text) |> Enum.map(&List.last/1)

  test "the sources have the strings this test is about" do
    ids = source_msgids()
    assert length(ids) >= 38
    assert "Temporary admin key" in ids
    assert "Set up with this key" in ids
    assert "Delete this admin key when the setup is done" in ids
    assert Enum.any?(ids, &String.contains?(&1, "IAMFullAccess"))
  end

  test "every string is in the template" do
    pot = catalogue("priv/gettext/default.pot")
    assert source_msgids() -- Map.keys(pot) == []
  end

  for locale <- @locales do
    test "#{locale}: every string is translated, not fuzzy, with its placeholders and links" do
      catalogue = catalogue("priv/gettext/#{unquote(locale)}/LC_MESSAGES/default.po")

      problems =
        for msgid <- source_msgids(), reduce: [] do
          problems ->
            case Map.fetch(catalogue, msgid) do
              :error ->
                ["missing: #{msgid}" | problems]

              {:ok, message} ->
                msgstr = IO.iodata_to_binary(message.msgstr)

                cond do
                  msgstr == "" ->
                    ["empty: #{msgid}" | problems]

                  "fuzzy" in List.flatten(message.flags) ->
                    ["fuzzy: #{msgid}" | problems]

                  placeholders(msgstr) != placeholders(msgid) ->
                    ["placeholders: #{msgid}" | problems]

                  links(msgstr) != links(msgid) ->
                    ["links: #{msgid}" | problems]

                  true ->
                    problems
                end
            end
        end

      assert problems == []
    end
  end

  test "en has the strings, with empty msgstr as the source language does" do
    catalogue = catalogue("priv/gettext/en/LC_MESSAGES/default.po")

    for msgid <- source_msgids() do
      assert %{msgstr: msgstr} = Map.fetch!(catalogue, msgid)
      assert IO.iodata_to_binary(msgstr) == ""
    end
  end
end
