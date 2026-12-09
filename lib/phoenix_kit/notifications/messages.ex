defmodule PhoenixKit.Notifications.Messages do
  @moduledoc """
  The wording of notification messages an operator changed in Settings →
  Notifications → Messages (item 20 of the boss's fourth Projects list,
  decided with Max on 2026-11-20).

  ## What can be changed

  Per notification type and channel, in one language at a time:

    * **email**: the `subject` (one line) and the body, as `markdown`;
    * **telegram**: the `text` (plain);
    * any other channel that describes its wording
      (`PhoenixKit.Notifications.Channel.message_spec/0`): the parts, variables
      and limits it names, and the defaults it gives
      (`message_defaults/1`). A channel without a spec has no editable wording.

  The layout and branding (Settings → branding), the email's button and the
  Telegram button stay the renderer's: an edit can never remove the way to
  the record or to the reader's settings.

  The type is a notification type's key (`"projects"`, a sub-type's
  `"projects.ready"`), or `"*"` for every notification.

  ## How a message is chosen

  Part by part, the first that has the part — the type first, then the
  language:

    1. the type's own wording, in the reader's language (`pt_BR` and
       `pt-BR` are one), then in its base language (an `en` edit covers
       `en-GB`);
    2. for a sub-type, its base type's, the same way;
    3. the `"*"` wording ("Every notification"), the same way;
    4. what there was before: a host's file, then the translated default.

  A language nobody edited keeps its translated default: an English edit
  never un-translates a Russian reader (Max, 2026-11-20).

  ## Variables

  `{{name}}` only — two braces, the value escaped where the channel needs it
  (the email's HTML), substituted after the Markdown is rendered, in one
  pass, so a comment holding `{{subject}}` or Markdown is shown as written.
  Three braces (raw HTML) are refused: operators write no HTML. A variable
  the channel does not have is refused on save (`variables/1`).

  ## Storage

  One settings entry per `(type, channel, language)`, key
  `"notification_message:<type>:<channel>:<language>"`, value
  `%{"subject", "markdown" | "text", "version", "default_hash",
  "updated_by"}`. A save goes through the settings history (who, before,
  after); a reset is logged in the activity feed. `version` (a token, never
  reused) refuses a save or a reset made from an older copy ("someone else
  saved this meanwhile"); it is checked and the row written under the row's
  lock.
  `default_hash` is the default the wording was written against, so the
  editor can say when the default changed since.

  ## Who

  The `settings.messages` permission (`may_edit?/1`); the Owner always.
  """

  use Gettext, backend: PhoenixKitWeb.Gettext

  alias PhoenixKit.Activity
  alias PhoenixKit.Email.CoreTemplates
  alias PhoenixKit.Notifications.Channels
  alias PhoenixKit.Notifications.Types
  alias PhoenixKit.RepoHelper
  alias PhoenixKit.Settings
  alias PhoenixKit.Settings.History
  alias PhoenixKit.Settings.Queries
  alias PhoenixKit.Settings.Setting
  alias PhoenixKit.Users.Auth.Scope
  alias PhoenixKit.Utils.RecipientLocale

  @prefix "notification_message:"
  @all "*"

  # E-mail and Telegram are core's own and keep their tables; any other shown
  # channel describes itself (`Channels.message_spec/1`).
  @parts %{"email" => ~w(subject markdown), "telegram" => ~w(text)}

  @limits %{
    "email" => %{"subject" => 200, "markdown" => 10_000},
    "telegram" => %{"text" => 3_500}
  }

  @variables %{
    "email" =>
      ~w(subject text quote url action_label reason settings_url settings_label logo_url accent_color),
    "telegram" => ~w(title text quote url reason settings_url)
  }

  @doc """
  The channels whose wording can be changed: e-mail and Telegram, then every
  other shown channel with a `message_spec/0`, in the channels' order.
  """
  @spec channels() :: [String.t()]
  def channels do
    external =
      for channel <- Channels.shown(),
          key = channel.key(),
          not is_map_key(@parts, key),
          Channels.message_spec(channel) != nil,
          do: key

    (Map.keys(@parts) |> Enum.sort()) ++ external
  end

  @doc "The parts of a channel's message an operator writes."
  @spec parts(String.t()) :: [String.t()]
  def parts(channel), do: field(@parts, channel, :parts, [])

  @doc "The variables a channel's message offers, in the order the editor lists them."
  @spec variables(String.t()) :: [String.t()]
  def variables(channel), do: field(@variables, channel, :variables, [])

  @doc """
  The longest a part of a channel's message may be, in characters; nil for a
  part the channel does not have. Limits are per channel: Telegram's `text` and
  another channel's `text` are not the same limit.
  """
  @spec limit(String.t(), String.t()) :: pos_integer() | nil
  def limit(channel, part), do: field(@limits, channel, :limits, %{})[part]

  # What e-mail and Telegram have in `table`, or what the channel's own spec
  # says in `key`, or `default`.
  defp field(table, channel, key, default) do
    case table do
      %{^channel => value} ->
        value

      _ ->
        case shown_spec(channel) do
          {_module, spec} -> Map.fetch!(spec, key)
          nil -> default
        end
    end
  end

  # `{module, spec}` of a shown channel that is not e-mail or Telegram and
  # describes its wording, or nil.
  defp shown_spec(channel) when is_binary(channel) and not is_map_key(@parts, channel) do
    with module when not is_nil(module) <- Channels.get_shown(channel),
         %{} = spec <- Channels.message_spec(module) do
      {module, spec}
    else
      _ -> nil
    end
  end

  defp shown_spec(_channel), do: nil

  @doc "The key standing for every notification type."
  def all_types, do: @all

  @doc """
  The Telegram message as it is sent without an edit, as a template: what the
  editor starts from.
  """
  @spec telegram_default() :: String.t()
  def telegram_default, do: "{{title}}\n\n{{text}}\n\n{{quote}}\n\n{{reason}}\n{{settings_url}}"

  @doc """
  The default parts of a channel's message in `locale`, as the editor shows
  them and as `default_hash/2` hashes them.
  """
  @spec default_parts(String.t(), String.t() | nil) :: map()
  def default_parts("email", locale) do
    defaults = RecipientLocale.in_locale(locale, fn -> CoreTemplates.notification_defaults() end)
    %{"subject" => defaults.subject, "markdown" => defaults.markdown}
  end

  def default_parts("telegram", _locale), do: %{"text" => telegram_default()}

  def default_parts(channel, locale), do: spec_defaults(shown_spec(channel), locale)

  defp spec_defaults({module, %{parts: parts}}, locale),
    do: module |> Channels.message_defaults(locale) |> Map.take(parts)

  defp spec_defaults(nil, _locale), do: %{}

  @doc "A hash of the default a wording is written against."
  @spec default_hash(String.t(), String.t() | nil) :: String.t()
  def default_hash(channel, locale) do
    # The channel's spec is resolved once for the whole hash.
    spec = shown_spec(channel)

    parts =
      if is_map_key(@parts, channel),
        do: default_parts(channel, locale),
        else: spec_defaults(spec, locale)

    parts
    |> with_labels(spec, locale)
    |> Enum.sort()
    |> :erlang.term_to_binary()
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
    |> binary_part(0, 16)
  end

  # The labels the default puts in ("Open", "Change") are translated, so
  # a changed translation is a changed default too (codex, 2026-11-20). A
  # channel that gives its own defaults carries its own translations.
  #
  # Which of the two a module's channel gets follows whether its spec can be
  # read now: while its module is disabled or `message_spec/0` fails, the
  # labels are added and the hash differs, so a wording saved against the
  # channel's own defaults shows "the default changed" once the spec is back.
  defp with_labels(parts, spec, locale) do
    if spec do
      parts
    else
      labels = RecipientLocale.in_locale(locale, fn -> [gettext("Open"), gettext("Change")] end)
      Map.put(parts, "labels", labels)
    end
  end

  # ── Reading ───────────────────────────────────────────────────────────

  @doc """
  The saved parts that apply to a message of `type_key` on `channel` for a
  reader in `locale`, part by part (see "How a message is chosen"). `%{}`
  when nothing was changed. Never raises: a read that fails is no edit.
  """
  @spec for_message(String.t() | nil, String.t(), String.t() | nil, keyword()) :: map()
  def for_message(type_key, channel, locale, opts \\ []) do
    own = key(type_key, channel, locale)

    keys =
      for type <- type_chain(type_key),
          loc <- locale_chain(locale),
          k = key(type, channel, loc),
          opts[:inherited_only] != true or k != own,
          uniq: true,
          do: k

    entries = Settings.get_json_settings_cached(keys)

    Enum.reduce(parts(channel), %{}, fn part, acc ->
      case Enum.find_value(keys, &part_of(entries[&1], part)) do
        nil -> acc
        value -> Map.put(acc, part, value)
      end
    end)
  rescue
    _ -> %{}
  catch
    :exit, _ -> %{}
  end

  defp part_of(%{} = entry, part) do
    value = entry[part]
    if is_binary(value) and String.trim(value) != "", do: value
  end

  defp part_of(_, _), do: nil

  # A sub-type's own wording, its base type's, then everyone's.
  defp type_chain(type_key) when is_binary(type_key) and type_key != "" do
    [type_key, Types.parent_type_key(type_key), @all] |> Enum.reject(&is_nil/1) |> Enum.uniq()
  end

  defp type_chain(_type_key), do: [@all]

  # `pt_BR` and `pt-BR` are one language (codex, 2026-11-20).
  defp locale_chain(locale) when is_binary(locale) and locale != "" do
    dashed = normalize_locale(locale)
    base = dashed |> String.split("-", parts: 2) |> hd()
    Enum.uniq([dashed, base])
  end

  defp locale_chain(_locale), do: []

  @doc "The one saved entry for exactly this type, channel and language, or nil."
  @spec entry(String.t(), String.t(), String.t()) :: map() | nil
  def entry(type_key, channel, locale) do
    case Settings.get_json_setting(key(type_key, channel, locale)) do
      %{} = entry -> entry
      _ -> nil
    end
  rescue
    _ -> nil
  end

  @doc """
  Which languages of a type and channel have saved wording: the editor's
  "edited: en; default: ru, et".
  """
  @spec edited_locales(String.t(), String.t()) :: [String.t()]
  def edited_locales(type_key, channel) do
    prefix = "#{@prefix}#{type_key}:#{channel}:"

    prefix
    |> Settings.get_json_settings_by_prefix()
    |> Enum.map(fn {key, _value} -> String.replace_prefix(key, prefix, "") end)
    |> Enum.sort()
  rescue
    _ -> []
  end

  # ── Writing ───────────────────────────────────────────────────────────

  @doc """
  Saves the wording of a type's message on a channel in one language.

  `parts` holds the channel's parts (`parts/1`); a blank one falls back
  again. Options: `:actor_uuid` (recorded in the settings history),
  `:version` (the copy the editor started from; a newer saved one refuses
  the save with `{:error, :stale}`).

  Errors: `:not_allowed`, `:unknown_type`, `:unknown_channel`,
  `:bad_locale`, `:stale`, `{:too_long, part}`, `{:unknown_variables,
  [name]}`, `:raw_html`, `:empty`.
  """
  @spec save(Scope.t() | nil, String.t(), String.t(), String.t(), map(), keyword()) ::
          {:ok, map()} | {:error, term()}
  def save(scope, type_key, channel, locale, parts, opts \\ []) when is_map(parts) do
    with :ok <- allowed(scope),
         :ok <- known_type(type_key),
         :ok <- known_channel(channel),
         :ok <- good_locale(locale),
         {:ok, clean} <- clean_parts(channel, parts) do
      actor = Keyword.get(opts, :actor_uuid) || scope_user_uuid(scope)
      key = key(type_key, channel, locale)

      value =
        Map.merge(clean, %{
          "version" => new_version(),
          "default_hash" => default_hash(channel, locale),
          "updated_by" => actor
        })

      result =
        locked(key, opts[:version], fn before ->
          attrs = %{key: key, value: nil, value_json: value, module: "notifications"}
          changeset = Setting.changeset(before || %Setting{}, attrs)

          with {:ok, setting} <- RepoHelper.repo().insert_or_update(changeset, log: false),
               {:ok, history} <-
                 History.record(before, setting, actor_uuid: actor, source: "settings") do
            {:ok, {setting, history}}
          end
        end)

      with {:ok, pair} <- result do
        Queries.announce_committed([pair])
        log("notifications.message_saved", actor, type_key, channel, locale)
        {:ok, value}
      end
    end
  end

  # Runs `fun` with the entry as it is under the row's lock, after checking
  # `version` against it (nil: no check). `{:error, :stale}` otherwise.
  defp locked(key, version, fun) do
    RepoHelper.repo().transaction(fn ->
      # A first save has no row to lock: the key's advisory lock serialises
      # it too (codex, 2026-11-20).
      RepoHelper.repo().query!("SELECT pg_advisory_xact_lock(hashtext($1))", ["pkmsg:" <> key])

      current = History.lock_current(key)

      with :ok <- fresh(current && current.value_json, version),
           {:ok, result} <- fun.(current) do
        result
      else
        {:error, reason} -> RepoHelper.repo().rollback(reason)
      end
    end)
  end

  # A version is a token, never reused: a reset and a new save must not
  # hand out the number an open editor still holds (codex, 2026-11-20).
  defp new_version, do: :crypto.strong_rand_bytes(16) |> :binary.decode_unsigned()

  @doc """
  Removes the saved wording: the message falls back again. Same rights as
  `save/6`; `:version` refuses a reset from an older copy, as a save.
  """
  @spec reset(Scope.t() | nil, String.t(), String.t(), String.t(), keyword()) ::
          :ok | {:error, term()}
  def reset(scope, type_key, channel, locale, opts \\ []) do
    with :ok <- allowed(scope),
         :ok <- known_type(type_key),
         :ok <- known_channel(channel),
         :ok <- good_locale(locale) do
      key = key(type_key, channel, locale)

      result =
        locked(key, opts[:version], fn
          nil -> {:ok, :none}
          setting -> RepoHelper.repo().delete(setting, log: false)
        end)

      case result do
        {:ok, %Setting{}} ->
          Settings.announce_deleted(key)
          log("notifications.message_reset", scope_user_uuid(scope), type_key, channel, locale)
          :ok

        {:ok, :none} ->
          :ok

        {:error, _} = error ->
          error
      end
    end
  end

  @doc "Whether the scope may change notification wording: `settings.messages`, or the Owner."
  @spec may_edit?(Scope.t() | nil) :: boolean()
  def may_edit?(%Scope{} = scope),
    do: Scope.owner?(scope) or Scope.can?(scope, "settings.messages")

  def may_edit?(_scope), do: false

  defp allowed(scope), do: if(may_edit?(scope), do: :ok, else: {:error, :not_allowed})

  defp known_type(@all), do: :ok

  defp known_type(type_key) when is_binary(type_key) do
    if type_key in Types.all_pref_keys(), do: :ok, else: {:error, :unknown_type}
  end

  defp known_type(_), do: {:error, :unknown_type}

  defp known_channel(channel) do
    if is_map_key(@parts, channel) or shown_spec(channel) != nil,
      do: :ok,
      else: {:error, :unknown_channel}
  end

  defp good_locale(locale) when is_binary(locale) do
    if Regex.match?(~r/\A[a-z]{2,3}(?:[-_][A-Za-z0-9]{2,8})*\z/, locale),
      do: :ok,
      else: {:error, :bad_locale}
  end

  defp good_locale(_), do: {:error, :bad_locale}

  defp fresh(_current, nil), do: :ok

  defp fresh(current, version) do
    held = (current || %{})["version"] || 0
    if to_int(version) == held, do: :ok, else: {:error, :stale}
  end

  defp to_int(v) when is_integer(v), do: v

  defp to_int(v) when is_binary(v) do
    case Integer.parse(v) do
      {n, ""} -> n
      _ -> -1
    end
  end

  defp to_int(_), do: -1

  defp clean_parts(channel, parts) do
    # One resolution of the channel for the whole check: its parts, limits and
    # variables always belong together.
    %{parts: part_names, variables: known, limits: limits} = snapshot(channel)

    cleaned =
      for part <- part_names, into: %{} do
        {part, clean_value(part, parts[part] || parts[existing_atom(part)])}
      end

    cond do
      Enum.all?(cleaned, fn {_k, v} -> v == "" end) ->
        {:error, :empty}

      (too_long = Enum.find(cleaned, &too_long?(limits, &1))) != nil ->
        {:error, {:too_long, elem(too_long, 0)}}

      Enum.any?(cleaned, fn {_k, v} -> String.contains?(v, "{{{") end) ->
        {:error, :raw_html}

      (unknown = unknown_in(known, cleaned)) != [] ->
        {:error, {:unknown_variables, unknown}}

      true ->
        {:ok, cleaned}
    end
  end

  defp clean_value("subject", value) when is_binary(value),
    do: value |> String.replace(~r/\s*[\r\n]+\s*/u, " ") |> String.trim()

  defp clean_value(_part, value) when is_binary(value),
    do: value |> String.replace("\r\n", "\n") |> String.trim()

  defp clean_value(_part, _value), do: ""

  # A part with no limit is refused: the check fails closed.
  defp too_long?(limits, {part, value}) do
    limit = limits[part]
    is_nil(limit) or String.length(value) > limit
  end

  defp snapshot(channel) when is_map_key(@parts, channel),
    do: %{parts: @parts[channel], variables: @variables[channel], limits: @limits[channel]}

  defp snapshot(channel) do
    case shown_spec(channel) do
      {_module, spec} -> spec
      nil -> %{parts: [], variables: [], limits: %{}}
    end
  end

  # A part's atom key, when the atom exists: a part name from a channel's spec
  # is not made into an atom.
  defp existing_atom(part) do
    String.to_existing_atom(part)
  rescue
    ArgumentError -> nil
  end

  @doc "The `{{names}}` a text uses that the channel does not offer."
  @spec unknown_variables(String.t(), map() | String.t()) :: [String.t()]
  def unknown_variables(channel, text) when is_binary(text),
    do: unknown_variables(channel, %{"x" => text})

  def unknown_variables(channel, parts) when is_map(parts),
    do: unknown_in(variables(channel), parts)

  defp unknown_in(known, parts) do
    parts
    |> Map.values()
    |> Enum.flat_map(&Regex.scan(~r/\{\{\s*([^{}\s]+)\s*\}\}/, &1, capture: :all_but_first))
    |> List.flatten()
    |> Enum.uniq()
    |> Enum.reject(&(&1 in known))
  end

  # ── Helpers ───────────────────────────────────────────────────────────

  defp key(type_key, channel, locale),
    do: "#{@prefix}#{type_key}:#{channel}:#{normalize_locale(locale)}"

  defp normalize_locale(locale) when is_binary(locale), do: String.replace(locale, "_", "-")
  defp normalize_locale(_), do: ""

  defp scope_user_uuid(%Scope{} = scope), do: Scope.user_uuid(scope)
  defp scope_user_uuid(_), do: nil

  defp log(action, actor, type_key, channel, locale) do
    Activity.log(%{
      action: action,
      module: "notifications",
      mode: "manual",
      actor_uuid: actor,
      resource_type: "notification_message",
      metadata: %{"type" => type_key, "channel" => channel, "locale" => locale}
    })
  rescue
    _ -> :ok
  end
end
