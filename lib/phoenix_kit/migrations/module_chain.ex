defmodule PhoenixKit.Migrations.ModuleChain do
  @moduledoc """
  Shared plumbing for a feature module's own migration chain (the coordinator a
  module returns from `c:PhoenixKit.Module.migration_module/0`).

  Every module that owns tables keeps its version as a `COMMENT ON TABLE` marker
  on one of them (its `version_table/0`), and every one of them used to carry its
  own copy of the code that reads that marker, validates the prefix and guards an
  `ADD CONSTRAINT`. The copies drifted apart, and the reader is where it matters.

  ## Reading the version

  `migrated_version_runtime/3` (outside a migration: `mix phoenix_kit.update`,
  `mix phoenix_kit.status`, the doctor, runtime checks) and `migrated_version/3`
  (inside a migration, through the migration's repo) answer:

    * **`0`** when the version table is confirmed absent in the prefix;
    * **the marker's number** when the table carries a readable marker;
    * **`:unmarked_version`** (default `0`) when the table exists but its comment
      is missing, foreign or unparsable (so with the default, an existing table
      without a marker also reads `0`: that is the chain's own choice, for chains
      whose version 1 adopts tables core created);
    * **a raise** (`PhoenixKit.Migrations.ModuleChain.UnreadableError`) when the
      catalog could not be read at all: a query error, a raised or thrown
      connection error, an exiting pool, or a result that is not a catalog row.
      A failed read is never `0`.

  Why it never guesses `0`: `0` means "not installed here", and the update task
  answers a `0` by writing a migration that runs the chain from its first version.
  That migration's rollback drops the tables. A reader that turned a failed read
  into `0` (`rescue _ -> 0`) made a transient error into a migration whose rollback
  drops populated tables. Core's `PhoenixKit.Migrations.Modules` already reports a
  raising coordinator as unreadable and writes no migration for it, so raising is
  the safe answer.

  It reads `pg_catalog`, not `information_schema`: the latter lists only the tables
  the current role holds a privilege on, so a role without one read an installed
  schema as "not installed" (0), and the update wrote a migration whose rollback
  drops the tables. `pg_class` lists every table regardless of privileges.

  `fetch_version/4` is the non-raising form, `{:ok, version} | {:error, error}`,
  for a caller that wants to branch on an unreadable catalog itself.

  ### Marker formats

  Two marker formats are in use, and both are supported:

    * a bare number (`'3'`): the default, `marker_prefix: ""`;
    * a namespaced marker (`'crm_schema:3'`): pass `marker_prefix: "crm_schema:"`.
      A comment without that prefix reads as unmarked.

  `:unmarked_version` is also a floor: a table that exists never reads below it,
  so with `unmarked_version: 1` a marker of `'0'` reads as `1` (the table exists,
  so something installed it). Chains whose version 1 adopts tables core created
  earlier keep the default `0`.

  `version_comment/3` builds the matching `COMMENT ON TABLE` statement.

  ## Prefix

  `prefix!/1` resolves the `:prefix` from the opts a coordinator receives (a
  keyword list or a map; core's update task passes a keyword list, some callers a
  map), defaulting to `"public"`, and validates it with
  `PhoenixKit.Migrations.Postgres.Helpers.validate_prefix!/1`: the same rules as
  core's own chain, since the prefix is interpolated into SQL and into index names.
  Those rules are stricter than some module copies (lower case only, and a length
  cap); a prefix they refuse is one core's own install refuses too.

  ## Guarded constraints

  `guarded_constraint/4` wraps an `ALTER TABLE … ADD CONSTRAINT` in a `DO` block
  that runs it only when no constraint of that name exists on that table in that
  schema, so a statement list can be replayed.

  ## Switching a module over

  Replace the module's private `migrated_version_runtime`/`marker_query`/
  `marker_to_version`/`read_version`/`validated_prefix`/`guarded_constraint`
  copies with calls here, keeping the module's public coordinator functions:

      alias PhoenixKit.Migrations.ModuleChain

      @version_table "phoenix_kit_crm_contacts"
      @marker [marker_prefix: "crm_schema:"]

      def migrated_version_runtime(opts \\\\ []),
        do: ModuleChain.migrated_version_runtime(@version_table, opts, @marker)

      def migrated_version(opts \\\\ []),
        do: ModuleChain.migrated_version(@version_table, opts, @marker)

      defp record_version(opts, version),
        do: execute(ModuleChain.version_comment(@version_table, version, [prefix: ModuleChain.prefix!(opts)] ++ @marker))

  Keep the module's marker format and `:unmarked_version` exactly as its copy had
  them (a chain whose unmarked table read as its initial version passes
  `unmarked_version: <initial>`); changing either would re-run or skip versions on
  installs that already carry a marker. The one intended change in behaviour is
  that an unreadable catalog raises instead of answering `0`. Until a module
  switches, its own copy keeps its own behaviour.
  """

  alias PhoenixKit.Migrations.Postgres.Helpers

  @identifier ~r/\A[a-z_][a-z0-9_]*\z/
  @marker_prefix_format ~r/\A[A-Za-z0-9_:.\-]*\z/

  defmodule UnreadableError do
    @moduledoc """
    Raised when a module chain's version marker could not be read: the catalog
    query failed, raised, or the connection exited. The version is unknown, and
    is never reported as `0`.
    """
    defexception [:table, :prefix, :reason]

    @impl true
    def message(%{table: table, prefix: prefix, reason: reason}) do
      "could not read the migration version of #{prefix}.#{table}: " <> describe(reason)
    end

    defp describe(%{__exception__: true} = error), do: Exception.message(error)
    defp describe({:exit, reason}), do: "the connection exited (#{inspect(reason)})"
    defp describe({:throw, value}), do: "the query threw #{inspect(value)}"
    defp describe({:unexpected_result, result}), do: "unexpected result #{inspect(result)}"
    defp describe(other), do: inspect(other)
  end

  @type prefix_source :: String.t() | nil | keyword() | map()
  @type marker_opts :: [marker_prefix: String.t(), unmarked_version: non_neg_integer()]

  @doc """
  The version recorded in a module chain's marker, read through PhoenixKit's
  configured repo (`PhoenixKit.RepoHelper.repo/0`). For use outside a migration.

  `prefix_source` is the schema name, or the coordinator's own opts (a keyword
  list or map with `:prefix`); `nil` or no `:prefix` means `"public"`. Raises
  `PhoenixKit.Migrations.ModuleChain.UnreadableError` when the version cannot be
  read, and `ArgumentError` for an invalid prefix or table name.

  ## Options

    * `:marker_prefix`: the marker's namespace, e.g. `"crm_schema:"`. Default `""`
      (a bare number).
    * `:unmarked_version`: what an existing table without a readable marker reads
      as, and the floor for any table that exists. Default `0`.

  ## Examples

      ModuleChain.migrated_version_runtime("phoenix_kit_crm_contacts", [prefix: "public"],
        marker_prefix: "crm_schema:")
      #=> 11
  """
  @spec migrated_version_runtime(String.t(), prefix_source(), marker_opts()) ::
          non_neg_integer()
  def migrated_version_runtime(table, prefix_source \\ [], opts \\ []) do
    read_version!(PhoenixKit.RepoHelper.repo(), table, prefix_source, opts)
  end

  @doc """
  The same read as `migrated_version_runtime/3`, through the running migration's
  repo (`Ecto.Migration.repo/0`). Migration context only; an unreadable version
  raises and aborts the migration.
  """
  @spec migrated_version(String.t(), prefix_source(), marker_opts()) :: non_neg_integer()
  def migrated_version(table, prefix_source \\ [], opts \\ []) do
    read_version!(Ecto.Migration.repo(), table, prefix_source, opts)
  end

  @doc """
  Reads the version through an explicit `repo`. Raises
  `PhoenixKit.Migrations.ModuleChain.UnreadableError` when it cannot be read.
  See `migrated_version_runtime/3` for the arguments.
  """
  @spec read_version!(module(), String.t(), prefix_source(), marker_opts()) ::
          non_neg_integer()
  def read_version!(repo, table, prefix_source \\ [], opts \\ []) do
    case fetch_version(repo, table, prefix_source, opts) do
      {:ok, version} -> version
      {:error, error} -> raise error
    end
  end

  @doc """
  The non-raising read: `{:ok, version}`, or `{:error, %UnreadableError{}}` when
  the catalog could not be read. An invalid prefix or table name still raises
  `ArgumentError`: that is a programming error, not an unreadable database.
  """
  @spec fetch_version(module(), String.t(), prefix_source(), marker_opts()) ::
          {:ok, non_neg_integer()} | {:error, Exception.t()}
  def fetch_version(repo, table, prefix_source \\ [], opts \\ []) do
    prefix = prefix!(prefix_source)
    table = identifier!(table, "table name")
    marker_prefix = marker_prefix!(opts)
    unmarked = unmarked_version!(opts)

    case query_marker(repo, table, prefix) do
      {:ok, :absent} ->
        {:ok, 0}

      {:ok, {:present, comment}} ->
        {:ok, max(parse_marker(comment, marker_prefix, unmarked), unmarked)}

      {:error, reason} ->
        {:error, %UnreadableError{table: table, prefix: prefix, reason: reason}}
    end
  end

  @doc """
  The `COMMENT ON TABLE` statement that records `version` on `table`, in the
  format the readers here parse. `opts` takes `:prefix` (default `"public"`) and
  `:marker_prefix` (default `""`).

  ## Examples

      iex> PhoenixKit.Migrations.ModuleChain.version_comment("phoenix_kit_crm_contacts", 3,
      ...>   prefix: "public", marker_prefix: "crm_schema:")
      "COMMENT ON TABLE public.phoenix_kit_crm_contacts IS 'crm_schema:3'"
  """
  @spec version_comment(String.t(), non_neg_integer(), keyword()) :: String.t()
  def version_comment(table, version, opts \\ [])
      when is_integer(version) and version >= 0 do
    prefix = prefix!(opts)
    table = identifier!(table, "table name")
    marker_prefix = marker_prefix!(opts)

    "COMMENT ON TABLE #{Helpers.qualify_table(table, prefix)} IS '#{marker_prefix}#{version}'"
  end

  @doc """
  Resolves and validates the schema prefix from what a coordinator received: a
  string, `nil`, or opts (a keyword list or map) with `:prefix`. A missing or
  `nil` prefix is `"public"`. Raises `ArgumentError` for a prefix
  `PhoenixKit.Migrations.Postgres.Helpers.validate_prefix!/1` refuses. In a
  keyword list with more than one `:prefix`, the last one wins.

  ## Examples

      iex> PhoenixKit.Migrations.ModuleChain.prefix!(prefix: "tenant_a")
      "tenant_a"

      iex> PhoenixKit.Migrations.ModuleChain.prefix!(%{})
      "public"
  """
  @spec prefix!(prefix_source()) :: String.t()
  def prefix!(nil), do: "public"
  def prefix!(prefix) when is_binary(prefix), do: validated(prefix)
  # The last `:prefix` wins, as `Enum.into(opts, %{})` (the coordinators' own
  # `with_defaults/2`) resolves a duplicate.
  def prefix!(opts) when is_list(opts) do
    if Keyword.keyword?(opts) do
      prefix!(opts |> Keyword.get_values(:prefix) |> List.last())
    else
      raise ArgumentError,
            "invalid PhoenixKit schema prefix: expected a string, opts or nil, got #{inspect(opts)}"
    end
  end

  def prefix!(%{} = opts), do: prefix!(Map.get(opts, :prefix))

  def prefix!(other) do
    raise ArgumentError,
          "invalid PhoenixKit schema prefix: expected a string, opts or nil, got #{inspect(other)}"
  end

  @doc """
  A replayable `ADD CONSTRAINT`: a `DO` block that runs `add_sql` only when no
  constraint named `constraint_name` exists on `table` in `prefix`. `add_sql` is
  trusted SQL, interpolated as is: the full statement, e.g.
  `"ALTER TABLE public.t ADD CONSTRAINT t_x_fkey FOREIGN KEY (x) REFERENCES public.u(uuid)"`.

  The match is by name, on that table, in that schema: a constraint of the same
  name in another schema does not count.
  """
  @spec guarded_constraint(prefix_source(), String.t(), String.t(), String.t()) :: String.t()
  def guarded_constraint(prefix, table, constraint_name, add_sql) when is_binary(add_sql) do
    prefix = prefix!(prefix)
    table = identifier!(table, "table name")
    constraint_name = identifier!(constraint_name, "constraint name")
    statement = add_sql |> String.trim() |> String.trim_trailing(";")

    """
    DO $pk_guard$
    BEGIN
      IF NOT EXISTS (
        SELECT 1
        FROM pg_catalog.pg_constraint c
        JOIN pg_catalog.pg_class t ON t.oid = c.conrelid
        JOIN pg_catalog.pg_namespace n ON n.oid = t.relnamespace
        WHERE c.conname = '#{constraint_name}'
          AND t.relname = '#{table}'
          AND n.nspname = '#{prefix}'
      ) THEN
        #{statement};
      END IF;
    END
    $pk_guard$
    """
  end

  # ── internals ─────────────────────────────────────────────────────────────

  # One catalog query: no row means the table is absent; a row carries the
  # comment (or NULL). obj_description/2 reads pg_description by pg_class oid.
  @marker_sql """
  SELECT pg_catalog.obj_description(c.oid, 'pg_class')
  FROM pg_catalog.pg_class c
  JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = $1 AND c.relname = $2 AND c.relkind IN ('r', 'p')
  """

  defp query_marker(repo, table, prefix) do
    case repo.query(@marker_sql, [prefix, table], log: false) do
      {:ok, %{rows: []}} ->
        {:ok, :absent}

      {:ok, %{rows: [[comment]]}} when is_binary(comment) or is_nil(comment) ->
        {:ok, {:present, comment}}

      {:ok, other} ->
        {:error, {:unexpected_result, other}}

      {:error, error} ->
        {:error, error}
    end
  rescue
    error -> {:error, error}
  catch
    :exit, reason -> {:error, {:exit, reason}}
    :throw, value -> {:error, {:throw, value}}
  end

  defp parse_marker(comment, marker_prefix, unmarked) when is_binary(comment) do
    with true <- String.starts_with?(comment, marker_prefix),
         {version, ""} when version >= 0 <-
           comment |> String.replace_prefix(marker_prefix, "") |> Integer.parse() do
      version
    else
      _ -> unmarked
    end
  end

  defp parse_marker(_comment, _marker_prefix, unmarked), do: unmarked

  defp validated(prefix) do
    :ok = Helpers.validate_prefix!(prefix)
    prefix
  end

  defp identifier!(name, what) when is_binary(name) do
    if Regex.match?(@identifier, name) and byte_size(name) <= 63 do
      name
    else
      raise ArgumentError, "invalid #{what}: #{inspect(name)}"
    end
  end

  defp identifier!(name, what), do: raise(ArgumentError, "invalid #{what}: #{inspect(name)}")

  defp marker_prefix!(opts) do
    marker_prefix = get_opt(opts, :marker_prefix, "")

    if is_binary(marker_prefix) and Regex.match?(@marker_prefix_format, marker_prefix) do
      marker_prefix
    else
      raise ArgumentError, "invalid :marker_prefix: #{inspect(marker_prefix)}"
    end
  end

  defp unmarked_version!(opts) do
    case get_opt(opts, :unmarked_version, 0) do
      version when is_integer(version) and version >= 0 -> version
      other -> raise ArgumentError, "invalid :unmarked_version: #{inspect(other)}"
    end
  end

  defp get_opt(opts, key, default) when is_list(opts) do
    if Keyword.keyword?(opts), do: Keyword.get(opts, key, default), else: default
  end

  defp get_opt(%{} = opts, key, default), do: Map.get(opts, key, default)
  defp get_opt(_opts, _key, default), do: default
end
