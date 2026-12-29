defmodule PhoenixKit.Modules.Storage.Workers.BucketLogPruneWorker do
  @moduledoc """
  Deletes bucket log entries (V208) last seen before `bucket_log_retention_days`
  (default 30), **only once an admin has switched it on**. Daily, by cron
  (`mix phoenix_kit.update` adds the entry to existing hosts); the run deletes
  nothing unless `bucket_log_prune_enabled` is `"true"` (Settings → Media,
  "Delete old bucket log entries"; `PhoenixKit.Settings.prune_enabled?/1`).

  The log is operational, not an audit: configuration changes to a bucket live
  in the Activity log, which has its own switch. A repeat of the same failure is
  one row (`count`, `last_at`), so with the prune off the log grows by the
  number of distinct failures, not by requests.
  """

  # Written out, without `:suspended`: an Oban schema older than version 14 has
  # no such state and the insert would fail (`PhoenixKit.ObanSchema`).
  use Oban.Worker,
    queue: :default,
    max_attempts: 1,
    unique: [period: 3600, states: [:available, :scheduled, :executing, :retryable, :completed]]

  alias PhoenixKit.Modules.Storage.BucketLog
  alias PhoenixKit.Settings

  @impl Oban.Worker
  def perform(_job) do
    if Settings.prune_enabled?(BucketLog.prune_enabled_key()), do: BucketLog.prune()
    :ok
  end
end
