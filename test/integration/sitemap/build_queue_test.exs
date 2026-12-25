defmodule PhoenixKit.Integration.Sitemap.BuildQueueTest.ProbeSource do
  @moduledoc false
  # Lists one page, after calling the function `:persistent_term` holds (if any).
  @behaviour PhoenixKit.Modules.Sitemap.Sources.Source

  alias PhoenixKit.Modules.Sitemap.UrlEntry

  @impl true
  def source_name, do: :build_queue_probe

  @impl true
  def enabled?, do: true

  @impl true
  def collect(opts) do
    case :persistent_term.get({__MODULE__, :on_collect}, nil) do
      nil -> :ok
      fun -> fun.()
    end

    [
      UrlEntry.new(%{
        loc: Keyword.fetch!(opts, :base_url) <> "/probe",
        source: :build_queue_probe
      })
    ]
  end
end

defmodule PhoenixKit.Integration.Sitemap.BuildQueueTest do
  @moduledoc """
  When builds are queued, and how this server's copy (`LocalStore`) behaves when it
  cannot work: a first build that keeps failing, a directory that cannot be had, a
  switch written on another server, a build cut off by the job's timeout.
  """
  use PhoenixKitWeb.ConnCase, async: false
  use Oban.Testing, repo: PhoenixKit.Test.Repo

  import Ecto.Query

  alias Ecto.Adapters.SQL.Sandbox
  alias PhoenixKit.Integration.Sitemap.BuildQueueTest.ProbeSource
  alias PhoenixKit.Modules.Sitemap.LocalStore
  alias PhoenixKit.Modules.Sitemap.SchedulerWorker
  alias PhoenixKit.Settings
  alias PhoenixKit.Settings.Queries, as: SettingsQueries
  alias PhoenixKit.Test.Repo

  @base_url "https://build-queue.example.com"

  setup do
    Sandbox.mode(Repo, {:shared, self()})
    start_supervised!({Oban, name: Oban, repo: Repo, testing: :manual, queues: [], plugins: []})

    {:ok, _} = Settings.update_boolean_setting("sitemap_enabled", true)
    {:ok, _} = Settings.update_setting("site_url", @base_url)
    {:ok, _} = Settings.update_boolean_setting("crawlers_no_index", false)
    {:ok, _} = Settings.update_boolean_setting("sitemap_router_discovery_enabled", false)

    previous = Application.get_env(:phoenix_kit, :sitemap)
    Application.put_env(:phoenix_kit, :sitemap, sources: [ProbeSource])

    dir = Path.join(System.tmp_dir!(), "pk_sitemap_queue_#{System.unique_integer([:positive])}")
    LocalStore.reset()

    on_exit(fn ->
      if previous,
        do: Application.put_env(:phoenix_kit, :sitemap, previous),
        else: Application.delete_env(:phoenix_kit, :sitemap)

      :persistent_term.erase({ProbeSource, :on_collect})
      LocalStore.reset()
      File.rm_rf(dir)
    end)

    %{dir: dir}
  end

  defp build_jobs do
    worker = inspect(SchedulerWorker)
    Repo.all(from(j in Oban.Job, where: j.worker == ^worker))
  end

  test "a first build that was discarded is not queued again by the next request", %{dir: dir} do
    pid = start_supervised!({LocalStore, dir: dir, poll: false})
    assert {:ok, :empty} = LocalStore.sync()
    assert [job] = build_jobs()

    # Every attempt failed (a source that raises): Oban gave the job up.
    Repo.update_all(from(j in Oban.Job, where: j.id == ^job.id), set: [state: "discarded"])

    # A request found nothing to serve.
    LocalStore.notify_missing()
    :sys.get_state(pid)

    assert [_only] = build_jobs()
  end

  test "the wait before the next first build grows to an hour" do
    assert LocalStore.queue_backoff(1) == 60_000
    assert LocalStore.queue_backoff(2) == 120_000
    assert LocalStore.queue_backoff(7) == 3_600_000
    assert LocalStore.queue_backoff(500) == 3_600_000
  end

  test "a failing sync is retried less and less often, and says what to do" do
    assert LocalStore.retry_delay(1) == 5_000
    assert LocalStore.retry_delay(2) == 10_000
    assert LocalStore.retry_delay(7) == 300_000
    assert LocalStore.retry_delay(500) == 300_000

    text = LocalStore.sync_error_text(%Postgrex.Error{postgres: %{code: :undefined_table}})
    assert text =~ "mix phoenix_kit.update"

    assert LocalStore.sync_error_text(:enospc) =~ ":enospc"
  end

  test "a machine with no usable directory still starts the server" do
    pid = start_supervised!({LocalStore, dir: fn -> raise "no writable temp directory" end})
    assert Process.alive?(pid)
    assert {:error, :no_local_directory} = LocalStore.sync()
    assert LocalStore.sync_error_text(:no_local_directory) =~ "local_dir"
  end

  test "a switch written on another server is read from the database, not this cache",
       %{dir: dir} do
    start_supervised!({PhoenixKit.Cache.Registry, []})
    start_supervised!({PhoenixKit.Cache, name: :settings})

    pid = start_supervised!({LocalStore, dir: dir, poll: false})
    :sys.get_state(pid)
    assert LocalStore.enabled?()

    # Another server switched the module off: the row changed, this server's
    # cache was not told.
    "sitemap_enabled" |> SettingsQueries.get_setting_by_key() |> Repo.delete!()
    PhoenixKit.Cache.put(:settings, "sitemap_enabled", "true")
    assert Settings.get_setting_cached("sitemap_enabled", nil) == "true"

    send(pid, :sitemap_settings_changed)
    :sys.get_state(pid)

    refute LocalStore.enabled?()
  end

  test "the next scheduled build is queued before the build runs" do
    {:ok, _} = Settings.update_boolean_setting("sitemap_schedule_enabled", true)
    me = self()

    :persistent_term.put({ProbeSource, :on_collect}, fn ->
      send(me, {:pending_during_build, SchedulerWorker.status().pending_jobs})
    end)

    assert :ok = perform_job(SchedulerWorker, %{"scheduled" => true})
    assert_received {:pending_during_build, 1}
  end
end
