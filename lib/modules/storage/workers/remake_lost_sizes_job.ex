defmodule PhoenixKit.Modules.Storage.Workers.RemakeLostSizesJob do
  @moduledoc """
  Makes again the sizes of a file whose rows name an object that is gone.

  A request for such a size queues it (`request/1`). The file route is public,
  so asking costs little: a file is remembered in the node's memory for five
  minutes, there is one job per file a day (while the host keeps finished jobs
  that long), and it waits behind everything else in its queue.

  Only a size that every bucket recording it answers it does not have is made:
  a bucket that cannot say (a disk that may be unplugged, keys with no right to
  list it) keeps it as it is, and the job itself waits and asks again: after 5
  minutes, after 15, then hourly, and ends before a day has passed. A size that
  could not be made is retried. "Fix all issues" repairs far more, for one
  file, by hand.
  """

  # A job somebody cancelled made nothing: it must not keep the next request
  # from queuing. Listed by hand: an Oban schema before version 14 has no
  # `suspended` state, and a query that names it fails (`PhoenixKit.ObanSchema`).
  @unique_states [:available, :scheduled, :executing, :retryable, :completed, :discarded]

  # How long a file has one job, and so how long that job waits for a storage.
  @day 86_400

  # The lowest priority: a storage that fails while a gallery is browsed must
  # not put these ahead of new uploads.
  use Oban.Worker,
    queue: :file_processing,
    max_attempts: 3,
    priority: 9,
    unique: [period: @day, keys: [:file_uuid], states: @unique_states]

  require Logger

  alias PhoenixKit.Modules.Storage
  alias PhoenixKit.Modules.Storage.{Bucket, Locations, Manager, ProcessFileJob}
  alias PhoenixKit.Modules.Storage.{Reconciler, VariantGenerator}
  alias PhoenixKit.Users.RateLimiter.Backend

  @memory :timer.minutes(5)

  @doc """
  Queues the job for `file_uuid`. Never raises: what a request is answered
  must not depend on it.
  """
  @spec request(String.t()) :: :ok
  def request(file_uuid) do
    with {:allow, _count} <- Backend.hit("storage:lost_sizes:#{file_uuid}", @memory, 1),
         {:error, reason} <- %{file_uuid: file_uuid} |> new() |> Oban.insert() do
      not_queued(file_uuid, reason)
    end

    :ok
  rescue
    error -> not_queued(file_uuid, error.__struct__)
  catch
    :exit, _reason -> not_queued(file_uuid, :exit)
  end

  defp not_queued(file_uuid, what) do
    Logger.warning("Storage: could not queue the lost sizes of #{file_uuid}: #{inspect(what)}")
    :ok
  end

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"file_uuid" => file_uuid}} = job) do
    case Reconciler.with_file_lock(file_uuid, fn -> remake(file_uuid) end) do
      :skipped -> {:snooze, 60}
      :unanswered -> wait(job, file_uuid)
      result -> result
    end
  end

  # A retry waits a minute whatever came before it: before Oban 2.24 a snooze
  # added to the attempts, and the default pause grows with them.
  @impl Oban.Worker
  def backoff(_job), do: 60

  # A storage that does not answer may be back in minutes, or never. The one job
  # waits, and while it is scheduled no request queues another. The pause goes by
  # how far the job has been put off (`scheduled_at` from `inserted_at`), so a
  # first run that was kept waiting still asks again soon; the day is counted
  # from `inserted_at`.
  defp wait(%Oban.Job{inserted_at: inserted_at, scheduled_at: scheduled_at}, file_uuid) do
    put_off = DateTime.diff(scheduled_at, inserted_at)
    age = DateTime.diff(DateTime.utc_now(), inserted_at)

    pause =
      cond do
        put_off < 300 -> 300
        put_off < 1200 -> 900
        true -> 3600
      end

    if age + pause < @day do
      {:snooze, pause}
    else
      Logger.warning(
        "Storage: gave up making the lost sizes of file #{file_uuid} again: " <>
          "a storage has not answered for a day"
      )
    end
  end

  # A hung FFmpeg would hold the queue's slot and the file's lock, and this work
  # is started by a public request.
  @impl Oban.Worker
  def timeout(job), do: ProcessFileJob.timeout(job)

  # Under the file's lock. A trashed file waits for no size, and an image edit
  # makes its own.
  defp remake(file_uuid) do
    case Storage.get_file(file_uuid) do
      %{status: status, edit_state: edit} = file when status != "trashed" and edit != "pending" ->
        Manager.with_bucket_answers(fn -> remake_sizes(file) end)

      _gone_or_busy ->
        :ok
    end
  end

  # The sizes the file's set asks for that have a row, by what the buckets say
  # of their objects.
  defp remake_sizes(file) do
    made = Map.new(Storage.list_file_instances(file.uuid), &{&1.variant_name, &1})

    sizes =
      for {_dimension, name, _format} = size <- VariantGenerator.expected_variants(file),
          %{processing_status: "completed", file_name: key} <- [made[name]],
          do: {size, state(key)}

    gone = for {size, :gone} <- sizes, do: size
    unanswered? = Enum.any?(sizes, &match?({_size, :unknown}, &1))

    case make(file, gone) do
      # Nothing can be made of it, so there is nothing to wait for either.
      :no_original -> :ok
      :ok when unanswered? -> :unanswered
      result -> result
    end
  end

  defp make(_file, []), do: :ok

  defp make(file, sizes) do
    case original(file) do
      :present ->
        # Every size is tried; one that failed has the job retried, and those
        # made meanwhile are no longer gone.
        sizes
        |> Enum.map(&make_size(file, &1))
        |> Enum.find(:ok, &(&1 != :ok))

      :gone ->
        Logger.warning(
          "Storage: the lost sizes of file #{file.uuid} cannot be made again: " <>
            "no bucket has its original"
        )

        :no_original

      :unknown ->
        :unanswered
    end
  end

  defp original(file) do
    case Storage.get_file_instance_by_name(file.uuid, "original") do
      nil -> :gone
      %{file_name: key} -> state(key)
    end
  end

  # `:present` when any bucket has it. `:gone` when every bucket a record names
  # (with no record, every enabled one) says it has nothing — never when there
  # are no buckets to ask. Else `:unknown`. Each bucket is probed at most once.
  defp state(key) do
    {named, others} = buckets(key)
    {asked, extra} = if named == [], do: {others, []}, else: {named, others}

    if asked == [] do
      :unknown
    else
      probe_buckets(asked, extra, key)
    end
  end

  defp probe_buckets(asked, extra, key) do
    case check_group(asked, key, :gone) do
      :present ->
        :present

      outcome ->
        if Enum.any?(extra, &(Manager.object_status(&1, key) == :present)),
          do: :present,
          else: outcome
    end
  end

  defp check_group([], _key, outcome), do: outcome

  defp check_group([bucket | rest], key, outcome) do
    case Manager.object_status(bucket, key) do
      :present -> :present
      :absent -> check_group(rest, key, outcome)
      _ -> check_group(rest, key, :unknown)
    end
  end

  # `{the buckets the records name, the other enabled ones}`.
  defp buckets(key) do
    named =
      for uuid <- Locations.bucket_uuids(key),
          %Bucket{} = bucket <- [Storage.get_bucket(uuid)],
          do: bucket

    uuids = MapSet.new(named, & &1.uuid)
    {named, Enum.reject(Storage.list_enabled_buckets(), &MapSet.member?(uuids, &1.uuid))}
  end

  # A new key, so nothing is written over.
  defp make_size(file, {dimension, name, format}) do
    case VariantGenerator.generate_variant(file, dimension, name, format, fresh_key: true) do
      {:ok, _instance} ->
        :ok

      {:error, reason} = error ->
        Logger.warning(
          "Storage: could not make the #{name} size of file #{file.uuid} again: " <>
            inspect(reason)
        )

        error
    end
  end
end
