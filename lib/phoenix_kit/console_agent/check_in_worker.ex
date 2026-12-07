defmodule PhoenixKit.ConsoleAgent.CheckInWorker do
  @moduledoc """
  Runs a link's check-ins: one self-rescheduling job per active link.

  * **One job per link.** Unique on the link across `available`, `scheduled` and
    `retryable` (not `executing`, so a running job can insert its own successor).
  * **One check-in at a time, on any number of nodes.** The worker first takes a lease on
    the link row in one conditional `UPDATE` (active, not leased, due), so a duplicate job
    finds nothing to do. The lease (60 s) outlives any check-in (5 s receive timeout).
  * **The link row is the schedule.** `next_due_at` is set by every check-in; the job only
    follows it. A job that runs early (or a duplicate) reschedules itself for the row's time.
  * `max_attempts: 1`: a failed check-in is not an Oban retry; the check-in records the
    failure and its back-off, and the successor runs then.

  A job lost anyway (a node killed between the check-in and the insert, a pruned table)
  is re-inserted by `PhoenixKit.ConsoleAgent.WatchdogWorker`.
  """
  use Oban.Worker,
    queue: :default,
    max_attempts: 1,
    unique: [
      period: :infinity,
      keys: [:link_uuid],
      states: [:available, :scheduled, :retryable]
    ]

  import Ecto.Query

  alias PhoenixKit.ConsoleAgent
  alias PhoenixKit.ConsoleAgent.{CheckIn, Link}

  require Logger

  @lease_seconds 60

  @doc "Inserts the link's job for its `next_due_at` (now when unset). Idempotent."
  @spec schedule(Link.t()) :: {:ok, Oban.Job.t()} | {:error, term()}
  def schedule(%Link{uuid: uuid, next_due_at: due}) do
    args = %{"link_uuid" => uuid}

    job =
      case due do
        %DateTime{} -> new(args, scheduled_at: due)
        nil -> new(args)
      end

    Oban.insert(job)
  rescue
    e ->
      Logger.warning("ConsoleAgent: could not schedule a check-in: #{inspect(e.__struct__)}")
      {:error, :not_scheduled}
  end

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"link_uuid" => uuid}}) do
    case take_lease(uuid) do
      %Link{} = link ->
        _ = CheckIn.run(link)
        release_and_reschedule(uuid)

      nil ->
        follow_schedule(uuid)
    end

    :ok
  end

  def perform(_job), do: :ok

  @doc false
  def take_lease(uuid) do
    now = ConsoleAgent.now()
    until = DateTime.add(now, @lease_seconds)
    due_by = DateTime.add(now, 2)

    query =
      from(l in Link,
        where: l.uuid == ^uuid and l.status == "active",
        where: is_nil(l.lease_until) or l.lease_until < ^now,
        where: is_nil(l.next_due_at) or l.next_due_at <= ^due_by,
        select: l
      )

    case ConsoleAgent.repo().update_all(query, set: [lease_until: until]) do
      {1, [link]} -> %{link | lease_until: until}
      _ -> nil
    end
  end

  defp release_and_reschedule(uuid) do
    ConsoleAgent.repo().update_all(from(l in Link, where: l.uuid == ^uuid),
      set: [lease_until: nil]
    )

    case ConsoleAgent.repo().get(Link, uuid) do
      %Link{status: "active"} = link -> schedule(link)
      _ -> :ok
    end
  end

  # Not ours to run now: another node holds the lease (it reschedules), the link is not
  # active (nothing to do), or it isn't due yet (run again then).
  defp follow_schedule(uuid) do
    now = ConsoleAgent.now()

    case ConsoleAgent.repo().get(Link, uuid) do
      %Link{status: "active", lease_until: lease} = link
      when is_nil(lease) or lease < now ->
        schedule(link)

      _ ->
        :ok
    end
  end
end
