defmodule PhoenixKit.API.ModuleNeutralTest do
  # Guards the module-neutrality of the machine API: `lib/phoenix_kit/api/` knows no
  # module, so it must not spell "shop" or "cart". (The deprecated shop names lived in
  # `PhoenixKit.API.Legacy`, deleted in 3.0.0.)
  use ExUnit.Case, async: true

  @api_dir Path.expand("../../../lib/phoenix_kit/api", __DIR__)

  test "lib/phoenix_kit/api/ names no module outside the allowlist" do
    offenders =
      @api_dir
      |> Path.join("**/*.ex")
      |> Path.wildcard()
      |> Enum.flat_map(&offending_lines/1)

    assert offenders == [],
           "the machine API must stay module-neutral; reword it:\n" <> Enum.join(offenders, "\n")
  end

  # The pages about the API are core's too, and what they say is read by the admin of a
  # site that may have no shop: "Programs with an API key read and change the catalogue,
  # prices and stock" described the Admin API on every install. The words a person reads
  # are the gettext msgids, so those are what is scanned (comments and doc examples may
  # name a module).
  @page_sources ~w(
    lib/phoenix_kit_web/live/settings/api*
    lib/phoenix_kit_web/live/approvals*
    lib/phoenix_kit_web/live/components/personal_api_keys.ex
    lib/phoenix_kit_web/live/components/connected_apps.ex
    lib/phoenix_kit_web/oauth/*
    lib/phoenix_kit/api/public_discovery/*.ex
  )
  @module_words ~r/shop|cart|catalogue|stock|price|product|checkout/i

  test "the pages about the API name no module in what they show" do
    root = Path.expand("../../..", __DIR__)

    offenders =
      for pattern <- @page_sources,
          path <- Path.wildcard(Path.join(root, pattern)),
          [_, msgid] <-
            Regex.scan(~r/gettext(?:_noop)?\(\s*"((?:[^"\\]|\\.)*)"/s, File.read!(path)),
          Regex.match?(@module_words, msgid) do
        "#{Path.relative_to(path, root)}: #{msgid}"
      end

    assert offenders == [],
           "the API pages must read the same on a site with no shop; reword:\n" <>
             Enum.join(offenders, "\n")
  end

  defp offending_lines(path) do
    relative = Path.relative_to(path, @api_dir)

    path
    |> File.stream!()
    |> Stream.with_index(1)
    |> Enum.filter(fn {line, _number} ->
      Regex.match?(~r/shop|cart/i, line) and not allowed?(relative, line)
    end)
    |> Enum.map(fn {line, number} ->
      "lib/phoenix_kit/api/#{relative}:#{number}: #{String.trim(line)}"
    end)
  end

  # The only lines that may match, as {file relative to the API
  # directory, regex of the line}. Keep this list minimal. (A function, not an attribute:
  # a compiled regex cannot be stored in one.)
  defp allowed do
    [
      # The V220 column is `cart_token_hash` and is not renamed (no migration), so the
      # schema maps its neutral field onto it. Permanent.
      {"confirm/confirmation.ex", ~r/source: :cart_token_hash/}
    ]
  end

  defp allowed?(relative, line) do
    Enum.any?(allowed(), fn {file, regex} -> file == relative and Regex.match?(regex, line) end)
  end
end
