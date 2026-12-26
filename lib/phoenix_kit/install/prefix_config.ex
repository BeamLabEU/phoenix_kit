defmodule PhoenixKit.Install.PrefixConfig do
  @moduledoc """
  Persists the `--prefix` install option into the host's config files.

  `mix phoenix_kit.install --prefix "auth"` bakes the prefix into the
  generated migration, but the migration docs also tell hosts to set

      config :phoenix_kit, prefix: "auth"

  Without that config entry, later tooling (`mix phoenix_kit.update`,
  `mix phoenix_kit.status`) defaults to `"public"`, reports the install
  as missing, and — worst case — generates a from-scratch migration
  into the wrong schema. This module writes the config entry whenever
  a non-public prefix is used, mirroring how the repo config is added.
  """
  use PhoenixKit.Install.IgniterCompat

  alias Igniter.Project.Config
  alias PhoenixKit.Migrations.Postgres.Helpers

  @doc """
  Resolves the effective schema prefix for phoenix_kit mix tasks.

  Order: explicit `--prefix` option → `config :phoenix_kit, :prefix` →
  `"public"`. Raises `ArgumentError` for a prefix the migration chain
  would reject anyway (empty string, uppercase, dashes, injection
  shapes) — failing at the task boundary beats failing mid-migration.
  """
  @spec resolve_prefix(keyword() | map()) :: String.t()
  def resolve_prefix(opts) do
    prefix = opts[:prefix] || configured_prefix() || "public"
    Helpers.validate_prefix!(prefix)
    prefix
  end

  defp configured_prefix do
    case Elixir.Application.get_env(:phoenix_kit, :prefix) do
      prefix when is_binary(prefix) and prefix != "" -> prefix
      _ -> nil
    end
  end

  @doc """
  Adds `config :phoenix_kit, prefix: prefix` to config.exs and test.exs
  when installing with a non-public prefix. No-op when no prefix option was
  given, and for `"public"` unless the config names another schema: an explicit
  `--prefix public` then replaces it, as any other flag value does.

  ## Options

    * `:installed?` - a `(prefix -> boolean)` asked before the flag's prefix
      replaces the one in effect (the configured prefix, or `"public"` when
      none is configured). When it answers `false`, config is left as it is
      and a notice says why: `mix phoenix_kit.update --prefix X` with a typo,
      or a copied `--prefix public`, must not point the app at a schema that
      holds no installation. Without the option the flag always wins, which
      is what `mix phoenix_kit.install` wants: it creates the installation at
      the flag's prefix.
  """
  @spec add_prefix_configuration(term(), String.t() | nil, keyword()) :: term()
  def add_prefix_configuration(igniter, prefix, opts \\ [])

  def add_prefix_configuration(igniter, nil, _opts), do: igniter

  def add_prefix_configuration(igniter, "public", opts) do
    case configured_prefix() do
      other when is_binary(other) and other != "public" ->
        replace_if_installed(igniter, "public", other, opts)

      _ ->
        igniter
    end
  end

  def add_prefix_configuration(igniter, prefix, opts) when is_binary(prefix) do
    # Fail at install time, not at mix ecto.migrate time — the chain
    # rejects anything outside [a-z_][a-z0-9_]* and we'd otherwise
    # persist the bad value into config + the generated migration.
    # Deliberately OUTSIDE persist_prefix_config/2's rescue: a validation
    # failure must abort, not degrade into the "add it manually" notice.
    Helpers.validate_prefix!(prefix)

    case configured_prefix() || "public" do
      ^prefix -> persist_prefix_config(igniter, prefix)
      current -> replace_if_installed(igniter, prefix, current, opts)
    end
  end

  defp replace_if_installed(igniter, prefix, current, opts) do
    case Keyword.fetch(opts, :installed?) do
      :error ->
        persist_prefix_config(igniter, prefix)

      {:ok, installed?} ->
        if installed?.(prefix) do
          persist_prefix_config(igniter, prefix)
        else
          Igniter.add_notice(
            igniter,
            "No PhoenixKit installation could be confirmed in the #{inspect(prefix)} schema " <>
              "(--prefix), so config :phoenix_kit, prefix stays at #{inspect(current)}. " <>
              "Check the flag and the database; once an installation is there, run the " <>
              "command again to switch."
          )
        end
    end
  end

  # Called only with a prefix given on the command line, which then wins over one already
  # in config: the migration runs into the flag's schema, so a kept old value would send
  # every later command (status, update, the app) to the other one.
  defp persist_prefix_config(igniter, prefix) do
    igniter
    |> Config.configure("config.exs", :phoenix_kit, [:prefix], prefix)
    |> Config.configure("test.exs", :phoenix_kit, [:prefix], prefix)
    |> Igniter.add_notice(
      "PhoenixKit's tables are in the #{inspect(prefix)} schema (--prefix): " <>
        "config :phoenix_kit, prefix: #{inspect(prefix)} is set in config.exs and test.exs, " <>
        "replacing any other value there."
    )
  rescue
    _ ->
      Igniter.add_notice(igniter, """
      ⚠️  Could not persist the schema prefix automatically.

      Please add this to config/config.exs (and config/test.exs):

        config :phoenix_kit, prefix: #{inspect(prefix)}

      Without it, mix phoenix_kit.update / status will look for the
      installation in the "public" schema.
      """)
  end
end
