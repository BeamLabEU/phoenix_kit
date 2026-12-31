defmodule PhoenixKit.Notifications.DigestWorker do
  @moduledoc """
  Aggregation engine: makes batched notification **summaries** for types a user
  put on a digest cadence (hourly / 12h / daily / weekly) instead of getting
  pinged for each event. It counts, posts the inbox summary itself and queues one
  `PhoenixKit.Notifications.DigestDeliveryWorker` job per channel, which sends
  and retries.

  One cron entry per cadence enqueues this worker with `%{"cadence" => "hourly"}`
  etc. The window is simply the cadence period (the hourly cron counts the last
  hour, daily the last day, …), ending at the cron tick that inserted the job
  rather than at the moment it runs, so a late run counts the same stretch
  (one later than a summary lasts is given up, below) and there's
  **no per-user last-sent state** to track. For each user who routes a type to
  a channel on this cadence, it counts that type's events in the window from the activity log and, if any, reports a
  single summary ("You have 1,432 new likes in the last hour.") for the channel.

  Only activity-driven types aggregate — standalone notifications are always
  immediate. Immediate cadences never reach here (they enqueue `DeliveryWorker`
  at creation time).

  The envelope's `source_uuid` is a key derived from the recipient, the type,
  the cadence and the end of the window the job counts
  (`digest_source_uuid/4`): one window's digest for one recipient and type has
  one key however many times the job runs, so it is queued and posted once. A
  second sweep of much the same stretch, queued in another minute (run by
  hand, say), is a window of its own and sends a second summary.

  A channel whose settings cannot be read is logged and does not cost the
  user's other channels their digest, nor anyone else theirs. A failure of the
  database, or to count, queue or post, lets the sweep go on to everyone else
  and then fails it, so Oban runs it again.
  A sweep that comes so late that its summaries would be too old to send
  (`DigestDeliveryWorker`) is cancelled with one warning.
  """

  use Oban.Worker,
    queue: :notifications,
    max_attempts: 6,
    unique: [
      period: 300,
      keys: [:cadence],
      states: [:available, :scheduled, :executing, :retryable]
    ]

  use Gettext, backend: PhoenixKitWeb.Gettext

  import Ecto.Query

  require Logger

  alias PhoenixKit.Activity.Entry
  alias PhoenixKit.Activity.Recipient
  alias PhoenixKit.Modules.Languages
  alias PhoenixKit.Notifications
  alias PhoenixKit.Notifications.ChannelConfig
  alias PhoenixKit.Notifications.Channels
  alias PhoenixKit.Notifications.DigestDeliveryWorker
  alias PhoenixKit.Notifications.Notification
  alias PhoenixKit.Notifications.Prefs
  alias PhoenixKit.Notifications.Types
  alias PhoenixKit.RepoHelper
  alias PhoenixKit.Users.Auth.User
  alias PhoenixKit.Utils.Date, as: UtilsDate
  alias PhoenixKit.Utils.RecipientLocale
  alias PhoenixKit.Utils.Routes
  alias PhoenixKit.Utils.Stacktrace

  @windows %{"hourly" => 3600, "12h" => 43_200, "daily" => 86_400, "weekly" => 604_800}

  @pauses [1, 2, 5, 10, 15]

  @impl Oban.Worker
  def backoff(%Oban.Job{attempt: attempt}), do: Enum.at(@pauses, attempt - 1, 15) * 60

  # Below Lifeline's rescue, or a long sweep would run twice at once.
  @impl Oban.Worker
  def timeout(_job), do: :timer.minutes(15)

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"cadence" => cadence}} = job)
      when is_map_key(@windows, cadence) do
    cond do
      stale?(job_window(job, cadence), cadence) ->
        Logger.warning(
          "[DigestWorker] #{cadence} sweep given up: its window is too old to report"
        )

        {:cancel, :expired}

      # Honor the global kill switch — same gate immediate notifications pass.
      Notifications.enabled?() ->
        run_sweep(job, cadence)

      true ->
        :ok
    end
  end

  def perform(_job), do: :ok

  # A summary of this window would no longer be sent.
  defp stale?(window, cadence) do
    expires_at = DigestDeliveryWorker.expires_at(window, cadence)
    DateTime.compare(DateTime.utc_now(), expires_at) == :gt
  end

  # --- Per-user sweep -------------------------------------------------------

  defp run_sweep(job, cadence) do
    run = %{
      cadence: cadence,
      range: job_range(job, cadence),
      window: job_window(job, cadence),
      types: Types.active()
    }

    case Enum.count(users_with_channel_config(), &(digest_user(&1, run) == :failed)) do
      0 -> :ok
      failed -> {:error, "digests could not be queued for #{failed} user(s)"}
    end
  end

  # Settings live in the user's JSON, so one can have any shape, and nothing may
  # end the sweep before everyone has had a turn.
  defp digest_user(user, run) do
    failures =
      Enum.flat_map(ChannelConfig.all_for(user), fn {channel_key, config} ->
        digest_channel(channel_key, config, user, run)
      end)

    log_failures(user, Enum.map(failures, fn {_fails_sweep?, line} -> line end))
    if Enum.any?(failures, &elem(&1, 0)), do: :failed, else: :ok
  end

  # Reading what the person chose fails the sweep only when the database did;
  # anything that goes wrong counting, queuing or posting does.
  defp digest_channel(channel_key, config, user, run) do
    planned = fn -> planned_types(channel_key, config, user, run.cadence) end

    case guarded(channel_key, &database_failure?/1, planned) do
      {:ok, type_keys} ->
        Enum.flat_map(type_keys, &report_type(user, channel_key, &1, run))

      {:failed, failure} ->
        [failure]
    end
  end

  # One type's count and report; whatever goes wrong there fails the sweep.
  defp report_type(user, channel_key, type_key, run) do
    report = fn -> digest_type(user, channel_key, type_key, run) end

    case guarded(channel_key, fn _ -> true end, report) do
      {:ok, _} -> []
      {:failed, failure} -> [failure]
    end
  end

  defp guarded(channel_key, fails_sweep?, fun) do
    {:ok, fun.()}
  rescue
    e ->
      line = failure(channel_key, inspect(e.__struct__), __STACKTRACE__)
      {:failed, {fails_sweep?.(e), line}}
  catch
    kind, _reason ->
      line = failure(channel_key, Atom.to_string(kind), __STACKTRACE__)
      {:failed, {fails_sweep?.(kind), line}}
  end

  # A dead pool exits where an unreachable database raises.
  defp database_failure?(%DBConnection.ConnectionError{}), do: true
  defp database_failure?(%Postgrex.Error{}), do: true
  defp database_failure?(:exit), do: true
  defp database_failure?(_other), do: false

  # The channel, the kind of failure and where. Never a setting's value, an
  # exception's message or a caught reason: they can quote what was read.
  defp failure(channel_key, kind, stacktrace),
    do: "#{kind} on channel #{inspect(channel_key)}\n" <> Stacktrace.format(stacktrace)

  # One line for a person in a run, however many of their channels failed.
  defp log_failures(_user, []), do: :ok

  defp log_failures(user, failures) do
    Logger.warning("[DigestWorker] user #{user.uuid} failed: " <> Enum.join(failures, "\n"))
  end

  # The types to report on this channel at this cadence.
  defp planned_types("inapp", config, user, cadence),
    do: inapp_cadenced_types(user, config, cadence)

  defp planned_types(channel_key, config, user, cadence) do
    # Among the shown channels only: a disabled module sends nothing.
    with [_ | _] = type_keys <- cadenced_types(channel_key, config, cadence),
         channel when not is_nil(channel) <- Channels.get_shown(channel_key),
         true <- ChannelConfig.enabled?(config),
         true <- may_be_set_up?(channel, config, user.uuid) do
      type_keys
    else
      _ -> []
    end
  end

  # A channel that cannot say keeps its job: the delivery asks again and is
  # retried, as for an immediate notification (`Channels.target?/3`, which lets
  # a core channel's failure through).
  defp may_be_set_up?(channel, config, user_uuid) do
    Channels.target?(channel, user_uuid, config)
  rescue
    e ->
      Logger.warning(
        "[DigestWorker] #{inspect(channel)} could not say whether #{user_uuid} is set up: " <>
          inspect(e.__struct__)
      )

      true
  catch
    :exit, _reason -> true
  end

  defp digest_type(user, channel_key, type_key, run) do
    count = count_events(user.uuid, type_key, run.range, channel_key, run.types)
    if count > 0, do: report(channel_key, user, type_key, count, run)
  end

  # In-app is a delivery mode too: post one aggregated inbox row, once a window.
  # The row is looked for first, read and dismissed ones included.
  defp report("inapp", user, type_key, count, run) do
    key = "digest:" <> digest_source_uuid(user.uuid, type_key, run.cadence, run.window)
    if posted?(user.uuid, key), do: :ok, else: post_inapp(user, key, type_key, count, run)
  end

  defp report(channel_key, user, type_key, count, run) do
    expires_at = DigestDeliveryWorker.expires_at(run.window, run.cadence)

    {:ok, _job} =
      %{
        "recipient_uuid" => user.uuid,
        "channel" => channel_key,
        "type_key" => type_key,
        "cadence" => run.cadence,
        "source_uuid" => digest_source_uuid(user.uuid, type_key, run.cadence, run.window),
        "count" => count,
        "expires_at" => DateTime.to_iso8601(expires_at)
      }
      |> DigestDeliveryWorker.new()
      |> Oban.insert()
  end

  defp post_inapp(user, key, type_key, count, run) do
    # The inbox row freezes its text at write time, so it needs the
    # recipient's locale exactly as the channel envelope does.
    locale = RecipientLocale.for_rendering(user)

    display = %{
      text: digest_body(locale, type_key, count, run.cadence, run.types),
      icon: "hero-bell",
      link: inbox_path(locale),
      dedupe_key: key
    }

    case Notifications.create_inapp(user.uuid, display) do
      {:ok, _} -> :ok
      # Another run of this sweep got there first (the unique index).
      {:error, _} -> true = posted?(user.uuid, key)
    end
  end

  defp posted?(user_uuid, key) do
    from(n in Notification,
      # A summary has no activity: with that said, the read goes through the
      # index on (activity_uuid, recipient_uuid) instead of the whole table.
      where: is_nil(n.activity_uuid) and n.recipient_uuid == ^user_uuid,
      where: fragment("?->>'dedupe_key' = ?", n.metadata, ^key)
    )
    |> repo().exists?()
  end

  # Types routed to this channel on exactly this cadence. A type that is on by
  # its own default has no entry in `types`, only the cadence chosen for it.
  # Absent or JSON `null` (`nil`) maps are treated as empty; any other non-map
  # corrupt value raises `Protocol.UndefinedError`, caught and logged by the
  # sweep per channel without leaking the value.
  defp cadenced_types(channel_key, config, cadence) do
    ["types", "cadences"]
    |> Enum.flat_map(fn field ->
      (Map.get(config, field) || %{})
      |> Enum.map(fn {type_key, _value} -> type_key end)
    end)
    |> Enum.uniq()
    |> Enum.filter(fn type_key ->
      ChannelConfig.cadence(config, type_key) == cadence and
        ChannelConfig.type_enabled?(config, type_key, channel_key)
    end)
  end

  # In-app types on this cadence — routing is checked against the user's in-app
  # prefs (not a `types` map, which the inapp config doesn't carry).
  defp inapp_cadenced_types(user, config, cadence) do
    (Map.get(config, "cadences") || %{})
    |> Enum.filter(fn {type_key, c} ->
      c == cadence and Prefs.user_wants_type?(user, type_key)
    end)
    |> Enum.map(&elem(&1, 0))
  end

  # One channel's delivery of one type: a raise, an exit or a throw is the
  # channel's own failure — logged, and the user's other channels and types go
  # on. Returns what `deliver/2` returns, or `{:failed, detail}`. The detail is
  # the failure's class only, never the exception's message or a caught reason:
  # they can carry data (a token, an address), and the log is read by admins.
  # The same rule as `Watchers.log_failure/3` and `SignInMethod.module_enabled?/1`.
  @doc false
  def deliver_guarded(channel, envelope, config) do
    RecipientLocale.in_locale(envelope.content_locale, fn ->
      channel.deliver(envelope, config)
    end)
  rescue
    e -> deliver_failed(channel, envelope, inspect(e.__struct__))
  catch
    kind, _reason -> deliver_failed(channel, envelope, to_string(kind))
  end

  defp deliver_failed(channel, envelope, detail) do
    Logger.warning(
      "[DigestDeliveryWorker] #{inspect(channel)} failed to deliver a digest to #{envelope.recipient_uuid}: #{detail}"
    )

    {:failed, detail}
  end

  # --- Data -----------------------------------------------------------------

  # Users who have any channel config key set. Which of their channels are on the
  # cadence is asked channel by channel in the sweep. (Configs live in the user
  # JSONB; there's no separate table to index.)
  defp users_with_channel_config do
    # "inapp" is a synthetic mode, not a registered channel, but its cadence
    # lives under the same `notification_channel:` prefix.
    keys = Enum.map(["inapp" | Channels.keys()], &ChannelConfig.config_key/1)

    condition =
      Enum.reduce(keys, dynamic(false), fn key, acc ->
        dynamic([u], ^acc or fragment("? \\? ?", u.custom_fields, ^key))
      end)

    from(u in User, where: u.is_active == true, where: ^condition)
    |> repo().all()
  end

  # The user's events of this type in the window: the entries that target them,
  # plus the fanned-out entries they get on this channel in a digest
  # (`PhoenixKit.Activity.Recipient`, written only for a digest channel, never for
  # the entry's own target, so nothing is counted twice).
  defp count_events(user_uuid, type_key, {since, until}, channel_key, types) do
    # What core emails itself was told at once, so no email digest counts it.
    case type_key |> actions_for_type(types) |> Enum.filter(&Types.routed?(&1, channel_key)) do
      [] ->
        0

      actions ->
        # Exclude self-actions (actor == target) to match the immediate path,
        # which never notifies a user about their own action.
        targeted =
          from(e in Entry,
            where:
              e.target_uuid == ^user_uuid and e.action in ^actions and e.inserted_at >= ^since and
                e.inserted_at < ^until and
                (is_nil(e.actor_uuid) or e.actor_uuid != e.target_uuid)
          )
          |> repo().aggregate(:count)

        targeted + count_fanned_out(user_uuid, actions, since, until, channel_key)
    end
  end

  defp count_fanned_out(user_uuid, actions, since, until, channel_key) do
    from(r in Recipient,
      join: e in Entry,
      on: e.uuid == r.activity_uuid,
      where:
        r.user_uuid == ^user_uuid and r.channel == ^channel_key and
          r.inserted_at >= ^DateTime.truncate(since, :second) and
          r.inserted_at < ^DateTime.truncate(until, :second) and e.action in ^actions and
          (is_nil(e.actor_uuid) or e.actor_uuid != r.user_uuid)
    )
    |> repo().aggregate(:count)
  end

  # Whether a type still has events to report among the active types.
  @doc false
  def counted_type?(type_key, types), do: actions_for_type(type_key, types) != []

  @doc false
  def window_seconds(cadence), do: @windows[cadence]

  # The action strings a type (or sub-type) key claims — from the active types.
  defp actions_for_type(type_key, types) do
    types
    |> Enum.flat_map(fn type ->
      [{type.key, type.actions} | Enum.map(type.sub_types, &{&1.key, &1.actions})]
    end)
    |> Enum.find_value([], fn {key, actions} -> if key == type_key, do: actions end)
  end

  # The stretch of time one job counts: the cadence period ending at the cron
  # tick that inserted it (`inserted_at` cut to the minute, as cron ticks are
  # per minute), as `{since, until}` with `until` excluded.
  #
  # Not "the period before now": a job that executes late (a busy queue, a
  # restart, a retry) would then start counting later than the previous run
  # stopped, and the events in between would be in no digest at all, having
  # never been delivered one by one either. Tied to the tick, one job's
  # stretch ends exactly where the next one's begins, whenever each executes.
  # A job that was never inserted (a direct call) counts up to now.
  @doc false
  def job_range(%Oban.Job{inserted_at: %DateTime{} = at}, cadence),
    do: range_until(minute(at), cadence)

  def job_range(_job, cadence), do: range_until(UtilsDate.utc_now(), cadence)

  defp range_until(until, cadence), do: {DateTime.add(until, -@windows[cadence], :second), until}

  # The end of the window the job counts, what its digest's key stands for. Not
  # "now", and not `scheduled_at`: Oban rewrites `scheduled_at` on every retry,
  # snooze and manual retry, so only `inserted_at` is the same on every attempt,
  # and the key must be. `scheduled_at` is the fallback for a job that was never
  # inserted. The end, not the start of the cadence period: a cron entry moved
  # to another hour would give two windows one key.
  @doc false
  def job_window(job, _cadence),
    do: minute(job.inserted_at || job.scheduled_at || UtilsDate.utc_now())

  defp minute(%DateTime{} = at), do: %{at | second: 0, microsecond: {0, 6}}

  # A digest's idempotency key: a uuid (v5 layout) derived from the recipient,
  # the type, the cadence and the end of the window, so one window's digest
  # for one recipient and type has one key however many times its job runs.
  @doc false
  def digest_source_uuid(user_uuid, type_key, cadence, %DateTime{} = window) do
    <<a::32, b::16, _::4, c::12, _::2, d::14, e::48, _::32>> =
      :crypto.hash(
        :sha,
        Enum.join(["digest", user_uuid, type_key, cadence, DateTime.to_unix(window)], "|")
      )

    Ecto.UUID.cast!(<<a::32, b::16, 5::4, c::12, 2::2, d::14, e::48>>)
  end

  # Public for testing the envelope and its locale contract. `window` is the
  # end of the window the digest is for (default: this minute).
  @doc false
  def digest_envelope(user, type_key, count, cadence, window \\ nil, types \\ nil) do
    locale = RecipientLocale.for_rendering(user)
    window = window || minute(UtilsDate.utc_now())

    %{
      recipient_uuid: user.uuid,
      type_key: type_key,
      notification_uuid: nil,
      source_uuid: digest_source_uuid(user.uuid, type_key, cadence, window),
      locale: RecipientLocale.base(user),
      content_locale: locale,
      icon: "hero-bell",
      title: nil,
      text: digest_body(locale, type_key, count, cadence, types),
      url: Routes.base_url() <> inbox_path(locale)
    }
  end

  # The inbox in the recipient's language: `Routes.path/1` takes the locale
  # from the process, which in this worker is the default one — the text was
  # Estonian and the button opened the English inbox (zai, 2026-11-25).
  # The recipient's full dialect when the site serves it (`en-GB` beside
  # `en-US`): the implicit lookup inside `in_locale/2` reduced it to the base
  # language, which opened the default dialect's inbox.
  defp inbox_path(locale) do
    if dialect_served?(locale),
      do: Routes.path("/admin/notifications", locale: locale),
      else: RecipientLocale.in_locale(locale, fn -> Routes.path("/admin/notifications") end)
  end

  defp dialect_served?(locale) do
    Languages.language_enabled?(locale)
  rescue
    _ -> false
  catch
    :exit, _ -> false
  end

  # An Oban worker process starts on the default locale, so the digest strings
  # would render in it no matter who the recipient is — the catalogues carry
  # translations for them (ru, et) that nobody would ever see. Both digest
  # surfaces (the channel envelope and the in-app inbox row) freeze their text
  # at write time, so both build it here, inside the recipient's locale.
  # (`%{label}` goes through `Types.translate/2`, so it is in the recipient's
  # locale too.)
  defp digest_body(locale, type_key, count, cadence, types) do
    RecipientLocale.in_locale(locale, fn ->
      digest_text(count, type_label(type_key, types), cadence)
    end)
  end

  defp digest_text(count, label, cadence) do
    gettext("You have %{count} new %{label} %{period}.",
      count: count,
      label: label,
      period: period_phrase(cadence)
    )
  end

  defp period_phrase("hourly"),
    do: gettext("in the last hour")

  defp period_phrase("12h"),
    do: gettext("in the last 12 hours")

  defp period_phrase("daily"),
    do: gettext("in the last day")

  defp period_phrase("weekly"),
    do: gettext("in the last week")

  defp period_phrase(_), do: ""

  defp type_label(type_key, types) do
    (types || Types.list())
    |> Enum.flat_map(fn type ->
      [
        {type.key, Types.translate(type, :label)}
        | Enum.map(type.sub_types, &{&1.key, Types.translate(&1, :label)})
      ]
    end)
    |> Enum.find_value(type_key, fn {key, label} ->
      if key == type_key, do: String.downcase(label)
    end)
  end

  defp repo, do: RepoHelper.repo()
end
