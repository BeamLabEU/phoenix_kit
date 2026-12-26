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
    "Letters, digits and + = , . @ _ - only, up to 64 characters.",
    "Create an IAM user with the setup policy",
    "Create an IAM user with the sending policy",
    "In the [IAM console](https://console.aws.amazon.com/iam/home#/users) create a user without console access and add the **setup policy** below to it as an inline policy (Permissions → Add permissions → Create inline policy → JSON)",
    "In the [IAM console](https://console.aws.amazon.com/iam/home#/users) create a user without console access and add the **sending policy** below to it as an inline policy (Permissions → Add permissions → Create inline policy → JSON)",
    "In the [IAM console](https://console.aws.amazon.com/iam/home#/users/create) create a user without console access and add the **setup policy** below to it as an inline policy (Permissions → Add permissions → Create inline policy → JSON)",
    "In the [IAM console](https://console.aws.amazon.com/iam/home#/users/create) create a user without console access and add the **sending policy** below to it as an inline policy (Permissions → Add permissions → Create inline policy → JSON)",
    "Create an access key for that user (Security credentials → Create access key) and paste the ID and secret above",
    "In the [SES console](https://console.aws.amazon.com/ses/home#/identities) verify your domain or sender address — SES refuses to send from unverified identities",
    "New accounts start in the SES sandbox (verified recipients only) — [request production access](https://docs.aws.amazon.com/ses/latest/dg/request-production-access.html) before real sending",
    "This connection stores the credential. Which connection sends, and the delivery-event pipeline (configuration set, SNS topic, SQS queues), are set in Settings → Emails Transactional."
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
      |> between("defp cloudshell_script(assigns)", "def copy_block(assigns)")

    # The policies' own notice: the one for pages that have the Region select.
    notice =
      "lib/phoenix_kit_web/components/core/integrations_ui.ex"
      |> read()
      |> between("def aws_ses_policies(assigns)", "defp policy_document(:setup")

    Enum.uniq(msgids(providers) ++ msgids(panel) ++ msgids(notice))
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

  # The names of the inline policies are what the reader types or looks for in
  # the IAM console: identifiers, spelled inside translatable sentences.
  defp policy_names(text), do: scan(~r/phoenixkit-ses-[a-z]+/, text)

  test "the sources have the strings this test is about" do
    ids = source_msgids()

    assert length(ids) >= 23
    assert "Choose the region first" in ids
    assert "CloudShell script (recommended)" in ids
    assert "IAM user name" in ids
    assert "Using %{name}" in ids
    assert Enum.any?(ids, &String.starts_with?(&1, "This replaces the inline policy"))
    assert "If you used another IAM user name before, type it above before running again." in ids
    assert Enum.any?(ids, &String.starts_with?(&1, "No region is chosen yet"))
    assert Enum.any?(ids, &String.contains?(&1, "{console_host}"))

    # The by-hand steps and the note under the swap command name the policies.
    assert ids |> Enum.flat_map(&policy_names/1) |> Enum.uniq() |> Enum.sort() ==
             ["phoenixkit-ses-sending", "phoenixkit-ses-setup"]
  end

  test "every string is in the template" do
    pot = catalogue("priv/gettext/default.pot")
    assert source_msgids() -- Map.keys(pot) == []
  end

  test "the strings the new instructions replaced are in no catalogue" do
    # Each catalogue parsed once, not once per msgid: eleven 5,000-entry files
    # parsed per replaced string ran past the 60 s test timeout under load.
    for path <- [
          "priv/gettext/default.pot"
          | Enum.map(["en" | @locales], &"priv/gettext/#{&1}/LC_MESSAGES/default.po")
        ],
        messages = catalogue(path),
        msgid <- @replaced do
      refute Map.has_key?(messages, msgid), "#{path}: #{msgid}"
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

                  policy_names(msgstr) != policy_names(msgid) ->
                    ["policy names: #{msgid}" | problems]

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
