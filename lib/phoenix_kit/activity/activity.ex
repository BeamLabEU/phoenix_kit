defmodule PhoenixKit.Activity do
  alias PhoenixKit.Utils.Pagination

  @moduledoc """
  Activity feed for tracking business-level actions across the platform.

  Provides a simple API for logging and querying activities. Any module can call
  `Activity.log/1` to record an action. The admin dashboard shows a real-time
  activity stream.

  ## Usage

      PhoenixKit.Activity.log(%{
        action: "post.created",
        actor_uuid: user.uuid,
        resource_type: "post",
        resource_uuid: post.uuid,
        metadata: %{"title" => post.title}
      })

  ## Action naming convention

  Use dotted format: `resource.verb` — e.g., "post.created", "comment.liked",
  "user.registered", "password.changed", "role.assigned".
  """

  import Ecto.Query, warn: false
  use Gettext, backend: PhoenixKitWeb.Gettext
  require Logger

  alias PhoenixKit.Activity.Changes
  alias PhoenixKit.Activity.Entry
  alias PhoenixKit.PubSub.Manager, as: PubSubManager
  alias PhoenixKit.Settings
  alias PhoenixKit.Users.Auth.Scope
  alias PhoenixKit.Users.Auth.User
  alias PhoenixKit.Users.Role
  alias PhoenixKit.Utils.UUID, as: UUIDUtils

  @pubsub_topic "phoenix_kit:activity"

  # `log_many/2` is one INSERT, and Postgres takes at most 65 535 parameters
  # per statement: ten columns a row leave room for ~6 500 rows.
  @max_batch 1_000

  # How many dropped entries one `log_many/2` error line spells out.
  @max_logged_drops 20

  @row_fields [
    :action,
    :module,
    :mode,
    :actor_uuid,
    :resource_type,
    :resource_uuid,
    :target_uuid,
    :metadata,
    :permanent
  ]

  @doc """
  Logs an activity.

  ## Required fields

  - `:action` — dotted action string (e.g., "post.created")

  ## Optional fields

  - `:actor_uuid` — who performed the action
  - `:resource_type` — type of resource acted on
  - `:resource_uuid` — UUID of the resource
  - `:target_uuid` — who was affected (e.g., follow target)
  - `:metadata` — map of additional context
  - `:permanent` — never pruned (default false). For an entry that is a
    record, not news: a settings change is one (`PhoenixKit.Settings.History`),
    and any module may keep an entry the same way.
  - `:changes` — what changed, stored under `metadata["changes"]`: an
    `Ecto.Changeset`, a `{before, after}` (or `{before, after, opts}`) pair, or a
    map built with `changes/2,3`. See `changes/2`. Nothing is stored when nothing
    moved.

  Returns `{:ok, entry}` or `{:error, changeset}`. Failures are logged but never crash.

  Called inside a transaction that takes no more queries (a nested one was
  rolled back, or its connection is closed), it sends nothing and returns
  `{:error, :rollback}`. After a failed SQL statement the insert is still
  sent, and the database's error is returned.
  """
  def log(attrs) when is_map(attrs) do
    unless_rolling_back(action_name(attrs), fn ->
      case attrs |> entry_changeset() |> repo().insert() do
        {:ok, entry} ->
          broadcast_activity(entry)
          # An attempt that did not land (`log_failed/3`) is an audit row, not
          # news: nobody is told about an action that did not happen.
          unless attempt?(entry), do: maybe_notify(entry)
          {:ok, entry}

        {:error, changeset} ->
          # The error values can repeat what was refused. The field names,
          # and which action, are enough to find the call.
          Logger.warning(
            "Failed to log activity (#{action_name(attrs)}): " <>
              "#{inspect(Keyword.keys(changeset.errors))}"
          )

          {:error, changeset}
      end
    end)
  rescue
    # Same rule as `log_many/2`: a database error's message can print the
    # value it choked on. Only the exception's module is logged.
    e ->
      Logger.warning("Activity logging error: ** (#{inspect(e.__struct__)})")
      {:error, e}
  catch
    # A dead pool / checkout timeout exits rather than raises, and a throw
    # must not unwind into the caller either — on a checkout that caller is
    # the shopper's LiveView. The reason can be the request itself
    # (`{:timeout, {GenServer, :call, [pool, request, timeout]}}`).
    kind, reason when kind in [:exit, :throw] ->
      Logger.warning("Activity logging error: #{kind}: #{shape(reason)}")
      {:error, reason}
  end

  @doc """
  Logs many activities with one `INSERT` and one broadcast.

  For a bulk write (a 500-row API call, a catalogue batch) that must not cost
  500 inserts and 500 admin-page refreshes. Each element is what `log/1`
  takes: a map with `:action` and, optionally, `:module`, `:mode`,
  `:actor_uuid`, `:resource_type`, `:resource_uuid`, `:target_uuid`,
  `:metadata` and `permanent: true`.

  Every element is validated like `log/1` validates its one (action length,
  module length, ... `permanent` only as the atom key with `true`). An invalid
  element is dropped with an error log line that names its position and the
  rule it broke (never a value), and the rest are inserted: the returned list
  is shorter than the input, in input order. A value that passes validation but that the database refuses (a
  `metadata` holding a tuple, which is not JSON) fails the whole insert with
  `{:error, exception}`, and nothing is stored.

  Returns `{:ok, entries}`, `{:ok, []}` for an empty input,
  `{:error, :too_many_entries}` over #{@max_batch} elements, or
  `{:error, :rollback}` inside a transaction that takes no more queries (see
  `log/1`). Like `log/1` it never raises into the caller.

  ## After the insert

    * ONE `{:activity_logged, entry}` message goes out on the activity topic,
      carrying the last entry: the admin Activity page reloads on any such
      message, so one is enough, and it is the message shape every subscriber
      already handles.
    * Entries with a `target_uuid` get their notification fan-out, as with
      `log/1`.

  ## Options

    * `:broadcast` - `false` stores the entries and announces nothing, for a
      caller that inserts inside its own transaction. After the commit it calls
      `broadcast/1` with the last entry (and with any entry that has a
      `target_uuid`, to notify). Default `true`.
  """
  @spec log_many([map()], keyword()) :: {:ok, [Entry.t()]} | {:error, term()}
  def log_many(entries, opts \\ []) when is_list(entries) and is_list(opts) do
    if length(entries) > @max_batch do
      {:error, :too_many_entries}
    else
      insert_many(entries, opts)
    end
  end

  defp insert_many(entries, opts) do
    case valid_rows(entries) do
      [] ->
        {:ok, []}

      rows ->
        unless_rolling_back("#{length(rows)} entries", fn -> insert_rows(rows, opts) end)
    end
  rescue
    # The message of a database or encoding error may print the value it
    # choked on (a metadata term): only the exception's module is logged.
    e ->
      Logger.warning("Activity logging error: ** (#{inspect(e.__struct__)})")
      {:error, e}
  catch
    kind, reason when kind in [:exit, :throw] ->
      Logger.warning("Activity logging error: #{kind}: #{shape(reason)}")
      {:error, reason}
  end

  defp insert_rows(rows, opts) do
    {_count, inserted} = repo().insert_all(Entry, rows, returning: true)
    stored = Enum.sort_by(inserted, & &1.inserted_at, DateTime)
    if Keyword.get(opts, :broadcast, true), do: announce_many(stored)
    {:ok, stored}
  end

  # A transaction in which a nested one has rolled back takes no more queries:
  # DBConnection answers any with "transaction rolling back" AND closes the
  # connection. The entry could not be kept anyway, so nothing is sent. Asking
  # is itself a nested transaction: DBConnection only checks the state of the
  # open one, with no query of its own (a repo's `prepare_transaction/2`
  # still runs). A transaction whose connection is already closed answers the
  # same way.
  defp unless_rolling_back(what, fun) do
    if repo().in_transaction?() and match?({:error, _}, repo().transaction(fn -> nil end)) do
      Logger.warning(
        "Activity not logged (#{what}): the surrounding transaction takes no more queries " <>
          "(rolled back, or its connection is closed)"
      )

      {:error, :rollback}
    else
      fun.()
    end
  end

  # The warning is all that is left of a lost entry, so it says which one. The
  # action is a name written in code, never a person's data.
  defp action_name(attrs) do
    case attrs[:action] || attrs["action"] do
      action when is_binary(action) -> action
      _ -> "no action"
    end
  end

  # What the log learns about a term it must not print.
  defp shape(value) when is_atom(value), do: inspect(value)
  defp shape(value) when is_tuple(value), do: "a tuple of size #{tuple_size(value)}"
  defp shape(_value), do: "a value of another type"

  # One row per valid element, stamped a microsecond apart so that the
  # entries of a batch sort in the order they were given. The dropped elements
  # are reported in ONE `:error` line per call: how many of how many, and the
  # position and reason of each (the first `@max_logged_drops`), never a value.
  defp valid_rows(entries) do
    now = DateTime.utc_now()

    {rows, drops} =
      entries
      |> Enum.with_index()
      |> Enum.map(fn {attrs, index} -> to_row(attrs, index, now) end)
      |> Enum.split_with(&match?({:ok, _row}, &1))

    log_drops(drops, length(entries))
    Enum.map(rows, fn {:ok, row} -> row end)
  end

  defp to_row(attrs, index, now) when is_map(attrs) do
    case validate_entry(attrs) do
      {:ok, entry} ->
        {:ok,
         entry
         |> Map.take(@row_fields)
         |> Map.put(:inserted_at, DateTime.add(now, index, :microsecond))}

      {:error, reason} ->
        {:drop, index, reason}
    end
  end

  defp to_row(_other, index, _now), do: {:drop, index, "not a map"}

  defp log_drops([], _total), do: :ok

  defp log_drops(drops, total) do
    {shown, rest} = Enum.split(drops, @max_logged_drops)

    listed =
      Enum.map_join(shown, "; ", fn {:drop, index, reason} ->
        "dropped entry #{index}: #{reason}"
      end)

    more = if rest == [], do: "", else: "; and #{length(rest)} more"

    Logger.error(
      "Activity.log_many dropped #{length(drops)} of #{total} entries: #{listed}#{more}"
    )
  end

  # The changeset `log/1` inserts, applied instead of inserted. A map that mixes
  # atom and string keys cannot be cast at all; it is one invalid element, not
  # a reason to lose the batch. The reason names the fields and the rules they
  # broke, never the values (they may hold personal data).
  defp validate_entry(attrs) do
    case attrs |> entry_changeset() |> Ecto.Changeset.apply_action(:insert) do
      {:ok, entry} -> {:ok, entry}
      {:error, changeset} -> {:error, error_reasons(changeset)}
    end
  rescue
    Ecto.CastError -> {:error, "map with mixed keys"}
  end

  defp error_reasons(changeset) do
    Enum.map_join(changeset.errors, ", ", fn {field, {message, _opts}} ->
      "#{field} #{message}"
    end)
  end

  defp announce_many(entries) do
    broadcast_activity(List.last(entries))

    entries
    |> Enum.reject(&(attempt?(&1) or is_nil(&1.target_uuid)))
    |> Enum.each(&maybe_notify/1)
  end

  defp attempt?(%Entry{metadata: %{"db_pending" => true}}), do: true
  defp attempt?(_entry), do: false

  # Fan out to per-user notifications. Guarded with `Code.ensure_loaded?` so
  # the core Activity module keeps working if the Notifications module is
  # ever stripped out or not yet compiled during recompile cascades.
  #
  # The entry is already committed here, so nothing the fan-out does — a
  # raise, an exit or a throw — may turn `log/1`'s result into an error.
  defp maybe_notify(entry) do
    if Code.ensure_loaded?(PhoenixKit.Notifications) do
      PhoenixKit.Notifications.maybe_create_from_activity(entry)
    end
  rescue
    e -> Logger.warning("Notifications fan-out failed: #{inspect(e)}")
  catch
    kind, reason ->
      Logger.warning("Notifications fan-out failed: #{inspect(kind)} #{inspect(reason)}")
  end

  @typedoc "What `log/3` and `log_failed/3` take besides the module and the action."
  @type log_opt ::
          {:actor_uuid, String.t() | nil}
          | {:acting_user_uuid, String.t() | nil}
          | {:impersonated_by_uuid, String.t() | nil}
          | {:mode, String.t()}
          | {:resource_type, String.t()}
          | {:resource_uuid, String.t()}
          | {:target_uuid, String.t()}
          | {:metadata, map()}
          | {:changes, Ecto.Changeset.t() | {map(), map()} | {map(), map(), keyword()} | map()}
          | {:permanent, boolean()}

  @doc """
  Logs an activity on behalf of a module — the call every module used to
  wrap in its own `Activity` helper. `module` is the module key
  (`"catalogue"`, `"crm"`, …), stored on the entry.

  Options: `:actor_uuid`, `:acting_user_uuid` and `:impersonated_by_uuid` (merged into
  metadata), `:mode` (default `"manual"`), `:resource_type`,
  `:resource_uuid`, `:target_uuid`, `:metadata` (a map, or a keyword or
  pair list; keep it PII-free), `:changes` (what changed — a changeset, a
  `{before, after}` pair or a map from `changes/2,3`; stored under
  `metadata["changes"]`, see `changes/2`) and `:permanent` (only `true` keeps the
  entry from being pruned). Same result and same never-crash guarantee as `log/1`:
  a blank module key or a non-list `opts` is `{:error, :invalid_arguments}`,
  logged, not a raise.

      PhoenixKit.Activity.log("crm", "crm.company_updated",
        actor_uuid: PhoenixKitWeb.Actor.uuid(socket),
        resource_type: "company",
        resource_uuid: company.uuid
      )

  An update says what moved by passing the changeset it saved:

      PhoenixKit.Activity.log("crm", "crm.company_updated",
        actor_uuid: PhoenixKitWeb.Actor.uuid(socket),
        resource_type: "company",
        resource_uuid: company.uuid,
        metadata: %{"name" => company.name},
        changes: changeset
      )
  """
  @spec log(String.t(), String.t(), [log_opt()]) :: {:ok, Entry.t()} | {:error, term()}
  def log(module, action, opts \\ [])

  def log(module, action, opts)
      when is_binary(module) and module != "" and is_binary(action) and is_list(opts) do
    # Whitespace is blank, and a keyword list that is improper (or holds
    # something that is not a pair) raises inside `Keyword.get/3` — both
    # are the caller's mistake, answered rather than raised.
    if String.trim(module) == "" or not Keyword.keyword?(opts) do
      invalid_arguments(module, action)
    else
      log_opts(module, action, opts)
    end
  end

  def log(module, action, _opts), do: invalid_arguments(module, action)

  defp log_opts(module, action, opts) do
    %{
      action: action,
      module: module,
      mode: Keyword.get(opts, :mode, "manual"),
      actor_uuid: Keyword.get(opts, :actor_uuid),
      acting_user_uuid: Keyword.get(opts, :acting_user_uuid),
      impersonated_by_uuid: Keyword.get(opts, :impersonated_by_uuid),
      resource_type: Keyword.get(opts, :resource_type),
      resource_uuid: Keyword.get(opts, :resource_uuid),
      target_uuid: Keyword.get(opts, :target_uuid),
      metadata: metadata_opt(opts),
      changes: Keyword.get(opts, :changes),
      permanent: Keyword.get(opts, :permanent) == true
    }
    |> log()
  end

  @doc """
  Logs a user action that did not land — a mutation that returned an
  error. Same as `log/3` with `"db_pending" => true` in the metadata, so
  the feed still shows what was attempted and readers can tell it apart
  from what happened. It notifies nobody, `target_uuid` or not.
  """
  @spec log_failed(String.t(), String.t(), [log_opt()]) ::
          {:ok, Entry.t()} | {:error, term()}
  def log_failed(module, action, opts \\ [])

  def log_failed(module, action, opts)
      when is_binary(module) and module != "" and is_binary(action) and is_list(opts) do
    if Keyword.keyword?(opts) do
      log(
        module,
        action,
        Keyword.put(opts, :metadata, Map.put(metadata_opt(opts), "db_pending", true))
      )
    else
      invalid_arguments(module, action)
    end
  end

  def log_failed(module, action, _opts), do: invalid_arguments(module, action)

  # The options are left out of the log line: their metadata is the
  # caller's and may not be fit for a log.
  defp invalid_arguments(module, action) do
    Logger.warning(
      "Activity not logged: a module key and an action are required, got #{inspect(module)} and #{inspect(action)}"
    )

    {:error, :invalid_arguments}
  end

  # A keyword or pair list is taken as the map it spells — it is the
  # natural thing to write beside a keyword list of options.
  defp metadata_opt(opts) do
    case Keyword.get(opts, :metadata) do
      %{} = metadata -> metadata
      [_ | _] = pairs -> pairs_to_map(pairs)
      _ -> %{}
    end
  end

  # An improper list, or one holding something that is not a pair, is not
  # metadata — and must not raise out of a call that never raises.
  defp pairs_to_map(pairs) do
    Map.new(pairs)
  rescue
    _ -> %{}
  end

  @doc """
  Logs a user change with automatic from/to diff extraction from a changeset.

  Compares each field the changeset changes with its value on `user` and
  records the moved ones under `metadata["changes"]` (see `changes/2`: values
  JSON-safe, secret fields flagged without their values, long values cut).
  Skips logging (`:noop`) if nothing actually changed.

  ## Options

  - `:actor_uuid` — who performed the action (default: the user's own UUID)
  - `:target_uuid` — who was affected (default: nil)
  - `:mode` — "auto" or "manual" (default: "manual")
  - `:actor_role` — "user" or "admin" (default: "user")
  - `:extra_metadata` — additional metadata to merge in (default: %{})
  - `:skip_fields` — fields to exclude from diff (default: [:custom_fields])
  """
  def log_user_change(
        action,
        %{uuid: user_uuid} = user,
        %Ecto.Changeset{} = changeset,
        opts \\ []
      ) do
    skip_fields = Keyword.get(opts, :skip_fields, [:custom_fields])
    fields = changeset.changes |> Map.drop(skip_fields) |> Map.keys()

    changes =
      case fields do
        [] -> %{}
        fields -> changes(user, Ecto.Changeset.apply_changes(changeset), only: fields)
      end

    if changes == %{} do
      :noop
    else
      actor_uuid = Keyword.get(opts, :actor_uuid, user_uuid)
      target_uuid = Keyword.get(opts, :target_uuid)
      mode = Keyword.get(opts, :mode, "manual")
      actor_role = Keyword.get(opts, :actor_role, "user")
      extra = Keyword.get(opts, :extra_metadata, %{})

      metadata =
        %{"actor_role" => actor_role}
        |> Map.merge(extra)
        |> Map.delete(changes_key())

      log(%{
        action: action,
        module: "users",
        mode: mode,
        actor_uuid: actor_uuid,
        resource_type: "user",
        resource_uuid: user_uuid,
        target_uuid: target_uuid,
        metadata: metadata,
        changes: changes
      })
    end
  end

  @doc """
  Lists activities with filtering and pagination.

  ## Options

  - `:action` — filter by action string (exact match or prefix with "post.*")
  - `:actor_uuid` — filter by who performed the action
  - `:resource_type` — filter by resource type
  - `:resource_uuid` — filter by the specific resource's UUID (scope to one resource)
  - `:target_uuid` — filter by who was affected
  - `:since` — filter activities after this datetime
  - `:until` — filter activities before this datetime
  - `:page` — page number (default: 1)
  - `:per_page` — items per page (default: 50)
  - `:preload` — associations to preload (default: [:actor])
  - `:query` — an Ecto queryable to filter and paginate (default: `Entry`)
  """
  def list(opts \\ []) do
    page = Keyword.get(opts, :page, 1)
    per_page = Keyword.get(opts, :per_page, 50)
    preloads = Keyword.get(opts, :preload, [:actor])

    query =
      Keyword.get(opts, :query, Entry)
      |> order_by([e], desc: e.inserted_at, desc: e.uuid)
      |> apply_filters(opts)

    total = repo().aggregate(query, :count)

    entries =
      query
      |> limit(^per_page)
      |> offset(^((page - 1) * per_page))
      |> repo().all()
      |> repo().preload(preloads)
      |> with_actor_labels()

    %{
      entries: entries,
      total: total,
      page: page,
      per_page: per_page,
      total_pages: Pagination.total_pages(total, per_page)
    }
  end

  @doc """
  Gets a single activity entry by UUID with preloaded associations.

  `nil` for anything that is not a UUID: the id comes from a URL.
  """
  def get_entry(uuid) do
    with {:ok, uuid} <- Ecto.UUID.cast(uuid),
         %Entry{} = entry <- repo().get(Entry, uuid) do
      entry |> repo().preload([:actor, :target]) |> with_actor_label()
    else
      _ -> nil
    end
  end

  @doc "Gets a single activity entry by UUID. Raises if not found."
  def get_entry!(uuid) do
    Entry
    |> repo().get!(uuid)
    |> repo().preload([:actor, :target])
    |> with_actor_label()
  end

  @doc "Lists activities for a specific user (as actor)."
  def list_for_user(user_uuid, opts \\ []) do
    opts = Keyword.put(opts, :actor_uuid, user_uuid)
    list(opts)
  end

  @doc "Returns the N most recent activities."
  def recent(limit \\ 20) do
    Entry
    |> order_by([e], desc: e.inserted_at, desc: e.uuid)
    |> limit(^limit)
    |> preload([:actor])
    |> repo().all()
    |> with_actor_labels()
  end

  @doc "Counts activities matching the given filters."
  def count(opts \\ []) do
    Entry
    |> apply_filters(opts)
    |> repo().aggregate(:count)
  rescue
    _ -> 0
  end

  @doc """
  Resolves resource info for entries where `resource_type` is "user".

  Returns a map of `resource_uuid => %{email: ..., first_name: ..., last_name: ...,
  managed_by_members: ..., contact_email: ..., organization_name: ...}`. A managed
  organization's `email` is an `.invalid` placeholder: show
  `PhoenixKit.Users.Auth.User.delivery_email/1` of the map, not `email`.
  Batch-queries to avoid N+1.
  """
  def resolve_resource_users(entries) do
    user_uuids =
      entries
      |> Enum.filter(&(&1.resource_type == "user" && &1.resource_uuid))
      |> Enum.map(& &1.resource_uuid)
      |> Enum.uniq()

    if user_uuids == [] do
      %{}
    else
      from(u in PhoenixKit.Users.Auth.User,
        where: u.uuid in ^user_uuids,
        select:
          {u.uuid,
           %{
             email: u.email,
             first_name: u.first_name,
             last_name: u.last_name,
             managed_by_members: u.managed_by_members,
             contact_email: u.contact_email,
             organization_name: u.organization_name
           }}
      )
      |> repo().all()
      |> Map.new()
    end
  rescue
    _ -> %{}
  end

  @doc "Returns distinct modes that have been logged."
  def list_modes do
    from(e in Entry,
      distinct: true,
      select: e.mode,
      where: not is_nil(e.mode),
      order_by: e.mode
    )
    |> repo().all()
  rescue
    _ -> []
  end

  @doc "Returns distinct modules that have been logged."
  def list_modules do
    from(e in Entry,
      distinct: true,
      select: e.module,
      where: not is_nil(e.module),
      order_by: e.module
    )
    |> repo().all()
  rescue
    _ -> []
  end

  @doc "Returns distinct action types that have been logged."
  def list_action_types do
    from(e in Entry, distinct: true, select: e.action, order_by: e.action)
    |> repo().all()
  rescue
    _ -> []
  end

  @doc "Returns distinct resource types that have been logged."
  def list_resource_types do
    from(e in Entry,
      distinct: true,
      select: e.resource_type,
      where: not is_nil(e.resource_type),
      order_by: e.resource_type
    )
    |> repo().all()
  rescue
    _ -> []
  end

  @doc """
  Deletes activities older than the given number of days — except permanent
  ones (`permanent: true` at `log/1`), which are kept whatever their age.
  """
  def prune(days) when is_integer(days) and days > 0 do
    cutoff = DateTime.add(DateTime.utc_now(), -days * 86_400, :second)

    {count, _} =
      from(e in Entry, where: e.inserted_at < ^cutoff and not e.permanent)
      |> repo().delete_all()

    Logger.info("Pruned #{count} activities older than #{days} days")
    {:ok, count}
  end

  @doc "The age, in days, past which the daily prune deletes entries once `activity_prune_enabled` is on."
  def retention_days do
    case Settings.get_setting("activity_retention_days", "90") do
      val when is_binary(val) ->
        case Integer.parse(val) do
          {n, _} when n > 0 -> n
          _ -> 90
        end

      _ ->
        90
    end
  rescue
    _ -> 90
  end

  @doc "PubSub topic for activity events."
  def pubsub_topic, do: @pubsub_topic

  @doc "Returns a CSS badge class based on the action verb."
  def action_badge_color(action) do
    cond do
      String.contains?(action, "created") ->
        "badge-success"

      String.contains?(action, "deleted") ->
        "badge-error"

      String.contains?(action, "updated") or String.contains?(action, "changed") ->
        "badge-warning"

      String.contains?(action, "liked") or String.contains?(action, "followed") ->
        "badge-info"

      true ->
        "badge-ghost"
    end
  end

  @doc """
  Whether `scope` may read the WHOLE activity log — every user's actions —
  rather than only its own.

  Administrators qualify: the Admin or Owner role, or any `"*"` superadmin
  role. Everyone else (a custom role that merely holds `dashboard`) is scoped
  to their own actions. The activity LiveViews share this as the single gate
  for both the list and the single-entry page.
  """
  @spec full_log_access?(Scope.t() | nil) :: boolean()
  def full_log_access?(scope) do
    Scope.superadmin?(scope) or Scope.owner?(scope) or
      Scope.has_role?(scope, Role.system_roles().admin)
  end

  @doc """
  Whether `entry` is `scope`'s OWN activity.

  "Own" is defined by AUTHORSHIP: the scope's user is the entry's `actor_uuid`
  (the account that performed the action). A record where the user is only the
  `target_uuid` — someone else acted on or for them — is NOT their own and stays
  hidden from a non-administrator.

  This is the single definition the audit log enforces in two places, and they
  must not drift: the list pins `actor_uuid` to the user (`Activity.Index`) and
  the single-entry page gates on this predicate (`Activity.Show`). If "own" ever
  needs to include target-side records, change it HERE and switch the list's
  filter in lock-step — do not fork the rule per view.
  """
  @spec own_entry?(Scope.t() | nil, Entry.t()) :: boolean()
  def own_entry?(%Scope{user: %{uuid: uuid}}, %Entry{actor_uuid: actor_uuid})
      when is_binary(uuid) and is_binary(actor_uuid),
      do: actor_uuid == uuid

  def own_entry?(_scope, _entry), do: false

  @doc "Returns a CSS badge class based on the mode."
  def mode_badge_color("manual"), do: "badge-warning"
  def mode_badge_color("auto"), do: "badge-info"
  def mode_badge_color("cron"), do: "badge-secondary"
  def mode_badge_color("script"), do: "badge-accent"
  def mode_badge_color(_), do: "badge-ghost"

  @doc """
  The reserved metadata key a module records a field diff under.

  `%{"changes" => %{"sku" => %{"from" => "T-21", "to" => "T-22"}}}`. Reserved
  so identity and change can never collide: before this existed, a module that
  merged a diff into the metadata's own keys overwrote the very value the
  entry was named by, and anything calling `to_string/1` on it raised.
  """
  def changes_key, do: "changes"

  @doc """
  The field-level "what changed" map of an update, in the shape the Activity
  pages render: `%{"field" => %{"from" => old, "to" => new}}`.

  Takes the `Ecto.Changeset` that was (or is about to be) saved — every field
  in its `changes` is compared with the record it started from — or, with
  `changes/3`, the record before and after plus options.

      changeset = Post.changeset(post, params)
      {:ok, post} = Repo.update(changeset)

      PhoenixKit.Activity.changes(changeset, except: [:body])
      #=> %{"title" => %{"from" => "Draft", "to" => "Hello"},
      #     "published_on" => %{"from" => nil, "to" => "2026-11-26"}}

      PhoenixKit.Activity.log("blog", "post.updated",
        resource_type: "post",
        resource_uuid: post.uuid,
        changes: changeset
      )

  Returns `%{}` when nothing moved.

  ## Rules

    * Values are JSON-safe: dates and times as ISO 8601, a `Decimal` as its
      number, an atom as its name, a list of scalars as a list, any other map,
      list or schema as JSON text, and a struct with no `String.Chars` only by
      its name. Associations that were not loaded are not compared.
    * A field whose name looks like a secret (`password`, `hashed_password`,
      `token`, `secret`, `api_key`, `private_key`, `access_key`, `credential`,
      `salt`, `encrypted…`, `totp`) is recorded as `%{"changed" => true}` —
      never its value. This cannot be turned off.
    * A string over `:max_length` characters is cut with a trailing `"…"`; at
      most `:max_fields` fields are kept. `inserted_at` / `updated_at` are never
      reported.

  ## Options

    * `:only` — the fields to consider (an allowlist)
    * `:except` — fields to leave out
    * `:redact` — more fields to record as changed without their values (a long
      body, a personal detail)
    * `:max_length` — longest string kept per side, default 500
    * `:max_fields` — most fields kept, default 50
  """
  @spec changes(Ecto.Changeset.t() | map(), keyword() | map()) :: map()
  def changes(changeset_or_before, opts_or_after \\ [])

  def changes(%Ecto.Changeset{} = changeset, opts) when is_list(opts),
    do: Changes.from_changeset(changeset, opts)

  def changes(before, later) when is_map(before) and is_map(later),
    do: Changes.from_values(before, later, [])

  @doc """
  The "what changed" map between a record (or plain map) `before` and `later`.

  Without `:only`, a schema struct compares its schema fields and a plain map
  every key either side has. Same rules and options as `changes/2`.

      PhoenixKit.Activity.changes(old_settings, new_settings, only: [:theme, :page_size])
  """
  @spec changes(map(), map(), keyword()) :: map()
  def changes(before, later, opts) when is_map(before) and is_map(later) and is_list(opts),
    do: Changes.from_values(before, later, opts)

  @doc """
  Splits an entry's metadata into `{changes, everything_else}`.

  The Activity detail page leads with the changes and keeps the rest as
  context. A module that records no diff yields an empty changes map, and the
  page then shows no "What changed" section at all rather than an empty one.
  """
  @spec split_changes(map() | nil) :: {map(), map()}
  def split_changes(metadata) when is_map(metadata) and not is_struct(metadata) do
    # Only LIFT the reserved key when it holds a diff. A row whose "changes"
    # is a plain string — a host's own note, or a module that used the word
    # first — keeps it as ordinary metadata instead of having it deleted on
    # the way past (codex and zai, 2026-09-20).
    {changes, rest} =
      case Map.get(metadata, changes_key()) do
        %{} = map when map_size(map) > 0 -> {map, Map.delete(metadata, changes_key())}
        %{} -> {%{}, Map.delete(metadata, changes_key())}
        _ -> {%{}, metadata}
      end

    {legacy, rest} = legacy_changes(rest)
    {legacy |> Map.merge(changes) |> redact_secret_changes(), rest}
  end

  def split_changes(_metadata), do: {%{}, %{}}

  # Rows written before `Changes` flagged secrets (the flat pairs of the old
  # `log_user_change/4` included `hashed_password_from/_to`) carry the values;
  # they are shown as changed, never with them.
  defp redact_secret_changes(changes) do
    Map.new(changes, fn {field, change} ->
      if legacy_secret?(field, change),
        do: {field, %{"changed" => true}},
        else: {field, change}
    end)
  end

  defp legacy_secret?(field, %{} = change) when not is_struct(change),
    do: Changes.secret_change?(field, Map.get(change, "from"), Map.get(change, "to"))

  defp legacy_secret?(field, _change), do: Changes.secret_field?(field)

  # `log_user_change/4` and older module writers record a diff as two FLAT
  # keys — `email_from` / `email_to` — rather than the reserved map. Folding
  # those into the same shape means the "What changed" section works on rows
  # already in the table, which is most of them, instead of only on whatever
  # is written from now on. A `_from` with no matching `_to` (or the reverse)
  # is left in the metadata untouched: it is not a pair, and guessing the
  # missing side would invent history.
  defp legacy_changes(metadata) do
    Enum.reduce(metadata, {%{}, metadata}, fn
      {key, from}, {changes, rest} ->
        with true <- is_binary(key),
             true <- String.ends_with?(key, "_from"),
             field <- String.replace_suffix(key, "_from", ""),
             true <- field != "",
             to_key <- field <> "_to",
             true <- Map.has_key?(metadata, to_key) do
          {
            Map.put(changes, field, %{"from" => from, "to" => Map.get(metadata, to_key)}),
            rest |> Map.delete(key) |> Map.delete(to_key)
          }
        else
          _ -> {changes, rest}
        end
    end)
  end

  @doc """
  One side of a change, for a two-column before/after table.

  Handles the shapes a diff can take: a `from`/`to` pair, a reference whose
  label was snapshotted, and a long value recorded as changed without keeping
  either copy.
  """
  @spec change_side(term(), :from | :to) :: String.t() | :changed
  # The flag case carries no value to show. `:to` answers `:changed` rather
  # than a word, so the presentation layer controls its copy; English "changed" would have
  # rendered untranslated on every locale's admin (zai, 2026-09-20). The
  # template turns the atom into a translated word.
  def change_side(%{"changed" => true}, :from), do: "…"
  def change_side(%{"changed" => true}, :to), do: :changed

  def change_side(%{} = change, side) when side in [:from, :to] do
    change |> Map.get(to_string(side)) |> humanize_metadata_value()
  end

  def change_side(value, :to), do: humanize_metadata_value(value)
  def change_side(_value, :from), do: ""

  @doc """
  A metadata key as a person reads it: `"base_price"` → `"Base price"`.
  """
  @spec humanize_metadata_key(String.t() | atom()) :: String.t()
  def humanize_metadata_key(key) do
    key
    |> to_string()
    |> String.replace("_", " ")
    |> String.trim()
    |> case do
      "" -> ""
      text -> String.capitalize(String.at(text, 0)) <> String.slice(text, 1..-1//1)
    end
  end

  @doc """
  Renders an activity-metadata VALUE as human-readable text, tolerant of the
  shapes host apps store.

  The admin feed and detail page display arbitrary per-module metadata, so this
  must never raise `Protocol.UndefinedError` (`String.Chars`/`to_string` on a
  Map): a field-change diff carries a nested `%{"from" => _, "to" => _}` map,
  which is rendered as `"1 → 2"`; any other map is rendered as
  `"key: value, ..."`. Legacy entries whose scalar was serialised via `inspect`
  (`"Decimal.new(\\"1\\")"`) are unwrapped to their inner value so old rows read
  cleanly instead of leaking Elixir syntax.
  """
  def humanize_metadata_value(%{"from" => from, "to" => to}),
    do: "#{humanize_metadata_value(from)} → #{humanize_metadata_value(to)}"

  # A REFERENCE to another record, snapshotted when the row was written:
  # `%{"uuid" => …, "label" => "Hardware"}`. Reading it back shows the label,
  # because "moved from Hardware to Frames" is the sentence — the uuid is
  # there so a reader (or a future link) can still identify the row, and so
  # the name a deleted record had survives it. Without this clause the
  # generic map branch below rendered the pair as `label: Hardware, uuid:
  # 019da…`, which is the uuid wall this exists to remove.
  def humanize_metadata_value(%{"label" => label}) when is_binary(label), do: label

  # A long value that is recorded as changed without keeping both copies.
  def humanize_metadata_value(%{"changed" => true}), do: "changed"

  def humanize_metadata_value(value) when is_map(value) and not is_struct(value) do
    Enum.map_join(value, ", ", fn {k, v} -> "#{k}: #{humanize_metadata_value(v)}" end)
  end

  def humanize_metadata_value(value) when is_list(value),
    do: Enum.map_join(value, ", ", &humanize_metadata_value/1)

  def humanize_metadata_value(value) when is_binary(value), do: unwrap_inspect_scalar(value)
  def humanize_metadata_value(nil), do: ""
  def humanize_metadata_value(value), do: to_string(value)

  # Legacy rows serialised a Decimal via inspect/1 ("Decimal.new(\"1\")"); show
  # the number instead. Anything that doesn't match is returned unchanged.
  defp unwrap_inspect_scalar(str) do
    case Regex.run(~r/^Decimal\.new\("?(-?\d+(?:\.\d+)?)"?\)$/, str) do
      [_, number] -> number
      _ -> str
    end
  end

  # Private

  defp apply_filters(query, opts) do
    query
    |> maybe_filter_module(Keyword.get(opts, :module))
    |> maybe_filter_mode(Keyword.get(opts, :mode))
    |> maybe_filter_action(Keyword.get(opts, :action))
    |> maybe_filter_actor(Keyword.get(opts, :actor_uuid))
    |> maybe_filter_resource_type(Keyword.get(opts, :resource_type))
    |> maybe_filter_resource_uuid(Keyword.get(opts, :resource_uuid))
    |> maybe_filter_target(Keyword.get(opts, :target_uuid))
    |> maybe_filter_since(Keyword.get(opts, :since))
    |> maybe_filter_until(Keyword.get(opts, :until))
  end

  defp maybe_filter_module(query, nil), do: query
  defp maybe_filter_module(query, mod), do: where(query, [e], e.module == ^mod)

  defp maybe_filter_mode(query, nil), do: query
  defp maybe_filter_mode(query, mode), do: where(query, [e], e.mode == ^mode)

  defp maybe_filter_action(query, nil), do: query

  defp maybe_filter_action(query, action) do
    if String.ends_with?(action, ".*") do
      prefix = String.trim_trailing(action, ".*") <> "."
      where(query, [e], like(e.action, ^"#{prefix}%"))
    else
      where(query, [e], e.action == ^action)
    end
  end

  defp maybe_filter_actor(query, nil), do: query
  defp maybe_filter_actor(query, uuid), do: where(query, [e], e.actor_uuid == ^uuid)

  defp maybe_filter_resource_type(query, nil), do: query
  defp maybe_filter_resource_type(query, type), do: where(query, [e], e.resource_type == ^type)

  defp maybe_filter_resource_uuid(query, nil), do: query
  defp maybe_filter_resource_uuid(query, uuid), do: where(query, [e], e.resource_uuid == ^uuid)

  defp maybe_filter_target(query, nil), do: query
  defp maybe_filter_target(query, uuid), do: where(query, [e], e.target_uuid == ^uuid)

  defp maybe_filter_since(query, nil), do: query
  defp maybe_filter_since(query, dt), do: where(query, [e], e.inserted_at >= ^dt)

  defp maybe_filter_until(query, nil), do: query
  defp maybe_filter_until(query, dt), do: where(query, [e], e.inserted_at <= ^dt)

  @doc """
  The changeset `log/1` inserts, for a caller that must insert inside its
  own transaction and publish after commit (`PhoenixKit.Settings.History`).
  `permanent` is taken ONLY as the atom key with the boolean `true` — never
  cast from a params map — so forwarded user input cannot keep an entry
  forever.
  """
  @spec entry_changeset(map()) :: Ecto.Changeset.t()
  def entry_changeset(attrs) when is_map(attrs) do
    attrs = acting_metadata(attrs)
    permanent? = Map.get(attrs, :permanent) == true

    %Entry{}
    |> Entry.changeset(Map.delete(attrs, :permanent))
    |> Ecto.Changeset.put_change(:permanent, permanent?)
  end

  defp acting_metadata(attrs) do
    attrs
    |> put_changes()
    |> pop_into_metadata(:acting_user_uuid, "acting_user_uuid")
    |> pop_into_metadata(:impersonated_by_uuid, "impersonated_by_uuid")
    |> scrub_nul()
  end

  # PostgreSQL's jsonb refuses U+0000 (valid UTF-8, so nothing upstream
  # catches it, and `JSON` writes it as `\u0000`): one NUL anywhere in the
  # metadata failed the insert and the entry was lost. Each one becomes U+FFFD.
  defp scrub_nul(%{metadata: %{} = metadata} = attrs) when not is_struct(metadata),
    do: %{attrs | metadata: without_nul(metadata)}

  defp scrub_nul(attrs), do: attrs

  defp without_nul(value) when is_binary(value), do: String.replace(value, <<0>>, "\uFFFD")

  defp without_nul(%{} = map) when not is_struct(map),
    do: Map.new(map, fn {key, item} -> {key_without_nul(key), without_nul(item)} end)

  defp without_nul([head | tail]), do: [without_nul(head) | without_nul(tail)]
  defp without_nul(value), do: value

  # An atom key reaches the JSON as its name, NUL included
  # (`String.to_atom(<<"a", 0, "b">>)`): such a key becomes its scrubbed name
  # as a string. Every other atom key is left as it is.
  defp key_without_nul(key) when is_atom(key) do
    name = Atom.to_string(key)
    if String.contains?(name, <<0>>), do: without_nul(name), else: key
  end

  defp key_without_nul(key), do: without_nul(key)

  # The `:changes` option lands under the reserved key, and only when something
  # moved: an untouched save carries no empty "What changed" section.
  defp put_changes(attrs) do
    case Map.pop(attrs, :changes) do
      {nil, attrs} ->
        attrs

      {changes, attrs} ->
        case Changes.build_option(changes) do
          empty when map_size(empty) == 0 ->
            attrs

          diff ->
            metadata = Map.get(attrs, :metadata) || %{}
            Map.put(attrs, :metadata, Map.put(metadata, changes_key(), diff))
        end
    end
  end

  defp pop_into_metadata(attrs, key, name) do
    case Map.pop(attrs, key) do
      {nil, attrs} ->
        attrs

      {value, attrs} ->
        metadata = Map.get(attrs, :metadata) || %{}
        Map.put(attrs, :metadata, Map.put(metadata, name, value))
    end
  end

  @doc "Actor text prepared in one batch for lists, including organization provenance."
  def actor_label(%Entry{actor_label: label}) when is_binary(label), do: label

  def actor_label(%Entry{actor: %User{} = actor}) do
    if actor.managed_by_members,
      do: User.display_name(actor),
      else: User.delivery_email(actor)
  end

  def actor_label(_), do: nil

  defp with_actor_label(entry), do: entry |> List.wrap() |> with_actor_labels() |> hd()

  defp with_actor_labels(entries) do
    ids =
      entries
      |> Enum.map(& &1.metadata["acting_user_uuid"])
      |> Enum.filter(&UUIDUtils.valid?/1)
      |> Enum.uniq()

    people =
      if ids == [],
        do: %{},
        else:
          repo().all(from(u in User, where: u.uuid in ^ids))
          |> Map.new(&{&1.uuid, &1})

    Enum.map(entries, fn entry ->
      label = actor_label(entry)
      person = people[entry.metadata["acting_user_uuid"]]

      label =
        if label && person,
          do:
            gettext("%{organization} · via %{person}",
              organization: label,
              person: User.display_name(person)
            ),
          else: label

      %{entry | actor_label: label}
    end)
  end

  @doc """
  Publishes an already-inserted entry on the activity topic — for a caller
  that inserted it inside a transaction and waited for the commit.
  """
  @spec broadcast(Entry.t()) :: :ok
  def broadcast(%Entry{} = entry) do
    broadcast_activity(entry)
    unless attempt?(entry), do: maybe_notify(entry)
    :ok
  end

  # Committed already — same rule as `maybe_notify/1`.
  defp broadcast_activity(entry) do
    PubSubManager.broadcast(@pubsub_topic, {:activity_logged, entry})
  rescue
    _ -> :ok
  catch
    _kind, _reason -> :ok
  end

  defp repo do
    PhoenixKit.RepoHelper.repo()
  end
end
