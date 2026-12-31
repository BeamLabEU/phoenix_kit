defmodule PhoenixKitWeb.SortParams do
  @moduledoc """
  The server side of `<.sort_header_cell>`: read a list's sort from the URL,
  validate it against the columns that sort, and toggle it on a header click.

  `<.sort_header_cell>` renders the header and sends `toggle_sort` with
  `%{"by" => field}`; every list LiveView then needs the same three things,
  which each module used to write for itself:

      @sort_fields ~w(name inserted_at status)a

      def handle_params(params, uri, socket) do
        sort = SortParams.parse(params, @sort_fields, default: {:inserted_at, :desc})

        {:noreply,
         socket
         |> assign(:sort, sort)
         |> assign(:uri, uri)
         |> load_rows()}
      end

      def handle_event("toggle_sort", %{"by" => by}, socket) do
        sort = SortParams.toggle(socket.assigns.sort, by, @sort_fields)

        # Merge into the current query, so a search or a page in the URL
        # survives the click.
        query = (URI.parse(socket.assigns.uri).query || "") |> URI.decode_query()

        to =
          Routes.path(
            "/admin/things?" <> URI.encode_query(Map.merge(query, SortParams.to_params(sort)))
          )

        {:noreply, push_patch(socket, to: to)}
      end

  and in the template `<.sort_header_cell field={:name} sort={@sort}>`.

  ## The sort

  A plain map, `%{by: field, dir: :asc | :desc}` — what `sort_header_cell`'s
  `sort` attribute takes.

  ## Fields

  The columns that may sort, as one of:

  - a list of atoms (`~w(name inserted_at)a`): a param matches an atom by its
    name and comes back as the atom. No atom is ever made from a param, so a
    crafted value cannot fill the atom table.
  - a list of strings: comes back as the string (sort keys that are not
    atoms, such as custom-field columns).
  - a map of param to value (`%{"name" => :name, "added" => :inserted_at}`),
    for a URL word that differs from the field.
  - a 1-arity function from the param string to the field, or `nil` when the
    param names no column (`"ext:" <> id` keys whose ids are data).

  A param that names no field is never an error: `parse/3` falls back to the
  default and `toggle/4` leaves the sort as it was.
  """

  @type dir :: :asc | :desc
  @type sort :: %{by: term(), dir: dir()}
  @type fields ::
          [atom()] | [String.t()] | %{optional(String.t()) => term()} | (String.t() -> term())

  @doc """
  The sort a request asks for, from `params[by_key]` and `params[dir_key]`.

  ## Options

  - `:default` — `{field, dir}` (or a bare field, ascending; a tuple field
    is always given as `{field, dir}`) used when the
    param is absent or names no field. Default: the first field of a list or
    map, ascending. A function `fields` needs an explicit default. The
    default is the caller's own and is not checked against `fields`.
  - `:by_key` / `:dir_key` — the param names. Default `"sort_by"` and
    `"sort_dir"`.

  A missing or unknown direction is the default's direction when the field
  is the default's, else `:asc`.

      iex> PhoenixKitWeb.SortParams.parse(%{"sort_by" => "name", "sort_dir" => "desc"}, [:name, :email])
      %{by: :name, dir: :desc}

      iex> PhoenixKitWeb.SortParams.parse(%{"sort_by" => "password"}, [:name, :email], default: {:email, :desc})
      %{by: :email, dir: :desc}
  """
  @spec parse(map() | nil, fields(), keyword()) :: sort()
  def parse(params, fields, opts \\ [])
  def parse(nil, fields, opts), do: parse(%{}, fields, opts)

  def parse(params, fields, opts) when is_map(params) do
    {default_by, default_dir} = default(fields, opts)
    by = field(Map.get(params, Keyword.get(opts, :by_key, "sort_by")), fields, default_by)
    fallback_dir = if by == default_by, do: default_dir, else: :asc

    %{by: by, dir: dir(Map.get(params, Keyword.get(opts, :dir_key, "sort_dir")), fallback_dir)}
  end

  @doc """
  The field `value` names, or `default` when it names none. `value` may be
  the param string or the field itself (an atom held in assigns).

      iex> PhoenixKitWeb.SortParams.field("email", [:name, :email], :name)
      :email

      iex> PhoenixKitWeb.SortParams.field("drop table", [:name, :email], :name)
      :name
  """
  @spec field(term(), fields(), term()) :: term()
  def field(value, fields, default) do
    case lookup(value, fields) do
      {:ok, field} -> field
      :error -> default
    end
  end

  @doc """
  `:asc` or `:desc` from a param (`"asc"`, `"desc"`, either atom); anything
  else is `default`.

      iex> PhoenixKitWeb.SortParams.dir("DESC", :asc)
      :desc
  """
  @spec dir(term(), dir()) :: dir()
  def dir(value, default \\ :asc)
  def dir(dir, _default) when dir in [:asc, :desc], do: dir

  def dir(value, default) when is_binary(value) do
    case value |> String.trim() |> String.downcase() do
      "asc" -> :asc
      "desc" -> :desc
      _ -> default
    end
  end

  def dir(_value, default), do: default

  @doc """
  The sort after a click on the header named `by`: the active column flips
  its direction, another column becomes the sort in its first direction. A
  `by` that names no field leaves the sort unchanged.

  ## Options

  - `:initial_dir` — the first direction of a newly chosen column: `:asc`
    (default), `:desc`, a map of field to direction (dates newest first:
    `%{inserted_at: :desc}`, others `:asc`), or a 1-arity function of the
    field.

      iex> PhoenixKitWeb.SortParams.toggle(%{by: :name, dir: :asc}, "name", [:name, :email])
      %{by: :name, dir: :desc}

      iex> PhoenixKitWeb.SortParams.toggle(%{by: :name, dir: :asc}, "inserted_at", [:name, :inserted_at],
      ...>   initial_dir: %{inserted_at: :desc})
      %{by: :inserted_at, dir: :desc}
  """
  @spec toggle(sort() | nil, term(), fields(), keyword()) :: sort() | nil
  def toggle(sort, by, fields, opts \\ []) do
    case lookup(by, fields) do
      {:ok, field} ->
        if same_field?(sort, field),
          do: %{by: field, dir: flip(dir(sort[:dir], :asc))},
          else: %{by: field, dir: initial_dir(field, Keyword.get(opts, :initial_dir, :asc))}

      :error ->
        sort
    end
  end

  @doc """
  The sort as URL params, the inverse of `parse/3` (same `:by_key` /
  `:dir_key`). Pass a map of fields as `fields:` and the param is the map's
  key for the field; otherwise it is the field's name.

      iex> PhoenixKitWeb.SortParams.to_params(%{by: :name, dir: :desc})
      %{"sort_by" => "name", "sort_dir" => "desc"}
  """
  @spec to_params(sort(), keyword()) :: %{String.t() => String.t()}
  def to_params(%{by: by, dir: dir}, opts \\ []) do
    %{
      Keyword.get(opts, :by_key, "sort_by") => param_for(by, Keyword.get(opts, :fields)),
      Keyword.get(opts, :dir_key, "sort_dir") => Atom.to_string(dir(dir, :asc))
    }
  end

  ## Internals

  defp default(fields, opts) do
    case Keyword.fetch(opts, :default) do
      {:ok, {by, dir}} -> {by, dir(dir, :asc)}
      {:ok, by} -> {by, :asc}
      :error -> {first_field(fields), :asc}
    end
  end

  defp first_field([first | _]), do: first

  defp first_field(%{} = fields) when map_size(fields) > 0,
    do: fields |> Enum.min_by(&elem(&1, 0)) |> elem(1)

  defp first_field(_fields) do
    raise ArgumentError,
          "PhoenixKitWeb.SortParams.parse/3 needs a :default when fields is empty or a function"
  end

  defp lookup(nil, _fields), do: :error

  defp lookup(value, fields) when is_list(fields) do
    case key(value) do
      nil ->
        # Not a name: the field itself, compared as the term it is (a tuple
        # field held in assigns). Comparing keys here would match nil == nil
        # against the first nameless field whatever the value was — a crafted
        # list or map param included.
        if value in fields, do: {:ok, value}, else: :error

      key ->
        case Enum.find(fields, &(key(&1) == key)) do
          nil -> :error
          field -> {:ok, field}
        end
    end
  end

  defp lookup(value, %{} = fields) do
    key = key(value)

    cond do
      key && Map.has_key?(fields, key) -> {:ok, Map.fetch!(fields, key)}
      # The field itself, as held in assigns, or its name (a header that
      # sends `"inserted_at"` for the `"added"` param).
      value in Map.values(fields) -> {:ok, value}
      key -> Enum.find_value(Map.values(fields), :error, &(key(&1) == key && {:ok, &1}))
      true -> :error
    end
  end

  defp lookup(value, fun) when is_function(fun, 1) and is_binary(value) do
    case fun.(value) do
      nil -> :error
      field -> {:ok, field}
    end
  end

  defp lookup(_value, _fields), do: :error

  defp key(value) when is_binary(value), do: value
  defp key(value) when is_atom(value), do: Atom.to_string(value)
  defp key(_value), do: nil

  # An atom sort and its string name are one field; any other term (a
  # function's `{:ext, id}`) is compared as it is.
  defp same_field?(%{by: current}, field),
    do: current == field or (key(field) != nil and key(current) == key(field))

  defp same_field?(_sort, _field), do: false

  defp initial_dir(field, dirs) when is_map(dirs), do: dir(Map.get(dirs, field), :asc)
  defp initial_dir(field, fun) when is_function(fun, 1), do: dir(fun.(field), :asc)
  defp initial_dir(_field, dir), do: dir(dir, :asc)

  defp flip(:asc), do: :desc
  defp flip(:desc), do: :asc

  defp param_for(by, %{} = fields) do
    case Enum.find(fields, fn {_param, field} -> field == by end) do
      {param, _} -> param
      nil -> param_for(by, nil)
    end
  end

  defp param_for(by, _fields) when is_binary(by) or is_atom(by) or is_integer(by),
    do: to_string(by)

  defp param_for(by, _fields) do
    raise ArgumentError,
          "PhoenixKitWeb.SortParams.to_params/2 cannot write #{inspect(by)} as a param; " <>
            "pass fields: %{\"param\" => field}"
  end
end
