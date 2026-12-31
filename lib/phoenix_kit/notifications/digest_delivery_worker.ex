defmodule PhoenixKit.Notifications.DigestDeliveryWorker do
  @moduledoc """
  Sends one digest, for one recipient, type, window and channel. Queued by
  `PhoenixKit.Notifications.DigestWorker`, which counted the events.

  ## Job args

      %{"recipient_uuid" => "<uuid>", "channel" => "telegram",
        "type_key" => "posts.likes", "cadence" => "daily",
        "source_uuid" => "<the digest's key>", "count" => 3,
        "expires_at" => "<ISO 8601>"}

  The channel, the type and the global switch are asked again when the job
  runs; the cadence is not, what was counted stays counted.

  ## Retry and give up

  A channel that fails for a while (`{:transient, _}`, a raise) is tried 12
  times, 1, 5, 15, 30, 60, 120, 180 and then 240 minutes apart, some 23 hours.
  A summary goes stale: it lasts as long as its window after the window's end,
  at least three hours and at most a day, and then the job is cancelled. The 13
  attempts reach past that day, so a job ends as stale, with a warning, and is
  not discarded in silence.
  A channel that answers `{:dropped, _}` ends the job, as Telegram does when
  some of a person's chats got the message: sending again would give those a
  second copy.

  ## One per source and channel

  The job is unique on `[:source_uuid, :channel]` in every state, for as long
  as its row is there. Where Oban's Pruner deletes finished jobs within a day,
  a sweep that runs again can send a digest twice (`mix phoenix_kit.doctor`
  warns).

  Still possible: a node killed between a send and the job being marked done
  sends it again, and so does a Telegram answer lost after Telegram had taken
  the message; a channel failing for longer than the summary lasts, or a send
  that may or may not have gone (`{:dropped, _}`), loses it. The two losses are
  logged as warnings.
  """

  use Oban.Worker,
    queue: :notifications,
    priority: 3,
    max_attempts: 13,
    unique: [
      period: :infinity,
      keys: [:source_uuid, :channel],
      # Listed by hand: an Oban schema before version 14 has no `suspended`
      # state, and a query that names it fails (`PhoenixKit.ObanSchema`).
      states: [
        :available,
        :scheduled,
        :executing,
        :retryable,
        :completed,
        :cancelled,
        :discarded
      ]
    ]

  require Logger

  alias PhoenixKit.Notifications
  alias PhoenixKit.Notifications.ChannelConfig
  alias PhoenixKit.Notifications.Channels
  alias PhoenixKit.Notifications.DeliveryResult
  alias PhoenixKit.Notifications.DigestWorker
  alias PhoenixKit.Notifications.Types
  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Utils.Stacktrace

  @pauses [1, 5, 15, 30, 60, 120, 180, 240]
  @shortest 3 * 3600
  @longest 24 * 3600

  @impl Oban.Worker
  def backoff(%Oban.Job{attempt: attempt}), do: Enum.at(@pauses, attempt - 1, 240) * 60

  # Past the mailer's SMTP deadline, and long enough for one message to many
  # Telegram chats: a job cut off in the middle sends to the first ones again.
  @impl Oban.Worker
  def timeout(_job), do: :timer.minutes(15)

  # When a summary of a window ending at `window_end` is too old to send.
  @doc false
  def expires_at(%DateTime{} = window_end, cadence) do
    lasts = cadence |> DigestWorker.window_seconds() |> min(@longest) |> max(@shortest)
    DateTime.add(window_end, lasts, :second)
  end

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"expires_at" => expires_at} = args}) do
    case parse_expires_at(expires_at) do
      {:ok, expires_at} ->
        if DateTime.compare(DateTime.utc_now(), expires_at) == :gt do
          Logger.warning("[DigestDeliveryWorker] #{about(args)} given up: the summary is stale")
          {:cancel, :expired}
        else
          deliver(args)
        end

      :error ->
        give_up(args)
    end
  end

  # A job with no expiry, or one that is not a string. DigestWorker always
  # writes ISO 8601; succeeding here would mark a digest delivered that was
  # never sent, and retrying a malformed value would burn every attempt.
  def perform(%Oban.Job{args: args}), do: give_up(args)

  defp give_up(args) do
    Logger.warning("[DigestDeliveryWorker] #{about(args)} given up: unreadable expiry")
    {:cancel, :expired}
  end

  defp parse_expires_at(value) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, datetime, _offset} -> {:ok, datetime}
      {:error, _reason} -> :error
    end
  end

  defp parse_expires_at(_value), do: :error

  defp about(%{} = args), do: "#{args["channel"]} digest to #{args["recipient_uuid"]}"
  defp about(_args), do: "digest"

  defp deliver(%{"recipient_uuid" => recipient, "channel" => channel_key} = args) do
    type_key = args["type_key"]

    with true <- Notifications.enabled?(),
         %{is_active: true} = user <- Auth.get_user(recipient),
         channel when not is_nil(channel) <- Channels.get_shown(channel_key),
         config = ChannelConfig.for_channel(user, channel_key),
         true <- ChannelConfig.enabled?(config),
         true <- ChannelConfig.type_enabled?(config, type_key, channel_key),
         types = Types.active(),
         true <- DigestWorker.counted_type?(type_key, types),
         true <- channel.configured?(user.uuid, config) do
      envelope =
        user
        |> DigestWorker.digest_envelope(type_key, args["count"], args["cadence"], nil, types)
        |> Map.put(:source_uuid, args["source_uuid"])

      case DigestWorker.deliver_guarded(channel, envelope, config) do
        {:failed, detail} -> {:error, detail}
        result -> settle(DeliveryResult.read(result), user, args)
      end
    else
      # Gone, or switched off since the sweep: nothing to send.
      _ -> :ok
    end
  rescue
    e -> failed(args, inspect(e.__struct__), __STACKTRACE__)
  catch
    kind, _reason -> failed(args, Atom.to_string(kind), __STACKTRACE__)
  end

  # The kind of failure and where: a message or a caught reason can quote what
  # was read, and Oban keeps what a job returns.
  defp failed(args, kind, stacktrace) do
    Logger.warning(
      "[DigestDeliveryWorker] #{about(args)} failed: #{kind}\n" <> Stacktrace.format(stacktrace)
    )

    {:error, kind}
  end

  defp settle(:ok, _user, _args), do: :ok

  # The class of a reason only: it can carry an address or a token.
  defp settle({:retry, reason}, _user, _args), do: {:error, class(reason)}

  defp settle({:snooze, seconds}, _user, _args), do: {:snooze, seconds}

  # An account without an address is nothing to look into.
  defp settle({:dropped, :no_recipient_email}, _user, args) do
    Logger.info("[DigestDeliveryWorker] #{about(args)} dropped: no_recipient_email")
  end

  defp settle({:dropped, reason}, _user, args) do
    Logger.warning("[DigestDeliveryWorker] #{about(args)} dropped: #{class(reason)}")
  end

  defp settle({:permanent, reason}, user, args) do
    DeliveryResult.soft_disable(user, args["channel"], reason)
    :ok
  end

  defp settle({:unexpected, _result}, _user, args) do
    Logger.warning("[DigestDeliveryWorker] #{about(args)}: unexpected deliver/2 result")
  end

  defp class(reason) when is_atom(reason), do: reason
  defp class({kind, _detail}) when is_atom(kind), do: kind
  defp class(_reason), do: :unknown
end
