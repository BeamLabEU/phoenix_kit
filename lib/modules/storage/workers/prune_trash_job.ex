defmodule PhoenixKit.Modules.Storage.Workers.PruneTrashJob do
  @moduledoc """
  The nightly storage job (cron, 03:00).

  It always queues the location/checksum backfills and the reconciler while
  they have work left, and the purge of the user libraries whose owner was
  deleted (their files go with the account, a person's delete) or whose purge
  was started and did not finish (marked `purging`, no longer restorable).

  **Emptying the trash is opt-in.** Only while `trash_auto_empty_enabled` is
  `"true"` (`Storage.trash_auto_empty?/0`, Settings → Media) does it also
  permanently delete trashed files, and queue the purge of user libraries,
  trashed more than `trash_retention_days` (default 30) ago. Off on every
  install until an admin ticks the box: nothing a person moved to the trash is
  deleted for good by this job otherwise.
  """

  use Oban.Worker, queue: :file_processing, max_attempts: 3

  require Logger

  alias PhoenixKit.Modules.Storage
  alias PhoenixKit.Modules.Storage.Libraries

  alias PhoenixKit.Modules.Storage.Workers.{
    ChecksumBackfillJob,
    LocationBackfillJob,
    ReconcileJob
  }

  @impl Oban.Worker
  def perform(_job) do
    days = Storage.trash_retention_days()
    auto_empty? = Storage.trash_auto_empty?()

    # Records where objects stored before V204 are, while any are left.
    _ = LocationBackfillJob.maybe_enqueue()
    _ = ChecksumBackfillJob.maybe_enqueue()
    # Files not where (or not what) their library's storage wants (V205).
    _ = ReconcileJob.maybe_enqueue()

    case Libraries.queue_expired_purges(days, expired: auto_empty?) do
      0 -> :ok
      count -> Logger.info("PruneTrashJob: queued the purge of #{count} trashed libraries")
    end

    if auto_empty?, do: prune_trash(days), else: :ok
  end

  defp prune_trash(days) do
    case Storage.prune_trash(days) do
      {:ok, 0} ->
        Logger.debug("PruneTrashJob: no expired trashed files to clean up")
        :ok

      {:ok, count} ->
        Logger.info("PruneTrashJob: permanently deleted #{count} expired trashed files")
        :ok
    end
  end
end
