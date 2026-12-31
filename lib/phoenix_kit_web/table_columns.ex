defmodule PhoenixKitWeb.TableColumns do
  @moduledoc """
  Which columns a table shows, and in what order, for each user — stored as
  the `"columns"` field of the user's `PhoenixKit.Users.ViewPrefs` for the
  table's key, edited through core's live `column_settings_modal/1`.

  A table describes itself with a spec:

      %{
        key: "catalogue.detail_items",           # the ViewPrefs key
        columns: [%{id: "sku", label: fn -> gettext("SKU") end}, …],
        defaults: ["sku", "price"],              # optional; all columns when absent
        site_default: &MyApp.site_columns/0,     # optional; -> [id] | nil
        min: 0                                   # optional; fewest a user may keep
      }

  `columns` is exactly what the modal can show or hide. A column that is
  always on (a Name, an Actions cell) is not in it: the table draws it
  around the resolved list.

  ## The rules

    * A user who has not chosen sees the site's default when there is one
      (`site_default`), else `defaults`. Reset takes the user's choice back
      out, so they follow that default again — it does not save a copy of it.
    * An empty list is a choice: every optional column hidden — unless the
      spec keeps a `:min`: a choice or site default with fewer columns than
      that is not used, and the next default in line shows instead.
    * Ids no longer in `columns` (a custom field deleted, an extension
      switched off) are skipped when reading and never rewritten by a read;
      when none of a non-empty choice is left, the default shows until the
      user changes something.
    * A change saves the list the user now sees — ids already skipped are
      not carried along.

  ## In a LiveView

      def handle_event(event, params, socket)
          when event in ~w(add_column remove_column reorder_columns reset_columns) do
        {:noreply, TableColumns.handle_event(event, params, socket, spec(), :columns)}
      end

  `handle_event/5` updates the assign and saves for the signed-in user
  (`PhoenixKitWeb.Actor`); with nobody signed in the change lasts for the
  page. A LiveComponent has only the assigns its parent passed, so it needs
  `phoenix_kit_current_scope` (or `phoenix_kit_current_user`) handed in, or
  its choices are never saved.

  A modal with several tables (`sections`) sends a `"section"` param with
  add, remove and reorder — pick the spec by it and pass that. Reset carries
  no section: it resets every table the modal shows, so handle it apart.

  ## Per-column filters

  A column marked `filterable: true` in the spec gets a funnel toggle in
  the modal: it says whether the table shows a filter input for that
  column. Which filters are on is a second list per user, stored as the
  `"column_filters"` field next to `"columns"`; only the choice is kept, not
  what was typed into a filter (a filter value remembered for a week reads
  as an empty table nobody can explain). A spec may set `default_filters`
  (ids) for a user who has not chosen.

      @column_events TableColumns.events(filters: true)

      def mount(_params, _session, socket) do
        user = socket.assigns.phoenix_kit_current_user

        {:ok,
         socket
         |> assign(:columns, TableColumns.load(user, spec()))
         |> assign(:column_filters, TableColumns.load_filters(user, spec()))}
      end

      def handle_event(event, params, socket)
          when event in @column_events do
        {:noreply,
         TableColumns.handle_event(event, params, socket, spec(), :columns,
           filters: :column_filters
         )}
      end

  and the modal gets `filters={@column_filters}`. With `filters:` given,
  `"toggle_column_filter"` updates that assign and Reset puts both lists
  back to their defaults. A filter stays on while its column is hidden; the
  table draws a filter only for a column it shows (`filters_shown/2`).
  """

  require Logger

  alias PhoenixKit.Users.ViewPrefs
  alias PhoenixKitWeb.Actor

  @field "columns"
  @filters_field "column_filters"
  @events ~w(add_column remove_column reorder_columns reset_columns)
  @filter_event "toggle_column_filter"

  @type column :: %{
          required(:id) => String.t(),
          required(:label) => String.t() | (-> String.t()),
          optional(:filterable) => boolean()
        }
  @type spec :: %{
          required(:key) => String.t(),
          required(:columns) => [column()],
          optional(:defaults) => [String.t()],
          optional(:site_default) => (-> [String.t()] | nil),
          optional(:min) => non_neg_integer(),
          optional(:default_filters) => [String.t()]
        }

  @doc """
  The events `handle_event/5` answers. `events(filters: true)` adds
  `"toggle_column_filter"`, for a table with per-column filters.
  """
  @spec events(keyword()) :: [String.t()]
  def events(opts \\ []) do
    if Keyword.get(opts, :filters, false), do: @events ++ [@filter_event], else: @events
  end

  @doc """
  The columns whose filter `user` has on for the table `spec` describes —
  only `filterable` ones. A user who has not chosen gets the spec's
  `default_filters` (none when absent).
  """
  @spec load_filters(ViewPrefs.user(), spec()) :: [String.t()]
  def load_filters(user, spec) do
    user
    |> ViewPrefs.get(spec.key)
    |> Map.get(@filters_field)
    |> resolve_filters(spec)
  end

  @doc """
  The filters a stored choice turns on: the stored list's filterable ids,
  or `default_filters` when nothing is stored. An empty list is a choice.
  """
  @spec resolve_filters(term(), spec()) :: [String.t()]
  def resolve_filters(stored, spec) when is_list(stored), do: filterable(stored, spec)
  def resolve_filters(_stored, spec), do: default_filters(spec)

  @doc "The filters a user who has not chosen has on: the spec's `default_filters`."
  @spec default_filters(spec()) :: [String.t()]
  def default_filters(spec), do: filterable(Map.get(spec, :default_filters) || [], spec)

  @doc "`filters` with `id` turned on or off — when `id` is a filterable column."
  @spec toggle_filter([String.t()], term(), spec()) :: [String.t()]
  def toggle_filter(filters, id, spec) do
    valid = filterable(filters, spec)

    cond do
      id not in filterable_ids(spec) -> valid
      id in valid -> List.delete(valid, id)
      true -> valid ++ [id]
    end
  end

  @doc """
  The filters a table draws: those on whose column is shown, in the order
  the columns are shown.
  """
  @spec filters_shown([String.t()], [String.t()]) :: [String.t()]
  def filters_shown(filters, columns), do: Enum.filter(columns, &(&1 in filters))

  @doc "The columns `user` sees for the table `spec` describes."
  @spec load(ViewPrefs.user(), spec()) :: [String.t()]
  def load(user, spec) do
    user
    |> ViewPrefs.get(spec.key)
    |> Map.get(@field)
    |> resolve(spec)
  end

  @doc """
  The columns a stored choice shows (see the rules in the moduledoc):
  `nil` for no choice, else the stored list.
  """
  @spec resolve(term(), spec()) :: [String.t()]
  def resolve(stored, spec) when is_list(stored) do
    shown = known(stored, spec)

    # A choice with nothing left that the table offers, or fewer columns
    # than the spec keeps, is no usable choice.
    if (shown == [] and stored != []) or below_min?(shown, spec),
      do: default(spec),
      else: shown
  end

  def resolve(_stored, spec), do: default(spec)

  @doc """
  What a user who has not chosen sees: the site's default, read by the
  same rules as a user's choice (an empty one is a choice), else the
  spec's `defaults` (all columns when there are none).
  """
  @spec default(spec()) :: [String.t()]
  def default(spec) do
    builtin = builtin_default(spec)

    case site_default(spec) do
      site when is_list(site) ->
        shown = known(site, spec)
        if (shown == [] and site != []) or below_min?(shown, spec), do: builtin, else: shown

      _ ->
        builtin
    end
  end

  # A spec whose own `defaults` are below its minimum has no usable
  # default — the table would draw fewer columns than it promises — so
  # every column stands in, as it does when there are no defaults at all.
  defp builtin_default(spec) do
    shown = known(Map.get(spec, :defaults) || ids(spec), spec)
    if below_min?(shown, spec), do: known(ids(spec), spec), else: shown
  end

  defp below_min?(shown, spec), do: length(shown) < Map.get(spec, :min, 0)

  defp site_default(spec) do
    case Map.get(spec, :site_default) do
      fun when is_function(fun, 0) -> fun.()
      _ -> nil
    end
  end

  @doc "`current` with `id` added at the end — when it is offered and not shown yet."
  @spec add([String.t()], term(), spec()) :: [String.t()]
  def add(current, id, spec) do
    if is_binary(id) and id in ids(spec) and id not in current, do: current ++ [id], else: current
  end

  @doc "`current` without `id` — unless that would leave fewer than the spec's `:min`."
  @spec remove([String.t()], term(), spec()) :: [String.t()]
  def remove(current, id, spec) do
    if id in current and length(current) > Map.get(spec, :min, 0),
      do: List.delete(current, id),
      else: current
  end

  @doc """
  `current` in the order `ordered` gives. Ids `ordered` names that are not
  shown are ignored; shown ones it leaves out keep their place at the end,
  so a partial or crafted payload can reorder but never drop or add.
  """
  @spec reorder([String.t()], term(), spec()) :: [String.t()]
  def reorder(current, ordered, _spec) when is_list(ordered) do
    moved = ordered |> Enum.filter(&(&1 in current)) |> Enum.uniq()
    moved ++ (current -- moved)
  end

  def reorder(current, _ordered, _spec), do: current

  @doc """
  Applies one of the modal's events (`events/1`) to the list in assign
  `name`, saves it for the signed-in user, and answers the socket.
  Anything else — an unknown event, a malformed param — leaves it alone.

  `opts`: `filters:` names the assign holding the per-column filters (see
  "Per-column filters"). With it, `"toggle_column_filter"` updates that
  list and Reset resets it too; without it the toggle is ignored.
  """
  @spec handle_event(String.t(), map(), Phoenix.LiveView.Socket.t(), spec(), atom(), keyword()) ::
          Phoenix.LiveView.Socket.t()
  def handle_event(event, params, socket, spec, name, opts \\ [])

  def handle_event("reset_columns", _params, socket, spec, name, opts) do
    filters = filters_assign(opts, name)
    fields = if filters, do: [@field, @filters_field], else: [@field]

    case ViewPrefs.delete_fields(Actor.uuid(socket), spec.key, fields) do
      {:ok, _prefs} -> :ok
      {:error, :no_user} -> :ok
      {:error, reason} -> log_failure(spec, reason)
    end

    socket = Phoenix.Component.assign(socket, name, default(spec))

    if filters,
      do: Phoenix.Component.assign(socket, filters, default_filters(spec)),
      else: socket
  end

  def handle_event(@filter_event, %{"column_id" => id}, socket, spec, name, opts) do
    case filters_assign(opts, name) do
      nil ->
        socket

      filters ->
        current = Map.get(socket.assigns, filters) || []

        case toggle_filter(current, id, spec) do
          ^current -> socket
          changed -> save(socket, spec, filters, @filters_field, changed)
        end
    end
  end

  def handle_event(event, params, socket, spec, name, _opts) when event in @events do
    current = Map.get(socket.assigns, name) || []

    case apply_event(event, params, current, spec) do
      ^current -> socket
      changed -> save(socket, spec, name, @field, changed)
    end
  end

  def handle_event(_event, _params, socket, _spec, _name, _opts), do: socket

  # The assign `filters:` names — an atom other than nil/true/false and the
  # columns' own assign; anything else means "no filters".
  defp filters_assign(opts, name) do
    case Keyword.get(opts, :filters) do
      filters when is_atom(filters) and filters not in [nil, true, false] and filters != name ->
        filters

      _ ->
        nil
    end
  end

  defp apply_event("add_column", %{"column_id" => id}, current, spec), do: add(current, id, spec)

  defp apply_event("remove_column", %{"column_id" => id}, current, spec),
    do: remove(current, id, spec)

  defp apply_event("reorder_columns", %{"ordered_ids" => ids}, current, spec),
    do: reorder(current, ids, spec)

  defp apply_event(_event, _params, current, _spec), do: current

  defp save(socket, spec, name, field, list) do
    case ViewPrefs.put(Actor.uuid(socket), spec.key, %{field => list}) do
      {:ok, _prefs} -> :ok
      {:error, :no_user} -> :ok
      {:error, reason} -> log_failure(spec, reason)
    end

    Phoenix.Component.assign(socket, name, list)
  end

  # The reason's shape only: a database error can carry the query's values.
  defp log_failure(spec, reason) do
    Logger.warning("[TableColumns] could not save the columns of #{spec.key}: #{shape(reason)}")
  end

  defp shape(%{__struct__: mod}), do: inspect(mod)
  defp shape(reason) when is_atom(reason), do: inspect(reason)
  defp shape(_reason), do: "an error"

  defp ids(spec), do: Enum.map(spec.columns, & &1.id)

  defp filterable_ids(spec),
    do: for(%{id: id} = c <- spec.columns, Map.get(c, :filterable) == true, do: id)

  defp filterable(list, spec) do
    offered = MapSet.new(filterable_ids(spec))
    list |> Enum.filter(&(is_binary(&1) and MapSet.member?(offered, &1))) |> Enum.uniq()
  end

  defp known(list, spec) do
    offered = MapSet.new(ids(spec))
    list |> Enum.filter(&(is_binary(&1) and MapSet.member?(offered, &1))) |> Enum.uniq()
  end
end
