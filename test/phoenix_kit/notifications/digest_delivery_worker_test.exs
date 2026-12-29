defmodule PhoenixKit.Notifications.DigestDeliveryWorkerTest do
  @moduledoc """
  How long the delivery of one digest is retried, and when it is given up.
  """

  use ExUnit.Case, async: true

  alias PhoenixKit.Notifications.DigestDeliveryWorker
  alias PhoenixKit.Notifications.DigestWorker

  defp pauses(worker, attempts),
    do: for(attempt <- 1..attempts, do: div(worker.backoff(%Oban.Job{attempt: attempt}), 60))

  test "a delivery is tried 12 times over some 23 hours" do
    assert DigestDeliveryWorker.__opts__()[:max_attempts] == 12

    assert pauses(DigestDeliveryWorker, 11) ==
             [1, 5, 15, 30, 60, 120, 180, 240, 240, 240, 240]
  end

  test "a sweep that fails is tried 6 times over half an hour" do
    assert DigestWorker.__opts__()[:max_attempts] == 6
    assert pauses(DigestWorker, 5) == [1, 2, 5, 10, 15]
    assert DigestWorker.timeout(%Oban.Job{}) == :timer.minutes(15)
  end

  # A state an Oban schema before version 14 does not have would fail the insert.
  test "one delivery per source and channel, for as long as its row is kept" do
    unique = DigestDeliveryWorker.__opts__()[:unique]

    assert unique[:period] == :infinity
    assert unique[:keys] == [:source_uuid, :channel]
    refute :suspended in unique[:states]

    assert Enum.sort(unique[:states]) ==
             ~w(available cancelled completed discarded executing retryable scheduled)a
  end

  test "a summary older than its window says is not sent" do
    past = DateTime.utc_now() |> DateTime.add(-60, :second) |> DateTime.to_iso8601()

    job = %Oban.Job{
      args: %{
        "recipient_uuid" => Ecto.UUID.generate(),
        "channel" => "email",
        "type_key" => "comments.replies",
        "cadence" => "hourly",
        "source_uuid" => Ecto.UUID.generate(),
        "count" => 1,
        "expires_at" => past
      }
    }

    assert DigestDeliveryWorker.perform(job) == {:cancel, :expired}
  end

  test "an hourly summary lasts three hours, the others their window up to a day" do
    ends = ~U[2026-12-02 10:00:00.000000Z]
    lasts = &DateTime.diff(DigestDeliveryWorker.expires_at(ends, &1), ends)

    assert lasts.("hourly") == 3 * 3600
    assert lasts.("12h") == 12 * 3600
    assert lasts.("daily") == 24 * 3600
    assert lasts.("weekly") == 24 * 3600
  end
end
