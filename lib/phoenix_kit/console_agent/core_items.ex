defmodule PhoenixKit.ConsoleAgent.CoreItems do
  @moduledoc """
  The items core itself can share with a console (see `PhoenixKit.ConsoleAgent.Items`).
  Each is off until a site admin switches it on. None carries personal data: errors and
  jobs are counts, users a total.

  Titles and descriptions are English here, as the console receives them; they are
  marked with `gettext_noop/1` so the site's own Console page can show them in its
  language (`PhoenixKitWeb.Gettext`). A module's items are shown as the module wrote them.
  """

  use Gettext, backend: PhoenixKitWeb.Gettext

  import Ecto.Query

  alias PhoenixKit.Email.Branding
  alias PhoenixKit.Jobs.ObanStore
  alias PhoenixKit.Migrations.Modules, as: ModuleMigrations
  alias PhoenixKit.Migrations.Postgres, as: CoreMigrations
  alias PhoenixKit.ModuleRegistry
  alias PhoenixKit.Settings

  @doc "Core's item declarations."
  @spec items() :: [map()]
  def items do
    [
      %{
        key: "core.site",
        kind: :key_values,
        title: gettext_noop("Site details"),
        description:
          gettext_noop("The site's name, logo, address, time zone and whether sign-up is open"),
        sensitivity: :ops,
        every: :check_in,
        collect: {__MODULE__, :site}
      },
      %{
        key: "core.versions",
        kind: :key_values,
        title: gettext_noop("Versions"),
        description:
          gettext_noop("PhoenixKit, Elixir and Erlang/OTP, and every installed module"),
        every: :hourly,
        sensitivity: :ops,
        collect: {__MODULE__, :versions}
      },
      %{
        key: "core.migrations",
        kind: :status,
        title: gettext_noop("Database migrations"),
        description: gettext_noop("Whether core's and the modules' tables are up to date"),
        every: :hourly,
        sensitivity: :ops,
        # Reads every module's version table: about 1.5 s on a site with 24 modules.
        timeout: 10_000,
        collect: {__MODULE__, :migrations}
      },
      %{
        key: "core.failed_jobs",
        kind: :stat,
        title: gettext_noop("Failed jobs (24 h)"),
        description: gettext_noop("Background jobs that gave up in the last 24 hours"),
        every: :check_in,
        sensitivity: :ops,
        unit: "jobs",
        measure: :gauge,
        collect: {__MODULE__, :failed_jobs}
      },
      %{
        key: "core.job_queues",
        kind: :status,
        title: gettext_noop("Job queues"),
        description: gettext_noop("Whether any background job queue looks stalled"),
        every: :check_in,
        sensitivity: :ops,
        collect: {__MODULE__, :job_queues}
      },
      %{
        key: "core.users",
        kind: :stat,
        title: gettext_noop("Users"),
        description: gettext_noop("How many user accounts the site has (a total, no names)"),
        every: :check_in,
        sensitivity: :business,
        unit: "users",
        measure: :gauge,
        collect: {__MODULE__, :users}
      }
    ]
  end

  @doc false
  def versions do
    otp = :erlang.system_info(:otp_release) |> to_string()

    modules =
      ModuleRegistry.all_modules()
      |> Enum.filter(&Code.ensure_loaded?/1)
      |> Enum.map(fn mod ->
        name = call(mod, :module_name, inspect(mod))
        version = call(mod, :version, nil) || app_version(mod)
        on? = call(mod, :enabled?, false)
        {name, if(on?, do: version || "?", else: "#{version || "?"} (off)")}
      end)
      |> Enum.sort()

    %{
      pairs:
        [{"PhoenixKit", PhoenixKit.version()}, {"Elixir", System.version()}, {"Erlang/OTP", otp}] ++
          modules
    }
  end

  defp app_version(mod) do
    case Application.get_application(mod) do
      nil -> nil
      app -> app |> Application.spec(:vsn) |> to_string()
    end
  end

  defp call(mod, fun, default) do
    if function_exported?(mod, fun, 0), do: apply(mod, fun, []), else: default
  rescue
    _ -> default
  end

  @doc false
  def migrations do
    prefix = Application.get_env(:phoenix_kit, :prefix) || "public"
    installed = CoreMigrations.migrated_version_runtime(prefix: prefix)
    target = CoreMigrations.current_version()

    pending_modules =
      ModuleMigrations.list(prefix: prefix)
      |> ModuleMigrations.pending()
      |> Enum.map(& &1.name)

    cond do
      installed < target or pending_modules != [] ->
        parts =
          if(installed < target, do: ["core V#{installed} → V#{target}"], else: []) ++
            pending_modules

        {:warning, "Pending: " <> Enum.join(parts, ", ")}

      installed > target ->
        {:warning, "The database (V#{installed}) is newer than the code (V#{target})"}

      true ->
        {:ok, "Up to date (core V#{installed})"}
    end
  end

  @doc """
  The site's own details, as `{key, value}` pairs a console lays out as a header:
  `name`, `url`, `logo_url` (an absolute, permanent link to the project logo, or `""`),
  `time_zone` (an offset such as `UTC+2`) and `registration` (`open` or `closed`).
  """
  def site do
    offset = Settings.get_setting_cached("time_zone", "0")

    %{
      pairs: [
        {"name", Settings.get_project_title_cached()},
        {"url", Settings.get_setting_cached("site_url", "") || ""},
        {"logo_url", Branding.logo_url()},
        {"time_zone", time_zone(offset)},
        {"registration",
         if(Settings.get_boolean_setting("allow_registration", true), do: "open", else: "closed")}
      ]
    }
  end

  defp time_zone(offset) do
    case Float.parse(to_string(offset)) do
      {n, _} when n == 0 -> "UTC"
      {n, _} when n > 0 -> "UTC+" <> trim(n)
      {n, _} -> "UTC" <> trim(n)
      :error -> to_string(offset)
    end
  end

  defp trim(n) when n == trunc(n), do: Integer.to_string(trunc(n))
  defp trim(n), do: Float.to_string(n)

  @doc false
  def failed_jobs do
    since = DateTime.add(DateTime.utc_now(), -86_400)

    count =
      from(j in Oban.Job, where: j.state == "discarded" and j.discarded_at > ^since)
      |> ObanStore.aggregate(:count, 0)

    %{value: count, attention: if(count > 0, do: :warning, else: :ok)}
  end

  @doc false
  def job_queues do
    case ObanStore.stalled_queues() do
      [] -> {:ok, "No stalled queues"}
      queues -> {:warning, "Stalled: " <> Enum.join(queues, ", ")}
    end
  end

  @doc false
  def users do
    repo = PhoenixKit.RepoHelper.repo()
    repo.aggregate(PhoenixKit.Users.Auth.User, :count)
  end
end
