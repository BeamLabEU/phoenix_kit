defmodule PhoenixKit.Notifications.Channels do
  @moduledoc """
  Registry of notification delivery channels.

  `list/0` returns core channels first, then channels contributed by feature
  modules via `PhoenixKit.Module`'s `notification_channels/0` — the same
  core-first, dedupe-by-key, rescue-guarded merge that
  `PhoenixKit.Notifications.Types.list/0` uses for types. A module channel whose
  `key/0` collides with a core (or already-seen) key is dropped with a warning,
  so core always wins.

  `shown/0` is `list/0` narrowed the way `PhoenixKit.Notifications.Types.shown/0`
  narrows types: core's channels and those of the modules that are **enabled**.
  What a person is shown — the settings matrix, the Messages page — works off
  `shown/0`, and so does what is sent: routing (`target?/3`), the delivery
  worker and the digest sweep never send through the channel of a disabled
  module. Hidden from the person, it would otherwise keep sending where they
  can no longer switch it off.

  Every entry is a module implementing `PhoenixKit.Notifications.Channel`.

  ## Calls into a channel

  A module's channel is someone else's code. `label/1`, `icon/1`,
  `configured?/3`, `connect_path/1`, `message_spec/1`, `message_defaults/2`,
  `message_preview/4` and `message_note/3` call it and never raise: a raise, an
  exit or a throw is logged as a warning (once a minute per channel and call)
  and answers "not configured" / "no spec" / nil, so one broken channel cannot
  break a settings page for the channels that work. Routing asks `target?/3`
  instead, which keeps a failing channel of an enabled module as a target; the
  delivery worker asks the channel itself, so that a failure of the moment is
  retried rather than discarded. The warnings of the registry itself (a
  duplicate key, a `notification_channels/0` that fails) are throttled the
  same way.
  """

  require Logger

  alias PhoenixKit.ModuleRegistry

  # Core channels ship here. Keep alphabetical-by-key for stable UI ordering.
  @core_channels [
    PhoenixKit.Notifications.Channels.Email,
    PhoenixKit.Notifications.Channels.Push,
    PhoenixKit.Notifications.Channels.Telegram
  ]

  @doc """
  All registered channel modules — core first, then valid module-contributed
  ones, with duplicate keys rejected (first claim wins). Modules count whether
  enabled or not; for what to show a person, use `shown/0`.
  """
  @spec list() :: [module()]
  def list, do: build(ModuleRegistry.all_modules())

  @doc """
  The channels to show a person: core's and those of the modules that are
  enabled. Same order and duplicate rule as `list/0`.
  """
  @spec shown() :: [module()]
  def shown, do: build(ModuleRegistry.enabled_modules())

  defp build(modules) do
    Enum.reduce(@core_channels ++ external_channels(modules), {[], MapSet.new()}, fn mod,
                                                                                     {acc, seen} ->
      case safe_key(mod) do
        nil ->
          {acc, seen}

        key ->
          if MapSet.member?(seen, key) do
            warn_duplicate(mod, key)
            {acc, seen}
          else
            {[mod | acc], MapSet.put(seen, key)}
          end
      end
    end)
    |> elem(0)
    |> Enum.reverse()
  end

  defp warn_duplicate(mod, key) do
    warn_throttled({mod, :duplicate_key}, fn ->
      "[Notifications.Channels] duplicate channel key #{inspect(key)} from #{inspect(mod)} ignored"
    end)
  end

  @doc "The channel module for `key`, or `nil`."
  @spec get(String.t()) :: module() | nil
  def get(key) when is_binary(key) do
    Enum.find(list(), fn mod -> safe_key(mod) == key end)
  end

  @doc "The channel module for `key` among `shown/0`, or `nil`."
  @spec get_shown(String.t()) :: module() | nil
  def get_shown(key) when is_binary(key) do
    Enum.find(shown(), fn mod -> safe_key(mod) == key end)
  end

  @doc "All channel keys, in `list/0` order."
  @spec keys() :: [String.t()]
  def keys, do: Enum.map(list(), & &1.key())

  # Collect `notification_channels/0` from every registered module, rescue-guarded
  # per module so one bad callback can't take down the whole registry.
  defp external_channels(modules) do
    modules
    |> Enum.flat_map(fn mod ->
      # `Code.ensure_loaded?/1` first — `function_exported?/3` answers false for
      # a module that simply hasn't been loaded yet (the norm under a release's
      # lazy loading), which would silently drop that module's channels. Mirrors
      # `PhoenixKit.Notifications.Types.external_types/0`.
      if Code.ensure_loaded?(mod) and function_exported?(mod, :notification_channels, 0) do
        try do
          mod.notification_channels() |> List.wrap()
        rescue
          e ->
            warn_throttled({mod, :notification_channels}, fn ->
              "[Notifications.Channels] #{inspect(mod)}.notification_channels/0 failed: #{Exception.message(e)}"
            end)

            []
        end
      else
        []
      end
    end)
  end

  # ── Calls into a channel (never raise) ────────────────────────────────

  @doc "The channel's label; its key when it cannot say."
  @spec label(module()) :: String.t()
  def label(channel) do
    case call(channel, :label, [], nil) do
      label when is_binary(label) and label != "" -> label
      _ -> safe_key(channel) || inspect(channel)
    end
  end

  @doc "The channel's Heroicon name, or nil."
  @spec icon(module()) :: String.t() | nil
  def icon(channel) do
    case call(channel, :icon, [], nil) do
      icon when is_binary(icon) -> icon
      _ -> nil
    end
  end

  @doc "Whether the user is set up on the channel; false when it cannot say."
  @spec configured?(module(), String.t() | nil, map()) :: boolean()
  def configured?(channel, user_uuid, config) do
    if call(channel, :configured?, [user_uuid, config], false), do: true, else: false
  end

  @doc """
  Whether the channel is a delivery target for the user: what routing asks.

  A core channel is asked as it always was — a failure propagates. A module's
  channel that fails is **kept** as a target (with a warning) when its module
  is enabled (the channel is in `shown/0`): the delivery job asks again and
  Oban retries it, so a failure of the moment loses nothing, while the
  recipient's in-app row and other channels are not lost to it. By design, an
  enabled channel that fails every time costs `max_attempts` failed jobs per
  delivery. The channel of a disabled module is never a target, and is not
  asked. A module's channel that does not have `configured?/2` at all is not
  set up for anyone: it is not a target.
  """
  @spec target?(module(), String.t() | nil, map()) :: boolean()
  def target?(channel, user_uuid, config) when channel in @core_channels,
    do: if(channel.configured?(user_uuid, config), do: true, else: false)

  def target?(channel, user_uuid, config) do
    if Code.ensure_loaded?(channel) and function_exported?(channel, :configured?, 2) and
         channel in shown() do
      case call(channel, :configured?, [user_uuid, config], :failed) do
        :failed -> true
        configured -> if configured, do: true, else: false
      end
    else
      false
    end
  end

  @doc false
  # A channel core ships, which is asked directly rather than through `call/4`.
  @spec core?(module()) :: boolean()
  def core?(channel), do: channel in @core_channels

  @doc "Where the user connects the channel, or nil."
  @spec connect_path(module()) :: String.t() | nil
  def connect_path(channel) do
    case call(channel, :connect_path, [], nil) do
      path when is_binary(path) -> path
      _ -> nil
    end
  end

  @doc """
  What an operator may write for the channel's message, or nil: the channel
  has no `message_spec/0`, it failed, or what it answered is not a spec — a
  non-empty list of unique `parts` (lower-case letters, digits and `_`, not
  `version`, `default_hash` or `updated_by`, which a saved wording keeps beside
  its parts, nor e-mail's `subject` and `markdown`), a
  list of `variables`, and a positive `limits` entry for every part.
  """
  @spec message_spec(module()) :: PhoenixKit.Notifications.Channel.message_spec() | nil
  def message_spec(channel) do
    case call(channel, :message_spec, [], nil) do
      nil ->
        nil

      spec ->
        case valid_spec(spec) do
          {:ok, spec} ->
            spec

          :error ->
            warn_throttled({channel, :invalid_spec}, fn ->
              "[Notifications.Channels] #{inspect(channel)}.message_spec/0 is not a spec: #{inspect(spec, limit: 20, printable_limit: 200)}"
            end)

            nil
        end
    end
  end

  @doc "The channel's default wording in `locale`, `%{part => template}`; `%{}` when it has none."
  @spec message_defaults(module(), String.t() | nil) :: %{optional(String.t()) => String.t()}
  def message_defaults(channel, locale) do
    case call(channel, :message_defaults, [locale], nil) do
      %{} = defaults ->
        Map.filter(defaults, fn {part, text} -> is_binary(part) and is_binary(text) end)

      _ ->
        %{}
    end
  end

  @doc "The channel's plain-text preview of `parts`, or nil."
  @spec message_preview(module(), map(), map(), String.t() | nil) :: String.t() | nil
  def message_preview(channel, parts, sample_envelope, locale) do
    case call(channel, :message_preview, [parts, sample_envelope, locale], nil) do
      text when is_binary(text) -> text
      _ -> nil
    end
  end

  @doc "The channel's one-line note under the editor, or nil."
  @spec message_note(module(), map(), String.t() | nil) :: String.t() | nil
  def message_note(channel, parts, locale) do
    case call(channel, :message_note, [parts, locale], nil) do
      note when is_binary(note) and note != "" -> note
      _ -> nil
    end
  end

  # `default` for a callback the channel does not have, and for one that
  # raises, exits or throws (a dead pool exits; it does not raise).
  defp call(channel, fun, args, default) do
    if Code.ensure_loaded?(channel) and function_exported?(channel, fun, length(args)) do
      apply(channel, fun, args)
    else
      default
    end
  rescue
    e ->
      warn_failed(channel, fun, length(args), Exception.message(e))
      default
  catch
    kind, reason ->
      warn_failed(channel, fun, length(args), "#{kind}: #{inspect(reason)}")
      default
  end

  defp warn_failed(channel, fun, arity, detail) do
    warn_throttled({channel, fun}, fn ->
      "[Notifications.Channels] #{inspect(channel)}.#{fun}/#{arity} failed: #{detail}"
    end)
  end

  # A channel is asked per recipient and per page view: one warning per
  # channel and call a minute, not one per ask. The time of the last warning
  # lives in an `:atomics` cell that is created once per key and kept in
  # `:persistent_term` — updating an existing persistent term would make the
  # VM scan every process, and the cell is claimed with a compare-and-swap, so
  # that of two racing callers only one logs.
  @warn_every_ms 60_000

  defp warn_throttled(what, message) do
    now = System.monotonic_time(:millisecond)
    cell = warn_cell(what, now)
    last = :atomics.get(cell, 1)

    if now - last >= @warn_every_ms and :atomics.compare_exchange(cell, 1, last, now) == :ok do
      Logger.warning(message.())
    end

    :ok
  end

  defp warn_cell(what, now) do
    key = {__MODULE__, :warned, what}

    case :persistent_term.get(key, nil) do
      nil ->
        cell = :atomics.new(1, signed: true)
        :atomics.put(cell, 1, now - @warn_every_ms)
        :persistent_term.put(key, cell)
        cell

      cell ->
        cell
    end
  end

  @doc false
  # For tests: forget which warnings were given (every cell is due again).
  def reset_warnings do
    now = System.monotonic_time(:millisecond)

    for {{__MODULE__, :warned, _}, cell} <- :persistent_term.get(),
        do: :atomics.put(cell, 1, now - @warn_every_ms)

    :ok
  end

  @part_name ~r/\A[a-z][a-z0-9_]*\z/
  # What a saved wording stores beside its parts (`Messages.save/6`).
  # Also e-mail's own part names: the editor treats those as e-mail's.
  @reserved_parts ~w(version default_hash updated_by subject markdown)
  @variable_name ~r/\A[^{}\s]+\z/

  defp valid_spec(%{parts: [_ | _] = parts, variables: variables, limits: %{} = limits}) do
    if Enum.all?(parts, &(is_binary(&1) and Regex.match?(@part_name, &1))) and
         Enum.all?(parts, &(&1 not in @reserved_parts)) and
         parts == Enum.uniq(parts) and
         is_list(variables) and
         Enum.all?(variables, &(is_binary(&1) and Regex.match?(@variable_name, &1))) and
         Enum.all?(parts, &pos_integer?(limits[&1])) do
      {:ok, %{parts: parts, variables: Enum.uniq(variables), limits: Map.take(limits, parts)}}
    else
      :error
    end
  end

  defp valid_spec(_spec), do: :error

  defp pos_integer?(n), do: is_integer(n) and n > 0

  # A channel module must load and answer key/0 with a binary, or it's skipped.
  defp safe_key(mod) do
    if Code.ensure_loaded?(mod) and function_exported?(mod, :key, 0) do
      case mod.key() do
        key when is_binary(key) and key != "" -> key
        _ -> nil
      end
    end
  rescue
    _ -> nil
  end
end
