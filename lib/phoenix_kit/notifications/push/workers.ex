defmodule PhoenixKit.Notifications.Push.GroupWorker do
  @moduledoc """
  One push per user per grouping window (`PhoenixKit.Notifications.Push`).

  `schedule/2` inserts a job due in N seconds, unique per user while one is
  waiting: notices queued meanwhile join it. When it runs it takes every
  waiting notice, builds the one push ("New notification", "3 notifications
  pending") and hands it to `PhoenixKit.Notifications.Push.SendWorker`, one
  job per device. Nothing waiting (a second job raced it): nothing sent.
  """

  use Oban.Worker,
    queue: :notifications,
    max_attempts: 3,
    unique: [keys: [:user_uuid], states: [:available, :scheduled], period: 600]

  import Ecto.Query

  alias PhoenixKit.Notifications.Push
  alias PhoenixKit.Notifications.Push.{Binding, SendWorker}
  alias PhoenixKit.RepoHelper

  @doc "Makes sure a push for `user_uuid` is due within `seconds`."
  @spec schedule(String.t(), pos_integer()) :: :ok | {:error, term()}
  def schedule(user_uuid, seconds) do
    %{"user_uuid" => user_uuid}
    |> new(schedule_in: seconds)
    |> Oban.insert()
    |> case do
      {:ok, _job} -> :ok
      {:error, _} = error -> error
    end
  end

  @impl Oban.Worker
  # Taking the notices and queuing the sends are one transaction: a failed
  # insert puts the notices back for the retry instead of losing them (zai).
  def perform(%Oban.Job{args: %{"user_uuid" => user_uuid}}) when is_binary(user_uuid) do
    repo = RepoHelper.repo()

    repo.transaction(fn ->
      # Waits for a notice being queued right now (`Push.lock_pending/2`).
      Push.lock_pending(repo, user_uuid)

      case Push.take_pending(user_uuid) do
        # Push turned off meanwhile: the notices are taken, nothing is queued.
        {:ok, payload} ->
          if Push.enabled?(),
            do: enqueue_sends(repo, user_uuid, JSON.encode!(payload)),
            else: :ok

        :none ->
          :ok
      end
    end)
    |> case do
      {:ok, _} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  def perform(_job), do: :ok

  defp enqueue_sends(repo, user_uuid, json) do
    from(b in Binding, where: b.user_uuid == ^user_uuid, select: b.installation_uuid)
    |> repo.all()
    |> Enum.each(&enqueue_send(repo, &1, user_uuid, json))
  end

  defp enqueue_send(repo, installation_uuid, user_uuid, json) do
    case SendWorker.enqueue(installation_uuid, user_uuid, json, Push.topic(user_uuid)) do
      {:ok, _job} -> :ok
      {:error, reason} -> repo.rollback(reason)
    end
  end
end

defmodule PhoenixKit.Notifications.Push.SendWorker do
  @moduledoc """
  One push to one device. Retried with Oban's backoff when the push service
  is busy or unreachable (429, 5xx, network); a device the service says is
  gone (404/410) is removed with its bindings; a key mismatch (401/403) is
  logged and kept — never a reason to delete someone's devices. The device
  must still be bound to the account when the job runs: a logout in between
  stops it.
  """

  use Oban.Worker, queue: :notifications, max_attempts: 5

  require Logger

  import Ecto.Query

  alias PhoenixKit.Notifications.Push
  alias PhoenixKit.Notifications.Push.{Binding, Installation, WebPush}
  alias PhoenixKit.RepoHelper

  @doc false
  def enqueue(installation_uuid, user_uuid, payload_json, topic) do
    %{
      "installation_uuid" => installation_uuid,
      "user_uuid" => user_uuid,
      "payload" => payload_json,
      "topic" => topic
    }
    |> new()
    |> Oban.insert()
  end

  @impl Oban.Worker
  def perform(%Oban.Job{
        args:
          %{
            "installation_uuid" => installation_uuid,
            "user_uuid" => user_uuid,
            "payload" => payload
          } = args
      }) do
    repo = RepoHelper.repo()

    with true <- Push.enabled?(),
         %Installation{} = installation <- repo.get(Installation, installation_uuid),
         true <-
           repo.exists?(
             from(b in Binding,
               where: b.installation_uuid == ^installation_uuid and b.user_uuid == ^user_uuid
             )
           ) do
      send_to(installation, payload, args["topic"])
    else
      _ -> :ok
    end
  end

  def perform(_job), do: :ok

  # One send to the installation as it was read (a test passes a stale one).
  @doc false
  def send_to(%Installation{} = installation, payload, topic) do
    repo = RepoHelper.repo()

    case WebPush.send(installation, payload, ttl: Push.ttl(), topic: topic) do
      :ok ->
        now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

        repo.update_all(same_subscription(installation), set: [last_success_at: now])
        :ok

      # Only the subscription this push went to: a row rotated (resubscribe)
      # while the request was out keeps its new subscription.
      {:gone, _status} ->
        repo.delete_all(same_subscription(installation))
        :ok

      {:retry, _after} ->
        {:error, :push_service_busy}

      {:error, reason} ->
        Logger.warning("[Push] a device refused the push: #{inspect(reason)}")
        :ok
    end
  end

  # The row still holds the subscription the push went to: same endpoint
  # and same keys (a rotation may keep the endpoint and change the keys).
  defp same_subscription(%Installation{uuid: uuid, endpoint_hash: hash, auth: auth, p256dh: key}) do
    from(i in Installation,
      where: i.uuid == ^uuid and i.endpoint_hash == ^hash and i.auth == ^auth and i.p256dh == ^key
    )
  end
end
