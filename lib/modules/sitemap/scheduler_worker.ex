defmodule PhoenixKit.Modules.Sitemap.SchedulerWorker do
  @moduledoc """
  Oban worker for scheduled sitemap regeneration.

  This worker is responsible for:
  - Periodic sitemap regeneration based on configured interval
  - Automatic re-scheduling after each run
  - Checking if scheduling is enabled before execution

  ## Configuration

  Scheduling is controlled via Settings:
  - `sitemap_schedule_enabled` - Enable/disable automatic regeneration
  - `sitemap_schedule_interval_hours` - Interval between regenerations (default: 24)

  ## Usage

      # Schedule initial job (called when schedule is enabled)
      PhoenixKit.Modules.Sitemap.SchedulerWorker.schedule()

      # Manual trigger
      PhoenixKit.Modules.Sitemap.SchedulerWorker.regenerate_now()

      # Cancel scheduled jobs
      PhoenixKit.Modules.Sitemap.SchedulerWorker.cancel_scheduled()

  ## Oban Queue

  Jobs are placed in the `:sitemap` queue with max 3 attempts.
  """

  use Oban.Worker, queue: :sitemap, max_attempts: 3

  import Ecto.Query

  require Logger

  alias PhoenixKit.Modules.Sitemap
  alias PhoenixKit.Modules.Sitemap.Generator
  alias PhoenixKit.Modules.Sitemap.Store
  alias PhoenixKit.PubSub.Manager, as: PubSubManager
  alias PhoenixKit.Settings
  alias PhoenixKit.Utils.Date, as: UtilsDate

  @doc """
  Performs sitemap regeneration.

  This callback is invoked by Oban when the scheduled job runs.
  It checks if scheduling is still enabled before regenerating.
  """
  @impl Oban.Worker
  def perform(%Oban.Job{args: args}) do
    is_manual = args["manual"] == true

    if is_manual do
      Logger.info("SitemapSchedulerWorker: Starting manual regeneration")
    else
      Logger.info("SitemapSchedulerWorker: Starting scheduled regeneration")
    end

    # The chain must survive a skipped or failed run: a scheduled job that
    # returned without rescheduling (base URL briefly empty, one transient
    # generation error) used to stop regeneration until the next boot's
    # `ensure_scheduled/0`. Scheduling still enabled → keep the chain alive.
    #
    # Before the build, not after it: a build cut off by the job's timeout is
    # shut down where it stands and never reaches the code after it, so a site
    # whose build ran too long on every attempt lost its schedule. The insert
    # is unique among waiting jobs, so a retried attempt adds nothing.
    if args["scheduled"] and schedule_enabled?() and Sitemap.enabled?() do
      schedule_next()
    end

    cond do
      # Sitemap module must be enabled for any regeneration
      not Sitemap.enabled?() ->
        Logger.info("SitemapSchedulerWorker: Sitemap module disabled, skipping regeneration")
        broadcast_skipped(:disabled)
        :ok

      # Schedule check only applies to scheduled jobs, not manual ones
      not is_manual and not schedule_enabled?() ->
        Logger.info("SitemapSchedulerWorker: Scheduling disabled, skipping regeneration")
        :ok

      not valid_base_url?() ->
        Logger.warning("SitemapSchedulerWorker: Base URL not configured, skipping regeneration")
        broadcast_skipped(:no_base_url)
        :ok

      true ->
        do_perform_regeneration(args)
    end
  end

  defp valid_base_url? do
    base_url = Sitemap.get_base_url()
    base_url != ""
  end

  defp do_perform_regeneration(args) do
    base_url = Sitemap.get_base_url()

    result =
      case args["source"] do
        nil ->
          # Full regeneration
          regenerate_sitemap(base_url, args)

        source_name ->
          # Asked for by one source; the build is the full one all the same.
          Logger.info("SitemapSchedulerWorker: Regenerating (asked by source '#{source_name}')")
          regenerate_sitemap(base_url, args)
      end

    case result do
      :ok ->
        Logger.info("SitemapSchedulerWorker: Regeneration completed successfully")
        :ok

      {:error, reason} ->
        Logger.error("SitemapSchedulerWorker: Regeneration failed: #{inspect(reason)}")
        {:error, reason}
    end
  end

  # Builds no longer block requests, and a site with millions of URLs takes a
  # while: a generous limit, kept below Lifeline's `rescue_after` (60 minutes),
  # so a running build is never rescued as stuck.
  @impl Oban.Worker
  def timeout(_job), do: :timer.minutes(50)

  @doc """
  Schedules the next sitemap regeneration.

  The job is scheduled based on `sitemap_schedule_interval_hours` setting.
  If scheduling is disabled, no job is created.

  ## Options

  - `:delay_hours` - Override the configured interval (optional)

  ## Examples

      # Schedule with configured interval
      PhoenixKit.Modules.Sitemap.SchedulerWorker.schedule()

      # Schedule with custom delay
      PhoenixKit.Modules.Sitemap.SchedulerWorker.schedule(delay_hours: 1)
  """
  @spec schedule(keyword()) :: {:ok, Oban.Job.t()} | {:error, term()} | :disabled
  def schedule(opts \\ []) do
    if schedule_enabled?() do
      delay_hours = Keyword.get(opts, :delay_hours) || get_interval_hours()
      scheduled_at = DateTime.add(UtilsDate.utc_now(), delay_hours * 3600, :second)

      %{scheduled: true}
      |> new(
        scheduled_at: scheduled_at,
        unique: [period: :infinity, fields: [:worker, :args], states: [:available, :scheduled]]
      )
      |> insert_job()
    else
      Logger.info("SitemapSchedulerWorker: Scheduling disabled, job not created")
      :disabled
    end
  end

  @doc """
  Schedules the next regeneration after current job completes.
  """
  @spec schedule_next() :: {:ok, Oban.Job.t()} | {:error, term()} | :disabled
  def schedule_next do
    schedule()
  end

  @doc """
  Triggers immediate sitemap regeneration.

  This creates a job that runs immediately, bypassing the schedule.

  The job is unique while it waits: a burst of settings changes queues one
  build. A build that is already running does not count, so a change made
  during it still gets a build of its own. Builds are not serialised: that one
  starts as soon as the queue has a free slot, beside the running one, and
  the newer generation is the one that stays published (`Store.publish/4`
  drops the older).

  ## Options

  - `:allow_empty` - publish the build even if it finds no URL while the
    published sitemap has some (the admin page's "Regenerate" passes it)
  - `:boot` - a server found nothing published: unique also against a build
    that is already running, so servers starting together queue one build
  """
  @spec regenerate_now(keyword()) :: {:ok, Oban.Job.t()} | {:error, term()}
  def regenerate_now(opts \\ []) do
    Logger.info("SitemapSchedulerWorker: Manual regeneration triggered")

    states =
      if Keyword.get(opts, :boot, false),
        do: [:available, :scheduled, :executing, :retryable],
        else: [:available, :scheduled, :retryable]

    args =
      if Keyword.get(opts, :allow_empty, false),
        do: %{scheduled: false, manual: true, allow_empty: true},
        else: %{scheduled: false, manual: true}

    # The boot variant also counts a running build, but only one younger than
    # the job's own timeout: an orphaned executing row (a node that died
    # without Oban's Lifeline) must not block the first build forever.
    period = if Keyword.get(opts, :boot, false), do: 3900, else: :infinity

    args
    |> new(unique: [period: period, fields: [:worker, :args], states: states])
    |> insert_job()
  end

  @doc """
  Ensures a scheduled job exists when scheduling is enabled.

  Called on application startup to recover the scheduling chain if it was
  broken by a server restart, Oban pruning, or job failure.
  """
  @spec ensure_scheduled() ::
          {:ok, Oban.Job.t()} | {:error, term()} | :disabled | :already_scheduled
  def ensure_scheduled do
    if schedule_enabled?() and count_pending_jobs() == 0 do
      Logger.info("SitemapSchedulerWorker: No pending jobs found on startup, scheduling")
      schedule()
    else
      if schedule_enabled?(), do: :already_scheduled, else: :disabled
    end
  end

  @doc """
  Boot-time entry point for `ensure_scheduled/0`, started by the module's
  `children/0`.

  The installer places `PhoenixKit.Supervisor` — which starts module children
  — BEFORE Oban in the host's supervision tree, so when this runs the Oban
  instance is usually not registered yet. On a host with scheduled
  regeneration enabled, `ensure_scheduled/0` then raised
  `No Oban instance named Oban is running` on boot and the recovery never
  happened.

  With scheduled regeneration disabled this returns `:disabled` at once,
  without touching Oban. Otherwise it waits until the instance is registered,
  then ensures the chain; if Oban never comes up within `:timeout`, it logs a
  warning and returns `:oban_unavailable` instead of crashing.

  Options: `:timeout` and `:interval` in milliseconds (defaults 60 s and
  250 ms). For tests only: `:oban` — the name the wait looks for (the check
  itself always uses the default `Oban` instance) — and `:enabled?`, which
  stands in for the `sitemap_schedule_enabled` setting.
  """
  @spec ensure_scheduled_on_boot(keyword()) ::
          {:ok, Oban.Job.t()}
          | {:error, term()}
          | :disabled
          | :already_scheduled
          | :oban_unavailable
  def ensure_scheduled_on_boot(opts \\ []) do
    oban = Keyword.get(opts, :oban, Oban)
    timeout = Keyword.get(opts, :timeout, :timer.seconds(60))
    interval = Keyword.get(opts, :interval, 250)

    cond do
      not Keyword.get_lazy(opts, :enabled?, &schedule_enabled?/0) ->
        :disabled

      await_oban(oban, timeout, interval) ->
        ensure_scheduled()

      true ->
        Logger.warning(
          "SitemapSchedulerWorker: Oban instance #{inspect(oban)} is not running, " <>
            "the boot-time scheduling check was skipped"
        )

        :oban_unavailable
    end
  end

  @doc false
  # Polls until the named Oban instance is registered. Public for tests.
  @spec await_oban(Oban.name(), non_neg_integer(), pos_integer()) :: boolean()
  def await_oban(oban, timeout, interval) do
    do_await_oban(oban, System.monotonic_time(:millisecond) + timeout, interval)
  end

  defp do_await_oban(oban, deadline, interval) do
    cond do
      Oban.whereis(oban) != nil ->
        true

      System.monotonic_time(:millisecond) >= deadline ->
        false

      true ->
        Process.sleep(interval)
        do_await_oban(oban, deadline, interval)
    end
  end

  @doc """
  Queues a regeneration on behalf of one source module.

  This is a **full** regeneration, tagged with the source that asked for it:
  there is no per-source build. Like `regenerate_now/1` the job is unique
  while it waits, so a source that calls this on every save queues one build,
  not one per save.
  """
  @spec regenerate_module_now(String.t()) :: {:ok, Oban.Job.t()} | {:error, term()}
  def regenerate_module_now(source_name) when is_binary(source_name) do
    Logger.info(
      "SitemapSchedulerWorker: Full regeneration queued on behalf of source #{source_name}"
    )

    %{scheduled: false, manual: true, source: source_name}
    |> new(
      unique: [
        period: :infinity,
        fields: [:worker, :args],
        states: [:available, :scheduled, :retryable]
      ]
    )
    |> insert_job()
  end

  @doc """
  Queues a build when no sitemap is published yet.

  Optional: each server's `PhoenixKit.Modules.Sitemap.LocalStore` already does
  this on boot. Use it for explicit pre-warming.

  ## Returns

  - `{:ok, job}` - Regeneration job queued (nothing published)
  - `:file_exists` - A sitemap is already published
  - `:disabled` - Sitemap module is disabled

  ## Examples

      # In Application.start/2 or supervisor child
      PhoenixKit.Modules.Sitemap.SchedulerWorker.ensure_cache_warm()
  """
  @spec ensure_cache_warm() ::
          {:ok, Oban.Job.t()} | :file_exists | :disabled | {:error, term()}
  def ensure_cache_warm do
    cond do
      not Sitemap.enabled?() ->
        Logger.debug("SitemapSchedulerWorker: Sitemap disabled, skipping warm-up")
        :disabled

      Store.published_generation() != nil ->
        Logger.debug("SitemapSchedulerWorker: A sitemap is already published")
        :file_exists

      true ->
        Logger.info("SitemapSchedulerWorker: No sitemap published, triggering generation")
        regenerate_now()
    end
  end

  @doc """
  Cancels all scheduled sitemap jobs.

  This is called when scheduling is disabled.
  """
  @spec cancel_scheduled() :: {:ok, non_neg_integer()}
  def cancel_scheduled do
    {count, _} =
      pending_scheduled_jobs()
      |> oban_repo_delete_all()

    Logger.info("SitemapSchedulerWorker: Cancelled #{count} scheduled jobs")
    {:ok, count}
  end

  @doc """
  Returns the current scheduling status and next run time.
  """
  @spec status() :: map()
  def status do
    next_job =
      pending_scheduled_jobs()
      |> order_by([j], asc: j.scheduled_at)
      |> limit(1)
      |> oban_repo_one()

    %{
      enabled: schedule_enabled?(),
      interval_hours: get_interval_hours(),
      next_run: if(next_job, do: next_job.scheduled_at, else: nil),
      pending_jobs: count_pending_jobs()
    }
  end

  # Private functions

  defp regenerate_sitemap(base_url, args) do
    opts =
      [base_url: base_url, allow_empty: args["allow_empty"] == true] ++ Sitemap.xsl_opts()

    case Generator.generate_all(opts) do
      # A newer build was published while this one ran: its numbers stand.
      {:ok, %{published: false}} ->
        broadcast_skipped(:superseded)
        :ok

      {:ok, %{total_urls: url_count, modules: modules}} ->
        # Stats updates are best-effort - broadcast must happen even if stats fail
        try do
          Sitemap.update_generation_stats(%{url_count: url_count})
          Sitemap.update_module_stats(modules)
        rescue
          error ->
            Logger.warning("SitemapSchedulerWorker: Stats update failed: #{inspect(error)}")
        end

        broadcast_sitemap_generated(url_count)
        :ok

      {:error, reason} ->
        # The previous sitemap stays published; the admin page says why.
        broadcast(:sitemap_build_failed, %{reason: reason, timestamp: UtilsDate.utc_now()})
        {:error, reason}
    end
  end

  # Broadcast sitemap generation completion for real-time UI updates
  defp broadcast_sitemap_generated(url_count) do
    broadcast(:sitemap_generated, %{url_count: url_count, timestamp: UtilsDate.utc_now()})
  end

  # A run that ends without publishing and without failing (dropped for a
  # newer build, module off, no base URL): the settings page that queued it is
  # still showing "generating" and hears neither of the other two messages.
  defp broadcast_skipped(reason) do
    broadcast(:sitemap_build_skipped, %{reason: reason, timestamp: UtilsDate.utc_now()})
  end

  defp broadcast(event, payload) do
    PubSubManager.broadcast("sitemap:updates", {event, payload})
  rescue
    # PubSub may not be available in all environments
    _ -> :ok
  end

  # One reader for the setting, with the default the settings page shows.
  defp schedule_enabled?, do: Sitemap.schedule_enabled?()

  defp get_interval_hours do
    case Settings.get_setting("sitemap_schedule_interval_hours", "24") do
      value when is_binary(value) ->
        case Integer.parse(value) do
          {hours, _} when hours > 0 -> hours
          _ -> 24
        end

      value when is_integer(value) and value > 0 ->
        value

      _ ->
        24
    end
  end

  # Through Oban, not the repo: `Oban.Job` carries no `@schema_prefix`, so a
  # raw `Repo.insert` lands in `public.oban_jobs` on a prefixed install — a
  # table no Oban instance polls. Oban.insert also fires the insert
  # notification so the job is picked up without waiting for the poller.
  defp insert_job(changeset) do
    case Oban.insert(changeset) do
      {:ok, job} ->
        Logger.info("SitemapSchedulerWorker: Job scheduled for #{job.scheduled_at}")
        {:ok, job}

      {:error, reason} ->
        Logger.error("SitemapSchedulerWorker: Failed to schedule job: #{inspect(reason)}")
        {:error, reason}
    end
  end

  defp count_pending_jobs, do: oban_repo_aggregate(pending_scheduled_jobs(), :count)

  defp pending_scheduled_jobs do
    worker_name = inspect(__MODULE__)

    Oban.Job
    |> where([j], j.worker == ^worker_name)
    |> where([j], j.state in ["available", "scheduled"])
    |> where([j], j.args["scheduled"] == true)
  end

  # Oban.Repo threads the instance's `prefix` into every query, so these hit
  # the same `oban_jobs` table the running Oban instance polls.
  defp oban_repo_one(query), do: Oban.Repo.one(Oban.config(), query)
  defp oban_repo_delete_all(query), do: Oban.Repo.delete_all(Oban.config(), query)
  defp oban_repo_aggregate(query, agg), do: Oban.Repo.aggregate(Oban.config(), query, agg)
end
