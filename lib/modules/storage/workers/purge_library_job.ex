defmodule PhoenixKit.Modules.Storage.Workers.PurgeLibraryJob do
  @moduledoc """
  The Oban job that starts the purge of one trashed storage library
  (`Storage.Jobs.PurgeLibrary`, a job run): its files (bytes included, through the
  normal delete path), its folders, then the library
  (`PhoenixKit.Modules.Storage.Libraries.purge_library/1`).

  Queued when a user's libraries are trashed because the user is deleted — inside
  that transaction, which is why this is a job and not a direct start (the engine
  refuses to start a run inside a caller's transaction) — and by the daily trash
  prune for libraries trashed longer ago than the retention period, while the trash
  is emptied automatically (off by default). A library that is gone, or no longer
  trashed, ends the run with nothing done. One that could not be fully deleted from
  a user's own bucket is retried by the run.

  The job asks `Libraries.purge_due?/3` when it runs: a library whose owner still
  exists is purged only while the automatic emptying is on and it has been in the
  trash longer than the retention, so a purge queued before the switch was turned
  off (or before an upgrade made it opt-in) deletes nothing.
  """

  # Written out, without `:suspended`: an Oban schema older than version 14 has
  # no such state and the insert would fail (`PhoenixKit.ObanSchema`).
  use Oban.Worker,
    queue: :file_processing,
    max_attempts: 5,
    unique: [period: 3600, states: [:available, :scheduled, :executing, :retryable, :completed]]

  require Logger

  alias PhoenixKit.Jobs.System, as: JobsSystem
  alias PhoenixKit.Modules.Storage
  alias PhoenixKit.Modules.Storage.Jobs.PurgeLibrary
  alias PhoenixKit.Modules.Storage.Libraries

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"library_uuid" => uuid}}) do
    library = Libraries.get_library(uuid)

    if Libraries.purge_due?(library, Storage.trash_retention_days(), Storage.trash_auto_empty?()) do
      case JobsSystem.start(PurgeLibrary, {"library", uuid}, source: "trash") do
        {:error, reason} -> {:error, reason}
        _started_or_existing -> :ok
      end
    else
      Logger.info(
        "PurgeLibraryJob: library #{uuid} stays in the trash (automatic emptying is off or it is not due)"
      )

      :ok
    end
  end
end
