defmodule PhoenixKit.ConsoleAgent.Items do
  @moduledoc """
  What a site shares with a console beyond the heartbeat: **items**, declared by core and by
  modules, each switched on per link by a site admin. Everything is off by default.

  ## Declaring

  Core declares its own (`PhoenixKit.ConsoleAgent.CoreItems`); a module declares its own
  with an optional `console_items/0` function in its `PhoenixKit.Module` (found with
  `function_exported?/3`, so a module can define it and still support older cores), returning
  maps:

      %{
        key: "web_analytics.visitors",    # "<module key>.<name>", unique
        kind: :stat,                      # see below
        title: "Visitors today",
        description: "Unique visitors since midnight",   # optional
        every: :check_in,                 # :check_in | :hourly | :daily
        sensitivity: :ops,                # :ops (operations) | :business
        personal_data: false,             # true warns on the switch
        collect: {MyModule.Console, :visitors},
        unit: "visitors", measure: :gauge, # :stat only; measure :gauge | :counter
        priority: :normal                 # :high | :normal | :low (see "Limits")
      }

  The console renders **kinds**, never module code, so a custom module needs no change on
  any console. Kinds and what `collect` returns:

    * `:stat` — a number, or `%{value: n, attention: a}`
    * `:status` — `{state, text}` or `%{state: s, text: t}`, state `:ok | :warning | :error`
    * `:key_values` — a list of `{label, value}` (or a map)
    * `:series` — `%{points: [{unix_or_date, number}], window: "7d"}`; the console replaces
      the whole window each time
    * `:table` — `%{columns: ["Page", "Views"], rows: [["/", 12], …]}`, at most 50 rows
    * `:report` — not collected at all: a report the console asks for while someone looks at
      it (over the live socket), with parameters such as a period. It declares
      `query: {Mod, :fun}` (called with the console's params map, answering a JSON-able
      map) instead of `collect`, and a `renderer: "module.name"` the console draws it with
      (`answer/3`). A console without that renderer says so; the answer is the site's to
      give or refuse like any item: off until switched on.

  Any item may add `attention: :ok | :warning | :error`; a collector that fails or takes
  longer than its time sends `attention: error` for that item, never failing the check-in.
  The time is 3 s, or the item's `timeout:` in milliseconds (at most 15 s) for a collector
  known to be slow (best on an `hourly` or `daily` item). An `hourly` or `daily` item is
  also sent on the first check-in after the site starts, since a restart is usually a
  deploy, when versions and migrations change.

  ## The host application's items

  The application PhoenixKit runs in declares its own items the same way, in a module of
  its own named in its config:

      config :phoenix_kit, console_items: MyApp.ConsoleItems

  `MyApp.ConsoleItems.console_items/0` returns item maps whose keys start with `"app."`
  (at most 120 bytes). They get the source `"app"`, which a console shows on a tab of its
  own ("Custom"), and are off until a site admin switches them on, like every item. No
  module may have the key `"app"` (such a module declares nothing). A host item can't be a
  `:report`, and a key without the prefix, or declared twice, is dropped with a warning.

  The callback runs on every check-in, so it returns static data (no database or network
  calls); the collectors run with their time limits and should read local state. If it
  raises, or the module can't be loaded, that check-in carries **the heartbeat alone**: no
  manifest, no values and no tombstones, because declaring a partial set would tell the
  console to delete what is missing. `host_status/0` says so, and so does the settings page.

  ## Alerts (`notify`)

  An item may add `notify: :error` (or `true`) or `notify: :warning`: a console that sends
  alerts (its replies carry the capability `"alerts"`) tells its people when the item's
  attention reaches that level, and again when it is back to `ok`. Only on an item read
  `every: :check_in` that carries no personal data; anything else is dropped with a
  warning. It goes into the manifest only when set, so a site's manifest hash doesn't
  change on upgrade. A host application titles such an item for what an alert means
  ("Shelly sign-in"): the title is the only text of the site's that the notification holds.

  ## On the wire

  A check-in carries `items` (only the enabled ones that are due), `manifest_hash`, and the
  full `manifest` (key, kind, title, unit, sensitivity, personal data, source) whenever the
  console hasn't acknowledged that hash yet. An item switched off is sent once as a
  tombstone (`%{"tombstone" => true}`): the console drops its data.

  Turning items on or off never needs the console: the site decides.

  ## Limits

  A console stores at most so much from one check-in, and says how much in every
  acknowledged reply (`"limits"`: `items`, `body`, `item`, `manifest`); the site keeps the
  last limits it was told (`settings["limits"]`, defaults 100 items, 256 KB and 200
  manifest entries, what a console that sends no limits stores) and sends no
  more than that. When more is due than fits, values go in this order: those the console
  deferred last time (so nothing starves), then core's own items, then by `priority`
  (`:high`, `:normal`, `:low`), then by key. The body stays 4 KB under the console's limit
  for the heartbeat and envelope. Whatever doesn't fit stays due and goes first next time;
  so does every key the console lists as `"deferred"` in its reply (it didn't store them),
  which is why only the keys it acknowledged are marked sent. At most 200 tombstones go in
  one check-in; the rest follow in the next ones.
  """

  alias PhoenixKit.ConsoleAgent
  alias PhoenixKit.ConsoleAgent.{CoreItems, Crypto, Link}
  alias PhoenixKit.ModuleRegistry
  alias PhoenixKit.Utils.Json

  require Logger

  @kinds [:stat, :status, :key_values, :series, :table, :report]
  @every %{check_in: 0, hourly: 3_600, daily: 86_400}
  @timeout 3_000
  @max_timeout 15_000
  @max_rows 50
  @max_points 400
  @report_timeout 15_000
  @max_answer_bytes 200 * 1024
  # A console refuses a manifest longer than this (PhoenixKitConsole answers 422
  # `manifest_too_large` and every check-in fails until the selection shrinks).
  @max_enabled 200
  # Until a console says otherwise: what a 0.1.0 console (which sends no limits) stores.
  @default_limits %{"items" => 100, "body" => 256 * 1024, "manifest" => 200}
  @body_margin 4 * 1024
  @max_tombstones 200
  @priorities %{high: 0, normal: 1, low: 2}

  @type item :: %{
          optional(:query) => {module(), atom()},
          optional(:renderer) => String.t() | nil,
          key: String.t(),
          kind: atom(),
          title: String.t(),
          description: String.t() | nil,
          every: atom(),
          sensitivity: :ops | :business,
          personal_data: boolean(),
          collect: {module(), atom()} | nil,
          timeout: pos_integer(),
          unit: String.t() | nil,
          measure: atom() | nil,
          priority: :high | :normal | :low,
          notify: :error | :warning | nil,
          source: String.t()
        }

  # The source of the host application's own items (`config :phoenix_kit, console_items:`).
  # No module may use it as its key: a console shows each source as one tab.
  @host_source "app"

  @doc "The kinds a site may declare."
  @spec kinds() :: [atom()]
  def kinds, do: @kinds

  @doc "The source of the host application's items: `\"app\"`."
  @spec host_source() :: String.t()
  def host_source, do: @host_source

  @doc "Every item this site can share: core's, then the host application's, then each enabled module's."
  @spec declared() :: [item()]
  def declared do
    {items, _status} = declare()
    items
  end

  @doc false
  # `{items, :ok | :failed}`. `:failed` when the host application's callback raised or
  # can't be loaded, or declaring failed as a whole: the items are then not the whole set,
  # and a check-in built from them would tombstone what is missing (and the console delete
  # its data). `add_to_body/3` sends the heartbeat alone instead.
  def declare do
    core = CoreItems.items() |> Enum.flat_map(&normalize(&1, "core"))
    {host, status} = host_items()

    modules =
      ModuleRegistry.enabled_modules()
      |> Enum.flat_map(&module_items/1)

    {Enum.uniq_by(core ++ host ++ modules, & &1.key), status}
  rescue
    e ->
      Logger.warning("ConsoleAgent.Items: declaring failed: #{inspect(e.__struct__)}")
      {[], :failed}
  end

  # The host application's items: `config :phoenix_kit, console_items: MyApp.ConsoleItems`,
  # a module with `console_items/0` returning item maps whose keys start with `"app."`.
  # Isolated: a callback that raises or answers anything but a list (`nil`, `{:error, _}`),
  # or a module that can't be loaded, is `:failed` (and noted for the settings page), never
  # an empty list: an empty list would withdraw every item it declared before.
  defp host_items do
    case Application.get_env(:phoenix_kit, :console_items) do
      none when none in [nil, false] ->
        note_host(:ok)
        {[], :ok}

      mod when is_atom(mod) ->
        if Code.ensure_loaded?(mod) and function_exported?(mod, :console_items, 0),
          do: host_list(mod.console_items()),
          else: host_failed(:not_loaded)

      _other ->
        host_failed(:invalid_config)
    end
  rescue
    e -> host_failed({:raised, e.__struct__})
  catch
    kind, _ -> host_failed({:raised, kind})
  end

  defp host_list(items) when is_list(items) do
    note_host(:ok)
    {items |> Enum.flat_map(&host_item/1) |> drop_duplicates(), :ok}
  end

  defp host_list(_other), do: host_failed(:not_a_list)

  defp host_failed(reason) do
    Logger.warning(
      "ConsoleAgent.Items: the host application's console_items failed (#{describe_failure(reason)}); check-ins send only the heartbeat until it works"
    )

    note_host({:error, reason})
    {[], :failed}
  end

  defp describe_failure(:not_loaded), do: "the module can't be loaded or has no console_items/0"
  defp describe_failure(:invalid_config), do: "config :phoenix_kit, console_items is not a module"
  defp describe_failure(:not_a_list), do: "console_items/0 didn't return a list"
  defp describe_failure({:raised, what}), do: "it raised #{inspect(what)}"

  defp host_item(%{kind: :report} = item) do
    Logger.warning(
      "ConsoleAgent.Items: the host application declares a report (#{inspect(Map.get(item, :key))}); only cards are shared from the host"
    )

    []
  end

  defp host_item(item) do
    item
    |> normalize(@host_source)
    |> Enum.filter(fn %{key: key} ->
      ok? = host_key?(key)

      unless ok?,
        do:
          Logger.warning(
            "ConsoleAgent.Items: the host application's item #{inspect(key)} needs a key \"app.<name>\" of at most 120 bytes"
          )

      ok?
    end)
  end

  defp host_key?("app." <> name = key), do: name != "" and byte_size(key) <= 120
  defp host_key?(_key), do: false

  defp drop_duplicates(items) do
    {kept, _seen} =
      Enum.reduce(items, {[], MapSet.new()}, fn item, {kept, seen} ->
        if MapSet.member?(seen, item.key) do
          Logger.warning("ConsoleAgent.Items: the host application declares #{item.key} twice")
          {kept, seen}
        else
          {[item | kept], MapSet.put(seen, item.key)}
        end
      end)

    Enum.reverse(kept)
  end

  # Kept for the settings page; written only when it changes (a persistent term write is
  # expensive, a check-in runs every minute).
  defp note_host(status) do
    if :persistent_term.get({__MODULE__, :host_status}, :ok) != status,
      do: :persistent_term.put({__MODULE__, :host_status}, status)
  end

  @doc """
  How the host application's items fared the last time they were declared on this node:
  `:ok`, or `{:error, reason}` (`:not_loaded`, `:invalid_config`, `{:raised, what}`). While
  it fails, check-ins carry the heartbeat alone.
  """
  @spec host_status() :: :ok | {:error, term()}
  def host_status, do: :persistent_term.get({__MODULE__, :host_status}, :ok)

  # One module's items; a module that raises, or has no usable key, declares nothing (the
  # others and core are unaffected). The key "app" is the host application's.
  defp module_items(mod) do
    with true <- function_exported?(mod, :console_items, 0),
         source when is_binary(source) and source != "" <- safe_key(mod),
         true <- reserved_ok?(mod, source) do
      mod.console_items()
      |> List.wrap()
      |> Enum.flat_map(&normalize(&1, source))
      |> Enum.filter(&String.starts_with?(&1.key, source <> "."))
    else
      _ -> []
    end
  rescue
    e ->
      Logger.warning(
        "ConsoleAgent.Items: #{inspect(mod)} failed declaring its items: #{inspect(e.__struct__)}"
      )

      []
  end

  defp reserved_ok?(mod, @host_source) do
    Logger.warning(
      "ConsoleAgent.Items: #{inspect(mod)} has the module key \"app\", which is the host application's; its items are not declared"
    )

    false
  end

  defp reserved_ok?(_mod, _source), do: true

  defp safe_key(mod) do
    mod.module_key()
  rescue
    _ -> "unknown"
  end

  @doc false
  # The texts end up in the manifest, which goes out as JSON with the heartbeat: a key or
  # title that isn't UTF-8, or a description that isn't text at all, would fail the whole
  # check-in for as long as the item is on. Such a key is not declared; such a title is
  # repaired; anything else that isn't text is left out.
  def normalize(%{key: key, title: title} = item, source)
      when is_binary(key) and is_binary(title) do
    if String.valid?(key),
      do: do_normalize(%{item | title: String.replace_invalid(title)}, source),
      else: do_normalize(%{key: key}, source)
  end

  def normalize(other, source), do: do_normalize(other, source)

  defp declared_text(value) when is_binary(value), do: String.replace_invalid(value)
  defp declared_text(_value), do: nil

  defp do_normalize(%{key: key, kind: :report, title: title, query: {m, f}} = item, source)
       when is_binary(key) and is_binary(title) and is_atom(m) and is_atom(f) do
    if Map.get(item, :notify) not in [nil, false],
      do: Logger.warning("ConsoleAgent.Items: #{key} is a report; notify is ignored")

    [
      %{
        key: key,
        kind: :report,
        title: title,
        description: declared_text(Map.get(item, :description)),
        every: :check_in,
        sensitivity: if(Map.get(item, :sensitivity) == :business, do: :business, else: :ops),
        personal_data: Map.get(item, :personal_data) == true,
        collect: nil,
        query: {m, f},
        renderer: declared_text(Map.get(item, :renderer)),
        unit: nil,
        measure: :gauge,
        priority: priority(item, source),
        timeout: report_timeout(Map.get(item, :timeout)),
        notify: nil,
        source: source
      }
    ]
  end

  defp do_normalize(%{key: key, kind: kind, title: title, collect: {m, f}} = item, source)
       when is_binary(key) and kind in @kinds and kind != :report and is_binary(title) and
              is_atom(m) and
              is_atom(f) do
    every = if Map.get(item, :every) in Map.keys(@every), do: item.every, else: :check_in
    personal? = Map.get(item, :personal_data) == true

    [
      %{
        key: key,
        kind: kind,
        title: title,
        description: declared_text(Map.get(item, :description)),
        every: every,
        sensitivity: if(Map.get(item, :sensitivity) == :business, do: :business, else: :ops),
        personal_data: personal?,
        collect: {m, f},
        unit: declared_text(Map.get(item, :unit)),
        measure: if(Map.get(item, :measure) == :counter, do: :counter, else: :gauge),
        priority: priority(item, source),
        timeout: timeout(Map.get(item, :timeout)),
        notify: notify(Map.get(item, :notify), key, every, personal?),
        source: source
      }
    ]
  end

  defp do_normalize(other, source) do
    key = if is_map(other), do: Map.get(other, :key)

    Logger.warning(
      "ConsoleAgent.Items: #{source} declares an item that isn't valid: #{inspect(key)}"
    )

    []
  end

  # `notify:` asks the console to alert its people when the item's attention reaches that
  # level (`true` is `:error`). Only on an item read at every check-in (an hourly one would
  # take hours to confirm) that carries no personal data (a notification must never).
  defp notify(value, _key, _every, _personal?) when value in [nil, false], do: nil

  defp notify(value, key, every, personal?) when value in [true, :error, :warning] do
    cond do
      every != :check_in ->
        Logger.warning("ConsoleAgent.Items: #{key} notifies only with every: :check_in")
        nil

      personal? ->
        Logger.warning("ConsoleAgent.Items: #{key} carries personal data; notify is ignored")
        nil

      value == true ->
        :error

      true ->
        value
    end
  end

  defp notify(value, key, _every, _personal?) do
    Logger.warning(
      "ConsoleAgent.Items: #{key} has notify: #{inspect(value)}; use :error or :warning"
    )

    nil
  end

  # Core's own items (status, versions, errors) always go first; a module's say how much
  # they matter.
  defp priority(_item, "core"), do: :high

  defp priority(item, _source) do
    if Map.get(item, :priority) in Map.keys(@priorities), do: item.priority, else: :normal
  end

  @doc "The keys switched on for `link`."
  @spec enabled_keys(Link.t()) :: [String.t()]
  def enabled_keys(%Link{settings: settings}) do
    for {key, true} <- Map.get(settings || %{}, "items", %{}), do: key
  end

  @doc "How many items can be on for one link: the longest manifest a console accepts."
  @spec max_enabled() :: pos_integer()
  def max_enabled, do: @max_enabled

  @doc "Whether `key` is switched on for `link`."
  @spec enabled?(Link.t(), String.t()) :: boolean()
  def enabled?(%Link{} = link, key), do: key in enabled_keys(link)

  @doc """
  Switches an item on or off for a link. Only declared keys can be switched on; switching
  off works for any key (a module that went away).

  Switching off queues a tombstone (`settings["off"]`) that stays until a check-in carrying
  it is acknowledged, so a lost reply doesn't lose it. Switching on forgets when the item was
  last sent, so the next check-in sends it whatever its `every`.

  At most #{@max_enabled} items can be on at once (`{:error, :too_many_items}`): a console
  refuses a longer manifest, so the site would stop checking in.
  """
  @spec set_enabled(Link.t(), String.t(), boolean()) :: {:ok, Link.t()} | {:error, term()}
  def set_enabled(%Link{uuid: uuid}, key, on?) when is_binary(key) and is_boolean(on?) do
    if on? and key not in Enum.map(declared(), & &1.key) do
      {:error, :unknown_item}
    else
      update_settings(uuid, fn settings ->
        items = Map.get(settings, "items", %{})
        off = Map.get(settings, "off", [])

        if on? do
          # Counted under the row lock, so two toggles at once can't pass the limit together.
          room!(items, key)

          settings
          |> Map.put("items", Map.put(items, key, true))
          |> Map.put("off", List.delete(off, key))
          |> Map.update("sent", %{}, &Map.delete(&1, key))
        else
          settings
          |> Map.put("items", Map.delete(items, key))
          |> Map.put("off", Enum.uniq([key | off]))
        end
      end)
    end
  end

  defp room!(items, key) do
    if items[key] != true and Enum.count(items, &match?({_, true}, &1)) >= @max_enabled,
      do: ConsoleAgent.repo().rollback(:too_many_items)
  end

  # Read-modify-write of the settings map under a row lock, so two toggles at once don't
  # lose one another and a check-in's bookkeeping doesn't undo a toggle.
  @doc false
  def update_settings(uuid, fun) do
    repo = ConsoleAgent.repo()

    repo.transaction(fn ->
      import Ecto.Query

      link =
        repo.one(from(l in Link, where: l.uuid == ^uuid, lock: "FOR UPDATE")) ||
          repo.rollback(:gone)

      settings = fun.(link.settings || %{})

      case link |> Ecto.Changeset.change(settings: settings) |> repo.update() do
        {:ok, link} -> link
        {:error, reason} -> repo.rollback(reason)
      end
    end)
  end

  @doc """
  The `items` map a check-in of `link` carries: enabled items that are due, collected
  concurrently, plus a tombstone for each item sent before and switched off since (at most
  #{@max_tombstones}). Values deferred last time are due whatever their `every`.
  `force: true` collects every enabled item (the preview). The result is not yet cut to
  the console's limits: `add_to_body/3` does that.
  """
  @spec collect_for(Link.t(), keyword()) :: map()
  def collect_for(%Link{} = link, opts \\ []) do
    declared = Map.new(Keyword.get(opts, :declared) || declared(), &{&1.key, &1})
    enabled = enabled_keys(link)
    settings = link.settings || %{}
    sent = Map.get(settings, "sent", %{})
    deferred = MapSet.new(Map.get(settings, "deferred", []))
    now = System.system_time(:second)
    force? = Keyword.get(opts, :force, false)

    due =
      for key <- enabled,
          item = declared[key],
          item != nil,
          item.kind != :report,
          force? or MapSet.member?(deferred, key) or due?(item, sent[key], now),
          do: item

    collected = due |> collect_all() |> Map.new()

    off = Map.get(settings, "off", [])

    # Off, or no longer declared (its module was switched off or removed): the console
    # deletes what it holds. A switch left on resumes if the module comes back.
    tombstones =
      for key <- Enum.uniq(Map.keys(sent) ++ off),
          key not in enabled or not Map.has_key?(declared, key) do
        {key, %{"tombstone" => true}}
      end
      |> Enum.sort()
      |> Enum.take(@max_tombstones)
      |> Map.new()

    Map.merge(tombstones, collected)
  end

  @doc """
  Cuts `items` (from `collect_for/2`) to what the console stores at once: at most its
  `items` values and its `body` size less a margin (`budget`, in bytes, for the items
  alone). Returns `{kept, left}`: the items map to send and the keys left for next time.
  Tombstones always go (they are small and bounded). `whole` is the room of a check-in
  that carries no manifest (default `budget`): only a value larger than that is replaced
  by an error.
  """
  @spec fit(map(), Link.t(), non_neg_integer(), non_neg_integer() | nil, [item()] | nil) ::
          {map(), [String.t()]}
  def fit(items, %Link{} = link, budget, whole \\ nil, declared \\ nil) do
    # What an ordinary check-in has room for: this round's may be smaller (it carries the
    # manifest), and a value that only misses this round waits, it is not an error.
    whole = max(whole || budget, budget)
    {tombstones, values} = Enum.split_with(items, fn {_k, v} -> v == %{"tombstone" => true} end)
    limits = limits(link)
    declared = Map.new(declared || declared(), &{&1.key, &1})
    deferred = MapSet.new(Map.get(link.settings || %{}, "deferred", []))
    sent = Map.get(link.settings || %{}, "sent", %{})

    # Tombstones first, within the budget too (the rest go next time: they stay queued).
    {tombstones, room} =
      Enum.reduce(tombstones, {[], budget}, fn {key, value}, {kept, room} ->
        size = json_size(%{key => value}) + 1
        if size <= room, do: {[{key, value} | kept], room - size}, else: {kept, room}
      end)

    {kept, left, _room} =
      values
      # Against the whole budget, not what this round's tombstones left: a value that fits
      # an empty check-in goes next time.
      |> Enum.map(fn {key, value} -> {key, value |> encodable(key) |> sendable(key, whole)} end)
      |> Enum.sort_by(fn {key, _} -> order(key, declared[key], deferred, sent) end)
      |> Enum.reduce({[], [], {limits["items"], room}}, fn {key, value},
                                                           {kept, left, {n, room}} ->
        # The comma joining it to the others counts too.
        size = json_size(%{key => value}) + 1

        if n > 0 and size <= room,
          do: {[{key, value} | kept], left, {n - 1, room - size}},
          else: {kept, [key | left], {n, room}}
      end)

    {Map.new(tombstones ++ kept), Enum.reverse(left)}
  end

  # A value JSON can't carry (a collector's binary that isn't UTF-8) would fail the whole
  # check-in, heartbeat and all, when it is encoded: it goes as that item's error instead.
  defp encodable(value, key) do
    case Json.encode(%{key => value}) do
      {:ok, _} ->
        value

      {:error, _} ->
        %{
          "kind" => value["kind"],
          "v" => 1,
          "attention" => "error",
          "error" => "the value could not be encoded"
        }
    end
  end

  # A value larger than a whole check-in's room could never be sent: deferred every round,
  # collected again every round, and never seen. It goes as that item's error instead, so
  # the console shows why it has no value.
  defp sendable(value, key, room) do
    size = json_size(%{key => value}) + 1

    if size > room do
      %{
        "kind" => value["kind"],
        "v" => 1,
        "attention" => "error",
        "error" => "the value is too large to send (#{div(size + 1023, 1024)} KB)"
      }
    else
      value
    end
  end

  # Waiting keys first, the longest-waiting (least recently sent) of them first, so a key
  # that keeps missing the cut moves up until it gets in; then core's own items (ahead of
  # a module's `:high` ones, whose keys may sort before "core."), then priority, then key.
  @doc false
  def order(key, item, deferred, sent) do
    last = if is_integer(sent[key]), do: sent[key], else: 0

    core = if item && item.source == "core", do: 0, else: 1

    if MapSet.member?(deferred, key),
      do: {0, last, 0, 0, key},
      else: {1, 0, core, Map.get(@priorities, item && item.priority, 1), key}
  end

  defp json_size(term) do
    case Json.encode(term) do
      {:ok, json} -> byte_size(json)
      _ -> 0
    end
  end

  @doc "The limits the console last gave `link` (or the defaults)."
  @spec limits(Link.t()) :: %{String.t() => pos_integer()}
  def limits(%Link{settings: settings}) do
    given = Map.get(settings || %{}, "limits", %{})

    Map.new(@default_limits, fn {key, default} ->
      case given[key] do
        n when is_integer(n) and n > 0 -> {key, n}
        _ -> {key, default}
      end
    end)
  end

  # An item last sent before this node started is due again: a restart is usually a deploy,
  # which is when versions and migrations change.
  defp due?(%{every: every}, last, now) when is_integer(last),
    do: last < started_at() or now - last >= Map.fetch!(@every, every) - 5

  defp due?(_item, _last, _now), do: true

  @doc false
  # When this node started, in Unix seconds. Worked out once and kept: computed afresh, the
  # two clocks it reads can round a second apart, and an item sent just after start would
  # then look older than the start and be sent again.
  def started_at do
    case :persistent_term.get({__MODULE__, :started_at}, nil) do
      nil ->
        {uptime_ms, _} = :erlang.statistics(:wall_clock)
        at = System.system_time(:second) - div(uptime_ms, 1000)
        :persistent_term.put({__MODULE__, :started_at}, at)
        at

      at ->
        at
    end
  end

  defp timeout(ms) when is_integer(ms) and ms > 0, do: min(ms, @max_timeout)
  defp timeout(_), do: @timeout

  @doc false
  # Collects `items` concurrently, each given its own time from the start (`timeout`
  # overrides every item's, for tests): `[{key, encoded}]`. Reports are never collected.
  def collect_all(items, timeout \\ nil)

  def collect_all([], _timeout), do: []

  def collect_all(items, timeout) do
    started = System.monotonic_time(:millisecond)

    items
    |> Enum.reject(&(&1.kind == :report))
    # Not linked to the caller: a collector whose process is killed, or that takes a linked
    # process down with it, fails its own item and nothing else.
    |> Enum.map(fn item ->
      {item, Task.Supervisor.async_nolink(task_supervisor(), fn -> run_collector(item) end)}
    end)
    |> Enum.map(fn {item, task} ->
      limit = timeout || Map.get(item, :timeout, @timeout)
      left = max(limit - (System.monotonic_time(:millisecond) - started), 0)

      result =
        case Task.yield(task, left) || Task.shutdown(task, :brutal_kill) do
          {:ok, value} -> value
          {:exit, _} -> {:error, "crashed"}
          nil -> {:error, "timeout"}
        end

      {item.key, safe_encode(item, result)}
    end)
  end

  defp task_supervisor do
    if Process.whereis(PhoenixKit.TaskSupervisor),
      do: PhoenixKit.TaskSupervisor,
      else: start_fallback_supervisor()
  end

  # Tests and tasks that run without PhoenixKit's supervision tree.
  defp start_fallback_supervisor do
    case Task.Supervisor.start_link(name: __MODULE__.TaskSupervisor) do
      {:ok, pid} ->
        Process.unlink(pid)
        pid

      {:error, {:already_started, pid}} ->
        pid
    end
  end

  # A collector's value that its kind can't encode is that item's error, not a crash.
  defp safe_encode(item, result) do
    encode(item, result)
  rescue
    e -> encode(item, {:error, "invalid value (#{inspect(e.__struct__)})"})
  end

  # Runs in its own process: a raise becomes an error value, not a crash of the task.
  defp run_collector(%{collect: {m, f}}) do
    {:ok, apply(m, f, [])}
  rescue
    e -> {:error, "raised " <> inspect(e.__struct__)}
  catch
    kind, _ -> {:error, "#{kind}"}
  end

  @doc false
  def encode(item, {:error, reason}) do
    %{
      "kind" => Atom.to_string(item.kind),
      "v" => 1,
      "error" => String.slice(to_string(reason), 0, 120),
      "attention" => "error",
      "at" => System.system_time(:second)
    }
  end

  def encode(item, {:ok, value}) do
    case data(item.kind, value) do
      {:ok, data, attention} ->
        %{
          "kind" => Atom.to_string(item.kind),
          "v" => 1,
          "data" => data,
          "attention" => attention,
          "at" => System.system_time(:second)
        }

      :error ->
        encode(item, {:error, "invalid value"})
    end
  end

  defp data(:stat, %{value: v} = m) when is_number(v), do: {:ok, %{"value" => v}, att(m)}
  defp data(:stat, v) when is_number(v), do: {:ok, %{"value" => v}, "ok"}

  defp data(:status, {state, text}), do: data(:status, %{state: state, text: text})

  defp data(:status, %{state: state} = m) when state in [:ok, :warning, :error] do
    {:ok, %{"state" => Atom.to_string(state), "text" => text(Map.get(m, :text))},
     Atom.to_string(state)}
  end

  defp data(:key_values, %{pairs: pairs} = m), do: kv(pairs, att(m))
  defp data(:key_values, pairs) when is_list(pairs) or is_map(pairs), do: kv(pairs, "ok")

  defp data(:series, %{points: points} = m) when is_list(points) do
    points =
      points
      |> Enum.take(-@max_points)
      |> Enum.flat_map(fn
        {t, v} when is_number(v) -> [[point_time(t), v]]
        _ -> []
      end)

    {:ok,
     %{
       "points" => points,
       "window" => text(Map.get(m, :window)),
       "unit" => text(Map.get(m, :unit))
     }, att(m)}
  end

  defp data(:table, %{columns: cols, rows: rows} = m) when is_list(cols) and is_list(rows) do
    cols = Enum.map(cols, &text/1)

    rows =
      rows
      |> Enum.take(@max_rows)
      |> Enum.map(fn row -> row |> List.wrap() |> Enum.map(&cell/1) end)

    {:ok, %{"columns" => cols, "rows" => rows}, att(m)}
  end

  defp data(_kind, _value), do: :error

  defp kv(pairs, attention) do
    pairs = pairs |> Enum.take(@max_rows) |> Enum.map(fn {k, v} -> [text(k), cell(v)] end)
    {:ok, %{"pairs" => pairs}, attention}
  rescue
    _ -> :error
  end

  defp att(%{attention: a}) when a in [:ok, :warning, :error], do: Atom.to_string(a)
  defp att(_), do: "ok"

  defp point_time(%Date{} = d), do: Date.to_iso8601(d)
  defp point_time(%DateTime{} = d), do: DateTime.to_unix(d)
  defp point_time(t) when is_integer(t), do: t
  defp point_time(t) when is_binary(t), do: text(t)
  defp point_time(t), do: inspect(t)

  defp cell(v) when is_number(v) or is_boolean(v) or is_nil(v), do: v
  defp cell(v), do: text(v)

  defp text(nil), do: nil
  defp text(v) when is_binary(v), do: v |> String.replace_invalid() |> String.slice(0, 300)
  defp text(v) when is_atom(v), do: Atom.to_string(v)
  defp text(v), do: v |> to_string() |> String.slice(0, 300)

  @doc """
  Answers the console's question to the `:report` item `key` with `params`: `{:ok, map}`,
  or `{:error, reason}` when the item isn't a report switched on for `link` (`:not_shared`),
  its query fails or takes longer than 15 s (`:failed`, `:timeout`), or the answer isn't
  JSON or is larger than 200 KB (`:too_large`, `:invalid`). Params are the console's: a
  query must treat them as untrusted input.
  """
  @spec answer(Link.t(), String.t(), map(), [map()] | nil) :: {:ok, map()} | {:error, atom()}
  def answer(link, key, params, items \\ nil)

  def answer(%Link{} = link, key, params, items) when is_binary(key) and is_map(params) do
    with true <- key in enabled_keys(link),
         %{kind: :report, query: {m, f}} = item <-
           Enum.find(items || declared(), &(&1.key == key)) do
      task = Task.Supervisor.async_nolink(task_supervisor(), fn -> safe_query(m, f, params) end)

      case Task.yield(task, item.timeout) || Task.shutdown(task, :brutal_kill) do
        {:ok, {:ok, %{} = data}} -> check_size(data)
        {:ok, _} -> {:error, :failed}
        {:exit, _} -> {:error, :failed}
        nil -> {:error, :timeout}
      end
    else
      _ -> {:error, :not_shared}
    end
  end

  def answer(_link, _key, _params, _items), do: {:error, :not_shared}

  defp report_timeout(ms) when is_integer(ms) and ms > 0, do: min(ms, @report_timeout)
  defp report_timeout(_ms), do: @report_timeout

  defp safe_query(m, f, params) do
    case apply(m, f, [params]) do
      %{} = data -> {:ok, data}
      {:ok, %{} = data} -> {:ok, data}
      _ -> :error
    end
  rescue
    e ->
      Logger.warning(
        "ConsoleAgent.Items: report #{inspect(m)}.#{f} failed: #{inspect(e.__struct__)}"
      )

      :error
  catch
    _, _ -> :error
  end

  defp check_size(data) do
    case Json.encode(data) do
      {:ok, json} when byte_size(json) <= @max_answer_bytes -> {:ok, data}
      {:ok, _} -> {:error, :too_large}
      _ -> {:error, :invalid}
    end
  end

  @doc "The manifest of the items enabled on `link`: what a console needs to render them."
  @spec manifest(Link.t(), [item()] | nil) :: [map()]
  def manifest(%Link{} = link, declared \\ nil) do
    enabled = enabled_keys(link)

    (declared || declared())
    |> Enum.filter(&(&1.key in enabled))
    |> Enum.map(fn item ->
      %{
        "key" => item.key,
        "kind" => Atom.to_string(item.kind),
        "title" => cap(item.title),
        "description" => cap(item.description),
        "unit" => item.unit,
        "measure" => Atom.to_string(item.measure),
        "every" => Atom.to_string(item.every),
        "sensitivity" => Atom.to_string(item.sensitivity),
        "personal_data" => item.personal_data,
        "priority" => Atom.to_string(item.priority),
        "source" => item.source
      }
      |> then(fn m -> if item[:renderer], do: Map.put(m, "renderer", item.renderer), else: m end)
      # Only when set: a new field on every entry would change every site's manifest hash.
      |> then(fn m ->
        if item[:notify], do: Map.put(m, "notify", Atom.to_string(item.notify)), else: m
      end)
    end)
    |> Enum.sort_by(& &1["key"])
  end

  # A console keeps 300 characters of each; sending more only uses up the body.
  defp cap(text) when is_binary(text), do: String.slice(text, 0, 300)
  defp cap(text), do: text

  @doc "The hash of a manifest (stable: keys sorted)."
  @spec manifest_hash([map()]) :: String.t()
  def manifest_hash(manifest) do
    manifest
    |> Enum.map(fn m -> m |> Enum.sort() end)
    |> :erlang.term_to_binary()
    |> Crypto.hash()
  end

  @doc """
  Adds `items`, `manifest_hash` and (when the console lacks it) `manifest` to a check-in
  body, keeping it within the limits the console last gave (see "Limits"). The keys left
  for next time are under `"__left"`, which `CheckIn` takes off before sending.
  """
  @spec add_to_body(map(), Link.t(), keyword()) :: map()
  def add_to_body(body, %Link{} = link, opts \\ []) do
    case declare() do
      {declared, :ok} ->
        add_items(body, link, declared, opts)

      {_partial, :failed} ->
        # Not the whole set: sending it would tombstone what is missing. The heartbeat goes
        # alone, with no "items" key (what waits stays waiting), as for an oversized
        # manifest.
        Map.drop(body, ["manifest", "manifest_hash"])
    end
  end

  defp add_items(body, link, declared, opts) do
    manifest = manifest(link, declared)
    hash = manifest_hash(manifest)
    acked = get_in(link.settings || %{}, ["manifest_ack"])

    body =
      body
      |> Map.put("manifest_hash", hash)
      |> then(fn b -> if acked == hash, do: b, else: Map.put(b, "manifest", manifest) end)

    # Measured with the (empty) items it will carry, so a body at the limit stays there.
    size = json_size(Map.put(body, "items", %{}))
    budget = limits(link)["body"] - @body_margin - size

    # The room once the manifest is acknowledged and no longer sent.
    whole =
      limits(link)["body"] - @body_margin -
        json_size(body |> Map.delete("manifest") |> Map.put("items", %{}))

    if size > limits(link)["body"] or
         length(Map.get(body, "manifest", [])) > limits(link)["manifest"] do
      # The manifest alone is over the console's limit, in bytes or entries: sending it
      # would be refused, every time. The heartbeat goes alone; items wait for a smaller
      # selection (the settings page counts them against max_enabled/0).
      Logger.warning(
        "ConsoleAgent: the manifest is larger than the console accepts; only the heartbeat is sent"
      )

      # No "items" key: what waits stays waiting (`after_ack/3` keeps the deferred list).
      Map.drop(body, ["manifest", "manifest_hash"])
    else
      {items, left} =
        link
        |> collect_for(Keyword.put(opts, :declared, declared))
        |> fit(link, max(budget, 0), max(whole, 0), declared)

      body |> Map.put("items", items) |> Map.put("__left", left)
    end
  end

  @doc """
  After an acknowledged check-in: remembers when each item was sent (for `every`), forgets
  tombstoned ones, and records the manifest the console acknowledged.
  """
  @spec after_ack(Link.t(), map(), map()) :: :ok
  def after_ack(%Link{uuid: uuid}, body, reply) do
    # A console whose deferred list was too long to send whole says so: then nothing sent
    # this time is known to be stored, and everything stays due.
    refused =
      if reply["deferred_truncated"] == true,
        do: Enum.uniq(reply_keys(reply["deferred"]) ++ Map.keys(Map.get(body, "items", %{}))),
        else: reply_keys(reply["deferred"])

    items = body |> Map.get("items", %{}) |> Map.drop(refused)
    now = System.system_time(:second)

    _ =
      update_settings(uuid, fn settings ->
        sent =
          Enum.reduce(items, Map.get(settings, "sent", %{}), fn
            {key, %{"tombstone" => true}}, acc -> Map.delete(acc, key)
            {key, _}, acc -> Map.put(acc, key, now)
          end)

        # Not stored: by the console (its `deferred`) or not sent at all (over its limits).
        # A body without items (held apart: heartbeat only) leaves the list as it was.
        settings =
          if Map.has_key?(body, "items") do
            deferred = Enum.take(Enum.uniq(refused ++ Map.get(body, "__left", [])), 1_000)
            Map.put(settings, "deferred", deferred)
          else
            settings
          end

        settings =
          settings |> put_limits(reply["limits"]) |> put_capabilities(reply["capabilities"])

        delivered = for {key, %{"tombstone" => true}} <- items, do: key
        off = Map.get(settings, "off", []) -- delivered

        settings = settings |> Map.put("sent", sent) |> Map.put("off", off)

        case reply do
          # Refused (or the console no longer holds it, after a restore): send it again.
          %{"refused" => %{"manifest" => _}} ->
            Map.delete(settings, "manifest_ack")

          %{"manifest_ack" => hash} when is_binary(hash) ->
            Map.put(settings, "manifest_ack", hash)

          _ ->
            settings
        end
      end)

    :ok
  end

  defp reply_keys(keys) when is_list(keys),
    do: keys |> Enum.filter(&is_binary/1) |> Enum.take(1_000)

  defp reply_keys(_), do: []

  defp put_limits(settings, %{} = given) do
    # Between a floor (a console can't starve a site of every item: 10 values, 32 KB) and a
    # ceiling (nor make it send megabytes).
    limits =
      for {key, floor, max} <- [
            {"items", 10, 1_000},
            {"body", 32 * 1024, 4 * 1024 * 1024},
            {"manifest", 50, 1_000}
          ],
          is_integer(given[key]) and given[key] > 0,
          into: %{},
          do: {key, given[key] |> max(floor) |> min(max)}

    if limits == %{}, do: settings, else: Map.put(settings, "limits", limits)
  end

  defp put_limits(settings, _), do: settings

  # What the console says it does (`"items"`, `"alerts"`…), each a version number: kept so
  # the settings page can say when a notify item goes to a console that sends no alerts.
  defp put_capabilities(settings, %{} = given) do
    caps =
      given
      |> Enum.filter(fn {k, v} -> is_binary(k) and byte_size(k) <= 40 and is_integer(v) end)
      |> Enum.take(20)
      |> Map.new()

    Map.put(settings, "capabilities", caps)
  end

  defp put_capabilities(settings, _), do: settings

  @doc "The capabilities the console last said it has (`%{\"alerts\" => 1}`), or `%{}`."
  @spec console_capabilities(Link.t()) :: %{String.t() => integer()}
  def console_capabilities(%Link{settings: settings}) do
    case Map.get(settings || %{}, "capabilities") do
      %{} = caps -> caps
      _ -> %{}
    end
  end

  @doc """
  Exactly what the next check-in of `link` would send beyond the heartbeat: every enabled
  item collected now, and the manifest. For the settings page's preview.
  """
  @spec preview(Link.t()) :: map()
  def preview(%Link{} = link) do
    %{"items" => collect_for(link, force: true), "manifest" => manifest(link)}
  end
end
