defmodule PhoenixKit.Modules.Storage.Workers.RemakeLostSizesJob do
  @moduledoc """
  Makes again the sizes of a file whose rows name an object that is gone.

  A request for such a size queues it (`request/1`). The file route is public,
  so asking costs little: a file is remembered in the node's memory for five
  minutes, and there is one job per file a day, whatever became of it.

  Only a size that every bucket recording it answers it does not have is made:
  a bucket that cannot say (a disk that may be unplugged) keeps it as it is.
  "Fix all issues" repairs far more, for one file, by hand.
  """

  use Oban.Worker,
    queue: :file_processing,
    max_attempts: 3,
    unique: [period: 86_400, keys: [:file_uuid], states: Oban.Job.states()]

  require Logger

  alias PhoenixKit.Modules.Storage
  alias PhoenixKit.Modules.Storage.{Bucket, Locations, Manager, Reconciler, VariantGenerator}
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
  def perform(%Oban.Job{args: %{"file_uuid" => file_uuid}}) do
    case Reconciler.with_file_lock(file_uuid, fn -> remake(file_uuid) end) do
      :skipped -> {:snooze, 60}
      _done -> :ok
    end
  end

  # Under the file's lock. A trashed file waits for no size, and an image edit
  # makes its own.
  defp remake(file_uuid) do
    case Storage.get_file(file_uuid) do
      %{status: status, edit_state: edit} = file when status != "trashed" and edit != "pending" ->
        Manager.with_bucket_answers(fn -> make(file, lost(file)) end)

      _gone_or_busy ->
        :ok
    end
  end

  # The sizes the file's set asks for that have a row and no object.
  defp lost(file) do
    made = Map.new(Storage.list_file_instances(file.uuid), &{&1.variant_name, &1})

    for {_dimension, name, _format} = size <- VariantGenerator.expected_variants(file),
        %{processing_status: "completed", file_name: key} <- [made[name]],
        gone?(key),
        do: size
  end

  defp make(_file, []), do: :ok

  defp make(file, sizes) do
    case original(file) do
      :present ->
        Enum.each(sizes, &make_size(file, &1))

      :gone ->
        Logger.warning(
          "Storage: the lost sizes of file #{file.uuid} cannot be made again: " <>
            "no bucket has its original"
        )

      :unknown ->
        :ok
    end
  end

  defp original(file) do
    case Storage.get_file_instance_by_name(file.uuid, "original") do
      nil ->
        :gone

      %{file_name: key} ->
        {named, others} = buckets(key)

        cond do
          Enum.any?(named ++ others, &holds?(&1, key)) -> :present
          gone?(key) -> :gone
          true -> :unknown
        end
    end
  end

  # Every bucket a record names says it has nothing, and no other says it has
  # it. With no record, every enabled bucket has to say so.
  defp gone?(key) do
    case buckets(key) do
      {[], others} ->
        Enum.all?(others, &lacks?(&1, key))

      {named, others} ->
        Enum.all?(named, &lacks?(&1, key)) and not Enum.any?(others, &holds?(&1, key))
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

  defp holds?(bucket, key), do: Manager.object_status(bucket, key) == :present
  defp lacks?(bucket, key), do: Manager.object_status(bucket, key) == :absent

  # A new key, so nothing is written over.
  defp make_size(file, {dimension, name, format}) do
    case VariantGenerator.generate_variant(file, dimension, name, format, fresh_key: true) do
      {:ok, _instance} ->
        :ok

      {:error, reason} ->
        Logger.warning(
          "Storage: could not make the #{name} size of file #{file.uuid} again: " <>
            inspect(reason)
        )
    end
  end
end
