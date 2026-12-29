defmodule PhoenixKit.Jobs.PruneWorker do
  @moduledoc """
  Deletes finished job runs older than `job_runs_retention_days` (default 90, the
  activity log's default), **only once an admin has switched it on**: the daily
  run (cron; `mix phoenix_kit.update` adds the entry to existing hosts) deletes
  nothing unless `job_runs_prune_enabled` is `"true"`
  (`PhoenixKit.Settings.prune_enabled?/1`), which it is on no install until set.
  An unfinished run is never pruned, however old.

  A run's history in the Activity log has its own switch
  (`activity_prune_enabled`).
  """

  # Written out, without `:suspended`: an Oban schema older than version 14 has
  # no such state and the insert would fail (`PhoenixKit.ObanSchema`).
  use Oban.Worker,
    queue: :default,
    max_attempts: 1,
    unique: [period: 3600, states: [:available, :scheduled, :executing, :retryable, :completed]]

  import Ecto.Query

  alias PhoenixKit.Jobs.Run
  alias PhoenixKit.Settings

  @default_days 90
  @enabled_key "job_runs_prune_enabled"

  @doc "The setting that switches the prune on (`\"true\"`); off when missing."
  def enabled_key, do: @enabled_key

  @impl Oban.Worker
  def perform(_job) do
    if Settings.prune_enabled?(@enabled_key), do: prune()
    :ok
  end

  @doc "How long finished runs are kept, in days."
  @spec retention_days() :: pos_integer()
  def retention_days do
    case Integer.parse(Settings.get_setting("job_runs_retention_days", "#{@default_days}")) do
      {days, _} when days > 0 -> days
      _ -> @default_days
    end
  end

  @doc "Deletes the finished runs older than the retention. Returns how many."
  @spec prune() :: non_neg_integer()
  def prune do
    cutoff = DateTime.add(DateTime.utc_now(), -retention_days() * 86_400, :second)

    {count, _} =
      from(r in Run, where: r.state in ^Run.terminal_states() and r.finished_at < ^cutoff)
      |> PhoenixKit.RepoHelper.repo().delete_all()

    count
  end
end
