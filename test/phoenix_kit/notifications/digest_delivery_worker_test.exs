defmodule PhoenixKit.Notifications.DigestDeliveryWorkerTest do
  @moduledoc """
  How long the delivery of one digest is retried, and when it is given up.
  """

  use ExUnit.Case, async: true

  alias PhoenixKit.Notifications.DigestDeliveryWorker
  alias PhoenixKit.Notifications.DigestWorker

  defp pauses(worker, attempts),
    do: for(attempt <- 1..attempts, do: div(worker.backoff(%Oban.Job{attempt: attempt}), 60))

  # The last attempt has to come after the longest a summary lasts, so that the
  # job ends as "stale", said in the log, and not silently discarded.
  test "a delivery is tried until its summary is stale" do
    assert DigestDeliveryWorker.__opts__()[:max_attempts] == 13

    pauses = pauses(DigestDeliveryWorker, 12)
    assert pauses == [1, 5, 15, 30, 60, 120, 180, 240, 240, 240, 240, 240]
    assert Enum.sum(pauses) > 24 * 60
  end

  # One message to many Telegram chats is one job.
  test "a delivery may take 15 minutes" do
    assert DigestDeliveryWorker.timeout(%Oban.Job{}) == :timer.minutes(15)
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

  test "a job with no readable expiry is cancelled, not marked delivered" do
    job = %Oban.Job{args: %{"recipient_uuid" => Ecto.UUID.generate(), "channel" => "email"}}

    assert DigestDeliveryWorker.perform(job) == {:cancel, :expired}

    assert DigestDeliveryWorker.perform(%Oban.Job{args: %{"expires_at" => "yesterday"}}) ==
             {:cancel, :expired}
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
