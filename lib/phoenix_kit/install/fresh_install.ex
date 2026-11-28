# Igniter-only helper: every caller is a `mix phoenix_kit.*` igniter task,
# which is itself guarded the same way (Igniter is an optional dependency).
if Code.ensure_loaded?(Igniter) do
  defmodule PhoenixKit.Install.FreshInstall do
    @moduledoc """
    Whether `mix phoenix_kit.install` is running on a NEW installation.

    Some of what the installer writes is for a new installation only: the
    new-app defaults (`hide_disabled_routes: true`), the trusted-proxy answer,
    the project title and the credentials encryption key. Re-running the
    installer over a site that already runs PhoenixKit must not write them:
    `trusted_proxies: []` behind nginx makes every visitor `127.0.0.1` (one
    shared rate-limit bucket), and a fresh encryption key orphans every stored
    credential.

    The question is answered once, at the top of the install pipeline
    (`assign/3`), and every step reads the answer (`fetch/1`). The project is an
    EXISTING installation when either:

      * a PhoenixKit migration file (`PhoenixKit.Install.Common.phoenix_kit_migration?/1`)
        is in one of its migration directories: `priv/repo/migrations`, every
        `priv/*/migrations`, and the `migrations` directory of the `:priv` of
        each repo in the app's `:ecto_repos`; or
      * the database at the install's prefix reports PhoenixKit installed
        (`PhoenixKit.Install.Common.check_installation_status/1` answers a
        version, or `{:unknown_version}`). This is what catches a host that
        squashed its migrations, so no file names PhoenixKit any more.

    The database is asked only when no file decides it. When it cannot be read
    (`{:unreachable, _}`: no repo configured yet, the database not created yet,
    a connection error), the files alone decide.
    """

    alias PhoenixKit.Install.Common
    alias PhoenixKit.Install.PrefixConfig

    @assign :phoenix_kit_fresh_install?

    @doc """
    Decides (see the moduledoc) and keeps the answer on the igniter.

    `opts[:installation_status]` replaces `Common.check_installation_status/1`
    (tests).
    """
    @spec assign(Igniter.t(), String.t(), keyword()) :: Igniter.t()
    def assign(igniter, prefix, opts \\ []) do
      {igniter, fresh?} = decide(igniter, prefix, opts)
      Igniter.assign(igniter, @assign, fresh?)
    end

    @doc """
    The answer `assign/3` kept, or, for a step called on its own, the
    decision made now at the configured prefix.
    """
    @spec fetch(Igniter.t()) :: {Igniter.t(), boolean()}
    def fetch(igniter) do
      case Map.fetch(igniter.assigns, @assign) do
        {:ok, fresh?} -> {igniter, fresh?}
        :error -> decide(igniter, PrefixConfig.resolve_prefix([]), [])
      end
    end

    @doc "The decision itself: `{igniter with the migration files read, fresh?}`."
    @spec decide(Igniter.t(), String.t(), keyword()) :: {Igniter.t(), boolean()}
    def decide(igniter, prefix, opts \\ []) do
      dirs = migration_dirs(igniter)

      igniter =
        Enum.reduce(["priv/*/migrations" | dirs], igniter, fn dir, acc ->
          Igniter.include_glob(acc, Path.join(dir, "*.exs"))
        end)

      status_fun = Keyword.get(opts, :installation_status, &Common.check_installation_status/1)

      fresh? =
        not migration_file?(igniter, dirs) and not installed_in_database?(status_fun, prefix)

      {igniter, fresh?}
    end

    # `priv/repo/migrations` (the convention, and where the installer writes)
    # plus each configured repo's own directory. `priv/*/migrations` is matched
    # by shape in `migration_dir?/2`.
    defp migration_dirs(igniter) do
      configured =
        case Igniter.Project.Application.app_name(igniter) do
          nil ->
            []

          app ->
            for repo <- List.wrap(Elixir.Application.get_env(app, :ecto_repos, [])),
                is_atom(repo),
                do: Path.join(repo_priv(app, repo), "migrations")
        end

      Enum.uniq([Path.join(["priv", "repo", "migrations"]) | configured])
    rescue
      _ -> [Path.join(["priv", "repo", "migrations"])]
    end

    # Ecto's own default for a repo without `:priv`: `priv/<repo underscored>`.
    defp repo_priv(app, repo) do
      case Elixir.Application.get_env(app, repo, [])[:priv] do
        priv when is_binary(priv) and priv != "" ->
          priv

        _ ->
          Path.join("priv", repo |> Module.split() |> List.last() |> Macro.underscore())
      end
    end

    defp migration_file?(igniter, dirs) do
      expanded = MapSet.new(dirs, &Path.expand/1)

      igniter.rewrite
      |> Rewrite.sources()
      |> Enum.map(&Rewrite.Source.get(&1, :path))
      |> Enum.any?(fn path ->
        migration_dir?(Path.dirname(path), expanded) and
          Common.phoenix_kit_migration?(Path.basename(path))
      end)
    end

    defp migration_dir?(dir, expanded) do
      MapSet.member?(expanded, Path.expand(dir)) or
        Regex.match?(~r{\Apriv/[^/]+/migrations\z}, Path.relative_to_cwd(dir))
    end

    defp installed_in_database?(status_fun, prefix) do
      case read_status(status_fun, prefix) do
        {:current_version, _version} -> true
        {:unknown_version} -> true
        {:not_installed} -> false
        {:unreachable, _reason} -> false
      end
    end

    defp read_status(status_fun, prefix) do
      status_fun.(prefix)
    rescue
      error -> {:unreachable, error}
    catch
      :exit, reason -> {:unreachable, reason}
    end
  end
end
