defmodule PhoenixKit.Modules.Storage.Workers.RetryObjectDeleteJob do
  @moduledoc """
  Tries again to delete the copies of one object that a deletion left behind
  because a bucket did not answer.

  A deletion (`Storage.delete_stored_objects/2`) removes the rows first and then
  the object from every bucket. A bucket that fails at that moment keeps its
  copy: nothing references it any more, so it is only space, but space someone
  asked to free. One job per key carries the uuids of the buckets that failed
  (not the ones the key would be looked up in now: a profile changed since
  would skip the failed copy) and calls `Storage.retry_object_delete/2`, which
  repeats the first try's checks under the key's directory lock: a key that a
  row references again, or that an upload of the same bytes is writing, is
  kept. A bucket that no longer exists, or an object already gone, counts as
  done.

  Bounded: 8 attempts with growing pauses (about two hours in all). A retry
  never queues another job. After the last attempt the key and the buckets are
  logged at error level, and the copy stays.

  This finishes a deletion a person asked for; it deletes nothing on its own.
  """

  # Only a retry that is still to run stands in for a new one. Oban's default
  # also counts finished jobs: the same bytes uploaded and deleted again within
  # the period would then get no retry at all.
  use Oban.Worker,
    queue: :file_processing,
    max_attempts: 8,
    unique: [
      period: 600,
      keys: [:key, :bucket_uuids],
      states: [:available, :scheduled, :retryable]
    ]

  require Logger

  alias PhoenixKit.Modules.Storage

  @doc """
  Queues the retry of `key` on `buckets` (`%Bucket{}` structs or uuids).
  Best-effort: a failure to queue is logged with the key, never raised.
  """
  def enqueue(key, buckets) when is_binary(key) and is_list(buckets) do
    uuids = buckets |> Enum.map(&bucket_uuid/1) |> Enum.uniq() |> Enum.sort()

    %{"key" => key, "bucket_uuids" => uuids}
    |> new()
    |> Oban.insert()
    |> case do
      {:ok, _job} ->
        :ok

      {:error, reason} ->
        Logger.error("Storage: could not queue the retry of #{key}: #{inspect(reason)}")
        :error
    end
  rescue
    error ->
      Logger.error(
        "Storage: could not queue the retry of #{key} (#{inspect(error.__struct__)}); " <>
          "its copy stays on #{Enum.map_join(buckets, ", ", &bucket_label/1)}"
      )

      :error
  end

  @impl Oban.Worker
  def backoff(%Oban.Job{attempt: attempt}), do: trunc(60 * :math.pow(2, attempt - 1))

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"key" => key, "bucket_uuids" => uuids}} = job) do
    case Storage.retry_object_delete(key, uuids) do
      :ok ->
        :ok

      {:error, names} ->
        message = "could not delete #{key} from #{Enum.join(names, ", ")}"

        if job.attempt >= job.max_attempts do
          Logger.error(
            "Storage: #{message} after #{job.attempt} attempts; the copy is left behind"
          )
        end

        {:error, message}
    end
  end

  defp bucket_uuid(%{uuid: uuid}), do: uuid
  defp bucket_uuid(uuid) when is_binary(uuid), do: uuid

  defp bucket_label(%{name: name}), do: name
  defp bucket_label(uuid), do: uuid
end
