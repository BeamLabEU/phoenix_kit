defmodule PhoenixKit.ConsoleAgent.CheckInWorker do
  @moduledoc """
  Runs a link's check-ins: one self-rescheduling job per active link.

  * **One job per link.** Unique on the link across `available`, `scheduled` and
    `retryable` (not `executing`, so a running job can insert its own successor).
  * **One check-in at a time, on any number of nodes.** The worker first takes a lease on
    the link row in one conditional `UPDATE` (active, not leased, due), so a duplicate job
    finds nothing to do. "Check in now" (`run_now/1`) takes the same lease. The lease (60 s)
    outlives any check-in: at most 15 s of collecting, then a request cut off after 20 s
    (`PhoenixKit.ConsoleAgent.Client`). A check-in releases only its own lease.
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
  alias PhoenixKit.ConsoleAgent.{CheckIn, Link, Notices}

  require Logger

  @lease_seconds 60

  @doc """
  Inserts the link's job for its `next_due_at` (now when unset). Idempotent: a job already
  waiting for the link is moved to that time instead (the row is the schedule), so resuming
  a paused link checks in now rather than at the time its old job was scheduled for.
  """
  @spec schedule(Link.t()) :: {:ok, Oban.Job.t()} | {:error, term()}
  def schedule(%Link{uuid: uuid, next_due_at: due}) do
    # Always an explicit time: `replace` copies the new job's `scheduled_at` onto the waiting one.
    at = due || DateTime.utc_now()
    job = new(%{"link_uuid" => uuid}, scheduled_at: at, replace: [scheduled: [:scheduled_at]])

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
        try do
          _ = CheckIn.run(link)
        after
          release_and_reschedule(link)
        end

      nil ->
        follow_schedule(uuid)
    end

    :ok
  end

  def perform(_job), do: :ok

  @doc """
  A check-in now, out of schedule (the settings page's button): takes the lease like the job
  does, sends every enabled item, then releases and reschedules. `{:error, :busy}` while
  another check-in of the link is running.
  """
  @spec run_now(Link.t()) :: {:ok, Link.t()} | {:error, term()}
  def run_now(%Link{uuid: uuid}) do
    case take_lease(uuid, due: false) do
      %Link{} = link ->
        try do
          CheckIn.run(link, force: true)
        after
          release_and_reschedule(link)
        end

      nil ->
        case ConsoleAgent.repo().get(Link, uuid) do
          %Link{status: "active"} -> {:error, :busy}
          _ -> {:error, :not_active}
        end
    end
  end

  @doc false
  def take_lease(uuid, opts \\ []) do
    now = ConsoleAgent.now()
    until = DateTime.add(now, @lease_seconds)
    due_by = DateTime.add(now, 2)

    query =
      from(l in Link,
        where: l.uuid == ^uuid and l.status == "active",
        where: is_nil(l.lease_until) or l.lease_until < ^now,
        select: l
      )

    query =
      if Keyword.get(opts, :due, true),
        do: where(query, [l], is_nil(l.next_due_at) or l.next_due_at <= ^due_by),
        else: query

    case ConsoleAgent.repo().update_all(query, set: [lease_until: until]) do
      {1, [link]} -> %{link | lease_until: until}
      _ -> nil
    end
  end

  # Releases only this check-in's own lease: one that outlived it was taken over.
  defp release_and_reschedule(%Link{uuid: uuid, lease_until: until}) do
    ConsoleAgent.repo().update_all(
      from(l in Link, where: l.uuid == ^uuid and l.lease_until == ^until),
      set: [lease_until: nil]
    )

    # Notices queued while this check-in ran bring the next one forward.
    Notices.hurry(uuid)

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
      %Link{status: "active", lease_until: lease} = link ->
        if is_nil(lease) or DateTime.compare(lease, now) == :lt, do: schedule(link), else: :ok

      _ ->
        :ok
    end
  end
end
