defmodule PhoenixKitWeb.Components.Core.SESInstructionsTranslationsTest do
  @moduledoc """
  Every string of the Amazon SES setup instructions (the tabs, the CloudShell
  script panel, the steps and notes of the provider definition) is in the
  template and translated, not fuzzy, in the nine shipped locales, with its
  `%{...}` placeholders, its `{console_host}`-style link variables, its link
  targets and its `**bold**` marks intact (a translation that breaks a link or
  loses a variable breaks the page, not just the wording). `en` keeps empty
  msgstr values. The strings the new instructions replaced are gone from every
  catalogue.

  Nothing checks the catalogues on their own and a missing entry only shows as
  English in the browser, so this reads the `gettext/1` calls of the sources and
  looks each msgid up.
  """
  use ExUnit.Case, async: true

  @locales ~w(de es et fr it pl ru uk zh)
  @root Path.expand("../../../..", __DIR__)

  @replaced [
    "Create an IAM user with the setup policy",
    "Create an IAM user with the sending policy",
    "Create an access key for that user (Security credentials → Create access key) and paste the ID and secret above",
    "In the [SES console](https://console.aws.amazon.com/ses/home#/identities) verify your domain or sender address — SES refuses to send from unverified identities"
  ]

  defp read(path), do: File.read!(Path.join(@root, path))

  defp msgids(code) do
    ~r/(?<![a-z_])gettext\(\s*"((?:[^"\\]|\\.)*)"/s
    |> Regex.scan(code)
    |> Enum.map(fn [_, msgid] -> String.replace(msgid, ~S(\"), ~S(")) end)
  end

  defp between(code, from, until) do
    [_, after_from] = String.split(code, from, parts: 2)
    [slice, _] = String.split(after_from, until, parts: 2)
    slice
  end

  defp source_msgids do
    providers =
      "lib/phoenix_kit/integrations/providers.ex"
      |> read()
      |> between("defp aws_ses do", "defp cloudflare_turnstile do")
      |> String.split("instructions: [", parts: 2)
      |> List.last()

    panel =
      "lib/phoenix_kit_web/components/core/integrations_ui.ex"
      |> read()
      |> between("defp cloudshell_script(assigns)", "defp copy_block(assigns)")

    Enum.uniq(msgids(providers) ++ msgids(panel))
  end

  defp catalogue(path) do
    {:ok, po} = Expo.PO.parse_file(Path.join(@root, path))

    for %Expo.Message.Singular{} = message <- po.messages, into: %{} do
      {IO.iodata_to_binary(message.msgid), message}
    end
  end

  defp scan(regex, text), do: regex |> Regex.scan(text) |> List.flatten() |> Enum.sort()

  defp placeholders(text), do: scan(~r/%\{[a-z_]+\}/, text)
  defp link_variables(text), do: scan(~r/\{[a-z_]+\}/, text)
  defp link_targets(text), do: scan(~r/\]\(([^)]+)\)/, text)
  defp bold_marks(text), do: text |> String.split("**") |> length()

  test "the sources have the strings this test is about" do
    ids = source_msgids()

    assert length(ids) >= 19
    assert "Choose the region first" in ids
    assert "CloudShell script (recommended)" in ids
    assert "IAM user name" in ids
    assert Enum.any?(ids, &String.contains?(&1, "{console_host}"))
  end

  test "every string is in the template" do
    pot = catalogue("priv/gettext/default.pot")
    assert source_msgids() -- Map.keys(pot) == []
  end

  test "the strings the new instructions replaced are in no catalogue" do
    for path <- [
          "priv/gettext/default.pot"
          | Enum.map(["en" | @locales], &"priv/gettext/#{&1}/LC_MESSAGES/default.po")
        ],
        msgid <- @replaced do
      refute Map.has_key?(catalogue(path), msgid), "#{path}: #{msgid}"
    end
  end

  for locale <- @locales do
    test "#{locale}: every string is translated, not fuzzy, with its markup intact" do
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

                  link_variables(msgstr) != link_variables(msgid) ->
                    ["link variables: #{msgid}" | problems]

                  link_targets(msgstr) != link_targets(msgid) ->
                    ["link targets: #{msgid}" | problems]

                  bold_marks(msgstr) != bold_marks(msgid) ->
                    ["bold marks: #{msgid}" | problems]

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
