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
    overdue = DateTime.add(now, -@overdue_seconds)
    # A lease 10 minutes past its end: a check-in that died mid-way (its node was killed
    # after recording the check-in, before scheduling the next).
    stuck = DateTime.add(now, -600)

    from(l in Link,
      where: l.status == "active",
      where:
        is_nil(l.next_due_at) or l.next_due_at < ^overdue or
          (not is_nil(l.lease_until) and l.lease_until < ^stuck)
    )
    |> ConsoleAgent.repo().all()
    |> Enum.each(fn link ->
      case ConsoleAgent.repo().update_all(
             from(l in Link, where: l.uuid == ^link.uuid and l.status == "active"),
             set: [lease_until: nil, next_due_at: now]
           ) do
        {1, _} -> CheckInWorker.schedule(%{link | next_due_at: now})
        _ -> :ok
      end
    end)

    :ok
  end
end
