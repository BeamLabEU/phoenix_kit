defmodule PhoenixKit.Install.ConsoleHandover do
  @moduledoc """
  The console's site side (linking to a PhoenixKit Console, check-ins, notices, the
  wake-up call) moved from core to the `phoenix_kit_console` package. A site that linked
  itself to a console with core 3.13 keeps its row in `phoenix_kit_console_agent_links`,
  but nothing checks in for it until that package is added.

  `mix phoenix_kit.update` and `mix phoenix_kit.doctor` ask `status/2` and say so. Nothing
  is changed or deleted: the row (and its encrypted key) waits for the package, which
  adopts the table as it is.
  """

  alias PhoenixKit.Migrations.Postgres.Helpers

  @table "phoenix_kit_console_agent_links"

  @typedoc """
  * `:no_links` — no link row (or no table): nothing to say
  * `:module_installed` — `phoenix_kit_console` is loaded; it carries the links on
  * `{:module_missing, count}` — `count` link rows and no package to use them
  """
  @type status :: :no_links | :module_installed | {:module_missing, pos_integer()}

  @doc """
  Whether this site has console links that need `phoenix_kit_console`. `loaded?` says
  whether the package is in the build (defaults to looking for `PhoenixKitConsole`).
  Raises on a database error; callers decide what an unreadable database means.
  """
  @spec status(module(), String.t(), (-> boolean())) :: status()
  def status(repo, prefix \\ "public", loaded? \\ &module_loaded?/0) do
    case link_count(repo, prefix) do
      0 -> :no_links
      count -> if loaded?.(), do: :module_installed, else: {:module_missing, count}
    end
  end

  @doc "The line `update` and `doctor` print for `{:module_missing, count}`."
  @spec missing_module_message(pos_integer()) :: String.t()
  def missing_module_message(count) do
    noun = if count == 1, do: "link", else: "links"

    "This site has #{count} PhoenixKit Console #{noun}, but the console's site side " <>
      "moved out of core into the phoenix_kit_console package, so the site has stopped " <>
      "checking in. Add {:phoenix_kit_console, \"~> 0.2\"} to mix.exs and run " <>
      "mix deps.get && mix phoenix_kit.update --yes. The link and its key are kept: " <>
      "nothing needs linking again."
  end

  @doc false
  def module_loaded?, do: Code.ensure_loaded?(PhoenixKitConsole)

  defp link_count(repo, prefix) do
    Helpers.validate_prefix!(prefix)

    %{rows: [[exists]]} =
      repo.query!(
        "SELECT to_regclass($1) IS NOT NULL",
        ["\"#{prefix}\".#{@table}"],
        log: false
      )

    if exists do
      %{rows: [[count]]} =
        repo.query!("SELECT count(*) FROM \"#{prefix}\".#{@table}", [], log: false)

      count
    else
      0
    end
  end
end
