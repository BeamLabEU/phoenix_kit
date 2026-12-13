defmodule PhoenixKit.ConsoleAgent.WatchdogWorker do
  @moduledoc """
  Cron, every 15 minutes: finds active links whose check-ins stopped and starts them again.

  A link is overdue when its `next_due_at` is more than 75 minutes past (above the longest
  delay a console may ask for, 1 h) and no check-in job waits for it, or when its lease ran
  out long ago (a check-in that died mid-way). The scheduling is idempotent
  (`CheckInWorker.schedule/1` is unique per link), so a watchdog running beside a healthy
  schedule does nothing.
  """
  use Oban.Worker, queue: :default, max_attempts: 1, unique: [period: 600]

  import Ecto.Query

  alias PhoenixKit.ConsoleAgent
  alias PhoenixKit.ConsoleAgent.{CheckInWorker, Link}

  @overdue_seconds 75 * 60

  @impl Oban.Worker
  def perform(_job) do
    now = ConsoleAgent.now()

    Link
    |> needs_restart(now)
    |> ConsoleAgent.repo().all()
    |> Enum.each(&restart(&1, now))

    :ok
  end

  # Checked again in the write: a check-in that started or finished since the read keeps its
  # lease and schedule.
  defp restart(link, now) do
    query = from(l in Link, where: l.uuid == ^link.uuid) |> needs_restart(now)

    case ConsoleAgent.repo().update_all(query, set: [lease_until: nil, next_due_at: now]) do
      {1, _} -> CheckInWorker.schedule(%{link | next_due_at: now})
      _ -> :ok
    end
  end

  # Active and either overdue but not leased now (a late job that just took the lease is
  # running), or leased 10 minutes past the lease's end: a check-in that died mid-way (its node
  # was killed after recording the check-in, before scheduling the next).
  defp needs_restart(query, now) do
    overdue = DateTime.add(now, -@overdue_seconds)
    stuck = DateTime.add(now, -600)

    from(l in query,
      where: l.status == "active",
      where:
        ((is_nil(l.next_due_at) or l.next_due_at < ^overdue) and
           (is_nil(l.lease_until) or l.lease_until < ^now)) or
          (not is_nil(l.lease_until) and l.lease_until < ^stuck)
    )
  end
end
