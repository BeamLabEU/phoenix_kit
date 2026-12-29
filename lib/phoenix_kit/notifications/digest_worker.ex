defmodule PhoenixKit.Notifications.DigestWorker do
  @moduledoc """
  Aggregation engine: sends batched notification **summaries** for types a user
  put on a digest cadence (hourly / 12h / daily / weekly) instead of getting
  pinged for each event.

  One cron entry per cadence enqueues this worker with `%{"cadence" => "hourly"}`
  etc. The window is simply the cadence period (the hourly cron counts the last
  hour, daily the last day, …), ending at the cron tick that inserted the job
  rather than at the moment it runs, so a late run loses nothing and there's
  **no per-user last-sent state** to track. For each user who routes a type to a channel on this cadence, it counts
  that type's events in the window from the activity log and, if any, delivers a
  single summary ("You have 1,432 new likes in the last hour.") via the channel.

  Only activity-driven types aggregate — standalone notifications are always
  immediate. Immediate cadences never reach here (they enqueue `DeliveryWorker`
  at creation time).

  The envelope's `source_uuid` is a key derived from the recipient, the type,
  the cadence and the start of the cadence window the job was inserted in
  (`digest_source_uuid/4`): one window's digest for one recipient and type has
  one key however many times the job runs, so a channel that deduplicates on
  it sends the digest once.

  A channel of a module that fails does not cost the user's other channels or
  types their digest: each channel and type is delivered under its own guard.
  """

  use Oban.Worker,
    queue: :notifications,
    max_attempts: 3,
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
  alias PhoenixKit.Notifications.Prefs
  alias PhoenixKit.Notifications.Types
  alias PhoenixKit.RepoHelper
  alias PhoenixKit.Users.Auth.User
  alias PhoenixKit.Utils.Date, as: UtilsDate
  alias PhoenixKit.Utils.RecipientLocale
  alias PhoenixKit.Utils.Routes
  alias PhoenixKit.Utils.Stacktrace

  @windows %{"hourly" => 3600, "12h" => 43_200, "daily" => 86_400, "weekly" => 604_800}

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"cadence" => cadence}} = job)
      when is_map_key(@windows, cadence) do
    # Honor the global kill switch — same gate immediate notifications pass.
    if Notifications.enabled?() do
      since = job_range(job, cadence)
      window = job_window(job, cadence)
      types = Types.shown()

      cadence
      |> users_with_cadence()
      |> Enum.each(&digest_user(&1, cadence, since, window, types))
    end

    :ok
  end

  def perform(_job), do: :ok

  # --- Per-user sweep -------------------------------------------------------

  defp digest_user(user, cadence, since, window, types) do
    Enum.each(ChannelConfig.all_for(user), fn {channel_key, config} ->
      digest_config(channel_key, config, user, cadence, since, window, types)
    end)
  rescue
    # The kind of failure only: a message or a reason can quote what was read.
    e ->
      Logger.warning(
        "[DigestWorker] user #{user.uuid} failed: #{inspect(e.__struct__)}\n" <>
          Stacktrace.format(__STACKTRACE__)
      )
  catch
    # Neither an exit (dead pool, timeout) nor a throw may abort the sweep: an
    # Oban retry would re-send every digest already delivered to earlier users.
    kind, _reason -> Logger.warning("[DigestWorker] user #{user.uuid} failed: #{kind}")
  end

  # In-app is a delivery mode too: post one aggregated inbox row.
  defp digest_config("inapp", config, user, cadence, since, _window, types),
    do: digest_inapp(user, config, cadence, since, types)

  defp digest_config(channel_key, config, user, cadence, since, window, types) do
    # Among the shown channels only: a disabled module sends nothing.
    channel = Channels.get_shown(channel_key)

    if deliverable_channel?(channel, config, user.uuid) do
      Enum.reduce_while(cadenced_types(config, cadence), :ok, fn type_key, :ok ->
        case digest_type(user, channel, config, type_key, cadence, since, window, types) do
          :disabled -> {:halt, :disabled}
          _ -> {:cont, :ok}
        end
      end)
    end
  end

  # A core channel is asked as it always was (a failure reaches the per-user
  # guard); a module's channel through the guarded call, so that one that
  # fails is "not configured" for this sweep and the user's other channels
  # still go out.
  @doc false
  def deliverable_channel?(nil, _config, _uuid), do: false

  def deliverable_channel?(channel, config, uuid) do
    ChannelConfig.enabled?(config) and
      if Channels.core?(channel),
        do: channel.configured?(uuid, config),
        else: Channels.configured?(channel, uuid, config)
  end

  # In-app digest: for each type the user wants in-app (routing lives in
  # `notification_preferences`) that's on this cadence, post ONE summary inbox
  # row rather than the per-event rows the creation path suppressed.
  defp digest_inapp(user, config, cadence, since, types) do
    for type_key <- inapp_cadenced_types(user, config, cadence) do
      count = count_events(user.uuid, type_key, since, "inapp", types)

      if count > 0 do
        # The inbox row freezes its text at write time, so it needs the
        # recipient's locale exactly as the channel envelope does.
        locale = RecipientLocale.for_rendering(user)

        Notifications.create_inapp(user.uuid, %{
          text: digest_body(locale, type_key, count, cadence, types),
          icon: "hero-bell",
          link: inbox_path(locale)
        })
      end
    end
  end

  # Types routed to this channel on exactly this cadence.
  defp cadenced_types(config, cadence) do
    config
    |> Map.get("types", %{})
    |> Enum.filter(fn {type_key, on} ->
      on == true and ChannelConfig.cadence(config, type_key) == cadence
    end)
    |> Enum.map(&elem(&1, 0))
  end

  # In-app types on this cadence — routing is checked against the user's in-app
  # prefs (not a `types` map, which the inapp config doesn't carry).
  defp inapp_cadenced_types(user, config, cadence) do
    config
    |> Map.get("cadences", %{})
    |> Enum.filter(fn {type_key, c} ->
      c == cadence and Prefs.user_wants_type?(user, type_key)
    end)
    |> Enum.map(&elem(&1, 0))
  end

  defp digest_type(user, channel, config, type_key, cadence, since, window, types) do
    count = count_events(user.uuid, type_key, since, channel.key(), types)

    if count > 0 do
      envelope = digest_envelope(user, type_key, count, cadence, window, types)

      case deliver_guarded(channel, envelope, config) do
        :ok ->
          :ok

        {:error, {:permanent, reason}} ->
          soft_disable(user, channel.key(), reason)
          :disabled

        # A failed digest waits for the next window — no retry state to keep.
        # Log only the failure class, never raw error payloads (which can carry
        # addresses or tokens).
        other ->
          Logger.info(
            "[DigestWorker] #{channel.key()} digest deferred: #{describe_failure(other)}"
          )

          :ok
      end
    end
  end

  defp soft_disable(user, channel_key, reason) do
    ChannelConfig.update(user, channel_key, fn config ->
      config
      |> Map.put("enabled", false)
      |> Map.put("status", "disabled")
      |> Map.put("disabled_reason", describe_reason(reason))
    end)
  end

  defp describe_reason(reason) when is_binary(reason), do: reason
  defp describe_reason(reason), do: inspect(reason)

  defp describe_failure({:error, {kind, _reason}}) when is_atom(kind), do: to_string(kind)

  defp describe_failure({:error, {kind, _reason}, _retry_ms}) when is_atom(kind),
    do: to_string(kind)

  defp describe_failure({:failed, detail}), do: detail
  defp describe_failure(_other), do: "unexpected_result"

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
      "[DigestWorker] #{inspect(channel)} failed to deliver a digest to #{envelope.recipient_uuid}: #{detail}"
    )

    {:failed, detail}
  end

  # --- Data -----------------------------------------------------------------

  # Users who have any channel config key set — filtered in Elixir to those
  # actually using this cadence. (Configs live in the user JSONB; there's no
  # separate table to index.)
  defp users_with_cadence(cadence) do
    # "inapp" is a synthetic mode, not a registered channel, but its cadence
    # lives under the same `notification_channel:` prefix.
    keys = Enum.map(["inapp" | Channels.keys()], &ChannelConfig.config_key/1)

    condition =
      Enum.reduce(keys, dynamic(false), fn key, acc ->
        dynamic([u], ^acc or fragment("? \\? ?", u.custom_fields, ^key))
      end)

    from(u in User, where: u.is_active == true, where: ^condition)
    |> repo().all()
    |> Enum.filter(&wants_digest?(&1, cadence))
  end

  # Settings live in the user's JSON, so one can have any shape. Asked one user
  # at a time: a raise here would end the sweep before anyone got a digest.
  defp wants_digest?(user, cadence) do
    user
    |> ChannelConfig.all_for()
    |> Enum.any?(fn
      {"inapp", config} -> inapp_cadenced_types(user, config, cadence) != []
      {_ck, config} -> cadenced_types(config, cadence) != []
    end)
  rescue
    e -> skip_user(user, inspect(e.__struct__))
  catch
    kind, _reason -> skip_user(user, Atom.to_string(kind))
  end

  # The line names the user and the kind of failure, never the setting's value.
  defp skip_user(user, kind) do
    Logger.warning(
      "[DigestWorker] user #{user.uuid} skipped: notification settings cannot be read (#{kind})"
    )

    false
  end

  # The user's events of this type in the window: the entries that target them,
  # plus the fanned-out entries they get on this channel in a digest
  # (`PhoenixKit.Activity.Recipient`, written only for a digest channel, never for
  # the entry's own target, so nothing is counted twice).
  defp count_events(user_uuid, type_key, {since, until}, channel_key, types) do
    case actions_for_type(type_key, types) do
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

  # The action strings a type (or sub-type) key claims — from the shown types.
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
  def job_range(%Oban.Job{inserted_at: %DateTime{} = at}, cadence) do
    range_until(%{at | second: 0, microsecond: {0, 6}}, cadence)
  end

  def job_range(_job, cadence), do: range_until(UtilsDate.utc_now(), cadence)

  defp range_until(until, cadence), do: {DateTime.add(until, -@windows[cadence], :second), until}

  # The cadence window the job stands for: its `inserted_at` truncated to the
  # cadence. Not "now", and not `scheduled_at`: Oban rewrites `scheduled_at`
  # on every retry, snooze and manual retry, so only `inserted_at` is the same
  # on every attempt, and the envelope's `source_uuid` must be.
  # `scheduled_at` is the fallback for a job that was never inserted.
  @doc false
  def job_window(job, cadence) do
    at = job.inserted_at || job.scheduled_at || UtilsDate.utc_now()
    window_start(at, cadence)
  end

  defp window_start(%DateTime{} = at, cadence) do
    size = @windows[cadence]
    at |> DateTime.to_unix() |> div(size) |> Kernel.*(size) |> DateTime.from_unix!()
  end

  # A digest's idempotency key: a uuid (v5 layout) derived from the recipient,
  # the type, the cadence and the start of the window, so one window's digest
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
  # start of the cadence window the digest is for (default: the current one).
  @doc false
  def digest_envelope(user, type_key, count, cadence, window \\ nil, types \\ nil) do
    locale = RecipientLocale.for_rendering(user)
    window = window || window_start(UtilsDate.utc_now(), cadence)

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
