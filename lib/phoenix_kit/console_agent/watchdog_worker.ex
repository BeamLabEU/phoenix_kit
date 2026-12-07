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
    overdue = DateTime.add(ConsoleAgent.now(), -@overdue_seconds)

    from(l in Link,
      where: l.status == "active",
      where: is_nil(l.next_due_at) or l.next_due_at < ^overdue
    )
    |> ConsoleAgent.repo().all()
    |> Enum.each(fn link ->
      link
      |> Ecto.Changeset.change(lease_until: nil, next_due_at: ConsoleAgent.now())
      |> ConsoleAgent.repo().update()
      |> case do
        {:ok, link} -> CheckInWorker.schedule(link)
        _ -> :ok
      end
    end)

    :ok
  end
end
