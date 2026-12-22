defmodule PhoenixKitWeb.Components.Core.SESRegionCheckTranslationsTest do
  @moduledoc """
  Every string of the Amazon SES region check (the component, its state module
  and the region field of the provider definition) is in the template and
  translated, not fuzzy, in the nine shipped locales, with its `%{...}`
  placeholders intact. Nothing checks the catalogues on their own and a missing
  entry only shows as English in the browser, so this reads the `gettext/1` calls
  of the sources and looks each msgid up. `en` is the source language and keeps
  empty msgstr values. The component the check replaced is gone from the
  catalogues too.
  """
  use ExUnit.Case, async: true

  @locales ~w(de es et fr it pl ru uk zh)
  @root Path.expand("../../../..", __DIR__)
  @sources [
    "lib/phoenix_kit_web/components/core/ses_region_check.ex",
    "lib/phoenix_kit_web/live/integrations/ses_region_check_state.ex"
  ]
  @providers "lib/phoenix_kit/integrations/providers.ex"

  defp read(path), do: File.read!(Path.join(@root, path))

  defp msgids(code) do
    ~r/(?<![a-z_])gettext\(\s*"((?:[^"\\]|\\.)*)"/s
    |> Regex.scan(code)
    |> Enum.map(fn [_, msgid] -> String.replace(msgid, ~S(\"), ~S(")) end)
  end

  defp source_msgids do
    # The region field of the provider definition: its prompt, a few lines before
    # the `on_change` that names the select's event.
    [before_event, _] =
      String.split(read(@providers), ~s(on_change: "aws_region_changed"), parts: 2)

    field = before_event |> String.split("\n") |> Enum.take(-6) |> Enum.join("\n")

    (Enum.flat_map(@sources, &msgids(read(&1))) ++ msgids(field)) |> Enum.uniq()
  end

  # The msgids of the `ngettext` calls, which `msgids/1` does not read: their
  # singular form is the msgid the catalogues carry as a plural entry.
  defp source_plural_msgids do
    @sources
    |> Enum.flat_map(fn source ->
      ~r/(?<![a-z_])ngettext\(\s*"((?:[^"\\]|\\.)*)"/s
      |> Regex.scan(read(source))
      |> Enum.map(fn [_, msgid] -> String.replace(msgid, ~S(\\\"), ~S(")) end)
    end)
    |> Enum.uniq()
  end

  defp catalogue(path) do
    {:ok, po} = Expo.PO.parse_file(Path.join(@root, path))

    for %Expo.Message.Singular{} = message <- po.messages, into: %{} do
      {IO.iodata_to_binary(message.msgid), message}
    end
  end

  defp plurals(path) do
    {:ok, po} = Expo.PO.parse_file(Path.join(@root, path))

    for %Expo.Message.Plural{} = message <- po.messages, into: %{} do
      {IO.iodata_to_binary(message.msgid), message}
    end
  end

  defp placeholders(text),
    do: ~r/%\{[a-z_]+\}/ |> Regex.scan(text) |> List.flatten() |> Enum.sort()

  test "the sources have the strings this test is about" do
    ids = source_msgids()
    assert length(ids) >= 30
    assert "Check regions" in ids
    assert "Choose a region" in ids
    assert "Choose a region." in ids
    assert "No answer (AWS busy, try again)" in ids
  end

  test "every string is in the template" do
    pot = catalogue("priv/gettext/default.pot")
    assert source_msgids() -- Map.keys(pot) == []
  end

  test "every plural is in the template" do
    assert source_plural_msgids() != []
    pot = plurals("priv/gettext/default.pot")
    assert source_plural_msgids() -- Map.keys(pot) == []
  end

  for locale <- @locales do
    test "#{locale}: every string is translated, not fuzzy, with its placeholders" do
      locale = unquote(locale)
      catalogue = catalogue("priv/gettext/#{locale}/LC_MESSAGES/default.po")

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

                  true ->
                    problems
                end
            end
        end

      assert problems == []
    end

    test "#{locale}: the '+N more' plural of the domains list is translated" do
      plural = plurals("priv/gettext/#{unquote(locale)}/LC_MESSAGES/default.po")["+%{count} more"]
      assert plural
      assert Enum.all?(Map.values(plural.msgstr), &(IO.iodata_to_binary(&1) != ""))
    end
  end

  test "en has the strings, with empty msgstr as the source language does" do
    catalogue = catalogue("priv/gettext/en/LC_MESSAGES/default.po")

    for msgid <- source_msgids() do
      assert %{msgstr: msgstr} = Map.fetch!(catalogue, msgid)
      assert IO.iodata_to_binary(msgstr) == ""
    end
  end

  test "nothing still points at the removed region component" do
    paths = [
      "priv/gettext/default.pot"
      | Enum.map(["en" | @locales], &"priv/gettext/#{&1}/LC_MESSAGES/default.po")
    ]

    for path <- paths do
      refute read(path) =~ "aws_region_select", path
    end

    for msgid <- ["AWS Region", "Loading regions...", "Select a region (optional)"],
        path <- paths do
      refute Map.has_key?(catalogue(path), msgid), "#{path} still carries #{inspect(msgid)}"
    end
  end
end
