defmodule PhoenixKit.Migrations.ModuleChainTest do
  use PhoenixKit.DataCase, async: true

  alias PhoenixKit.Migrations.ModuleChain
  alias PhoenixKit.Migrations.ModuleChain.UnreadableError
  alias PhoenixKit.Test.Repo

  @table "pk_module_chain_probe"
  @schema "pk_module_chain_test"

  defp create_table!(prefix \\ "public", comment \\ nil) do
    Repo.query!("CREATE SCHEMA IF NOT EXISTS #{prefix}")
    Repo.query!("CREATE TABLE #{prefix}.#{@table} (id integer)")
    if comment, do: Repo.query!("COMMENT ON TABLE #{prefix}.#{@table} IS '#{comment}'")
    :ok
  end

  defp read(prefix_source \\ [], opts \\ []),
    do: ModuleChain.read_version!(Repo, @table, prefix_source, opts)

  describe "read_version!/4 against the database" do
    test "an absent table reads as 0" do
      assert read() == 0
      assert ModuleChain.fetch_version(Repo, @table) == {:ok, 0}
    end

    test "a bare-number marker reads as its number" do
      create_table!("public", "7")
      assert read() == 7
    end

    test "a namespaced marker reads as its number" do
      create_table!("public", "probe_schema:4")
      assert read([], marker_prefix: "probe_schema:") == 4
    end

    test "a foreign or missing marker reads as :unmarked_version" do
      create_table!("public", "something else")
      assert read([], marker_prefix: "probe_schema:") == 0
      assert read([], marker_prefix: "probe_schema:", unmarked_version: 1) == 1
    end

    test "malformed namespaced markers read as :unmarked_version" do
      create_table!()

      for marker <- ["probe_schema:", "probe_schema:3x", "probe_schema:-1", "other:3", "3"] do
        Repo.query!("COMMENT ON TABLE public.#{@table} IS '#{marker}'")
        assert read([], marker_prefix: "probe_schema:") == 0, marker
        assert read([], marker_prefix: "probe_schema:", unmarked_version: 2) == 2, marker
      end
    end

    test "an absent table reads 0 whatever :unmarked_version says" do
      assert read([], unmarked_version: 1) == 0
    end

    test "a partitioned table carries a marker too" do
      Repo.query!("CREATE TABLE public.#{@table} (id integer) PARTITION BY RANGE (id)")
      Repo.query!("COMMENT ON TABLE public.#{@table} IS '6'")
      assert read() == 6
    end

    test "a table with no comment at all reads as :unmarked_version" do
      create_table!()
      assert read() == 0
      assert read([], unmarked_version: 1) == 1
    end

    test "an existing table never reads below :unmarked_version" do
      create_table!("public", "0")
      assert read() == 0
      assert read([], unmarked_version: 1) == 1
    end

    test "the prefix selects the schema, from a string, keyword opts or a map" do
      create_table!(@schema, "3")

      assert read(@schema) == 3
      assert read(prefix: @schema) == 3
      assert read(%{prefix: @schema}) == 3
      # The table lives only in the other schema: public has none.
      assert read() == 0
      assert read(prefix: nil) == 0
    end

    @tag :requires_createrole
    test "a role without any privilege on the table still reads the marker" do
      # information_schema.tables lists only tables the role holds a privilege
      # on, which read an installed schema as "not installed" (0).
      create_table!("public", "5")
      role = "pk_module_chain_noprivs"
      Repo.query!("CREATE ROLE #{role} NOLOGIN")
      Repo.query!("REVOKE ALL ON public.#{@table} FROM PUBLIC")
      Repo.query!("SET LOCAL ROLE #{role}")

      %{rows: [[visible]]} =
        Repo.query!(
          "SELECT count(*) FROM information_schema.tables WHERE table_schema = 'public' AND table_name = $1",
          [@table]
        )

      assert visible == 0
      assert read() == 5
    end
  end

  describe "an unreadable catalog is never 0" do
    defmodule ErrorRepo do
      def query(_sql, _params, _opts),
        do:
          {:error,
           %Postgrex.Error{
             postgres: %{code: :insufficient_privilege, message: "permission denied"}
           }}
    end

    defmodule RaisingRepo do
      def query(_sql, _params, _opts),
        do: raise(DBConnection.ConnectionError, "connection not available")
    end

    defmodule ExitingRepo do
      def query(_sql, _params, _opts), do: exit({:shutdown, "owner exited"})
    end

    defmodule ThrowingRepo do
      def query(_sql, _params, _opts), do: throw(:connection_failed)
    end

    # A result that is not a catalog row must not read as a missing marker.
    defmodule OddRowRepo do
      def query(_sql, _params, _opts), do: {:ok, %{rows: [[false]]}}
    end

    defmodule ManyRowsRepo do
      def query(_sql, _params, _opts), do: {:ok, %{rows: [["1"], ["2"]]}}
    end

    test "a query error raises UnreadableError" do
      assert {:error, %UnreadableError{table: @table, prefix: "public"}} =
               ModuleChain.fetch_version(ErrorRepo, @table)

      assert_raise UnreadableError, ~r/could not read the migration version of public\./, fn ->
        ModuleChain.read_version!(ErrorRepo, @table)
      end
    end

    test "a raised connection error raises UnreadableError" do
      assert {:error, %UnreadableError{reason: %DBConnection.ConnectionError{}}} =
               ModuleChain.fetch_version(RaisingRepo, @table, "tenant")

      assert_raise UnreadableError, fn -> ModuleChain.read_version!(RaisingRepo, @table) end
    end

    test "an exiting connection raises UnreadableError" do
      assert {:error, %UnreadableError{reason: {:exit, _}} = error} =
               ModuleChain.fetch_version(ExitingRepo, @table)

      assert Exception.message(error) =~ "connection exited"
    end

    test "a thrown value raises UnreadableError" do
      assert {:error, %UnreadableError{reason: {:throw, :connection_failed}}} =
               ModuleChain.fetch_version(ThrowingRepo, @table)
    end

    test "a result that is not one catalog row raises UnreadableError" do
      for repo <- [OddRowRepo, ManyRowsRepo] do
        assert {:error, %UnreadableError{}} = ModuleChain.fetch_version(repo, @table)
        assert_raise UnreadableError, fn -> ModuleChain.read_version!(repo, @table) end
      end
    end
  end

  describe "argument validation" do
    test "an invalid prefix raises ArgumentError before any query" do
      assert_raise ArgumentError, fn ->
        ModuleChain.fetch_version(ExitingRepoNeverCalled, @table, "bad;prefix")
      end

      assert_raise ArgumentError, fn -> ModuleChain.prefix!(prefix: "Robert'); --") end
      assert_raise ArgumentError, fn -> ModuleChain.prefix!(42) end
    end

    test "an invalid table name or marker option raises ArgumentError" do
      assert_raise ArgumentError, fn -> ModuleChain.fetch_version(Repo, "t'; drop") end

      assert_raise ArgumentError, fn ->
        ModuleChain.fetch_version(Repo, @table, [], marker_prefix: "x'")
      end

      assert_raise ArgumentError, fn ->
        ModuleChain.fetch_version(Repo, @table, [], unmarked_version: -1)
      end
    end
  end

  describe "prefix!/1" do
    test "defaults to public and validates" do
      assert ModuleChain.prefix!(nil) == "public"
      assert ModuleChain.prefix!([]) == "public"
      assert ModuleChain.prefix!(%{prefix: nil}) == "public"
      assert ModuleChain.prefix!(%{prefix: "tenant_a"}) == "tenant_a"
      assert ModuleChain.prefix!("tenant_a") == "tenant_a"
      assert ModuleChain.prefix!(prefix: "public", prefix: "tenant_a") == "tenant_a"
    end
  end

  describe "version_comment/3" do
    test "writes what the reader reads back" do
      sql =
        ModuleChain.version_comment(@table, 9, prefix: @schema, marker_prefix: "probe_schema:")

      assert sql == "COMMENT ON TABLE #{@schema}.#{@table} IS 'probe_schema:9'"

      create_table!(@schema)
      Repo.query!(sql)
      assert read(@schema, marker_prefix: "probe_schema:") == 9
    end

    test "defaults to a bare number in public" do
      assert ModuleChain.version_comment(@table, 2) == "COMMENT ON TABLE public.#{@table} IS '2'"
    end
  end

  describe "guarded_constraint/4" do
    test "adds the constraint once and is replayable" do
      create_table!(@schema)

      sql =
        ModuleChain.guarded_constraint(
          @schema,
          @table,
          "pk_module_chain_probe_id_check",
          "ALTER TABLE #{@schema}.#{@table} ADD CONSTRAINT pk_module_chain_probe_id_check CHECK (id > 0)"
        )

      Repo.query!(sql)
      Repo.query!(sql)

      %{rows: [[count]]} =
        Repo.query!(
          """
          SELECT count(*) FROM pg_constraint c
          JOIN pg_class t ON t.oid = c.conrelid
          JOIN pg_namespace n ON n.oid = t.relnamespace
          WHERE c.conname = $1 AND n.nspname = $2
          """,
          ["pk_module_chain_probe_id_check", @schema]
        )

      assert count == 1
    end

    test "matches by schema: the same name in another schema does not count" do
      sql =
        ModuleChain.guarded_constraint(
          "tenant_a",
          @table,
          "c_name",
          "ALTER TABLE x ADD CONSTRAINT c_name CHECK (true)"
        )

      assert sql =~ "n.nspname = 'tenant_a'"
      assert sql =~ "t.relname = '#{@table}'"
      assert sql =~ "ALTER TABLE x ADD CONSTRAINT c_name CHECK (true);"
      refute sql =~ ";;"

      # A caller passing a `;`-terminated statement does not produce `;;`.
      sql_semi =
        ModuleChain.guarded_constraint(
          "tenant_a",
          @table,
          "c_name",
          "ALTER TABLE x ADD CONSTRAINT c_name CHECK (true); "
        )

      assert sql_semi =~ "ALTER TABLE x ADD CONSTRAINT c_name CHECK (true);"
      refute sql_semi =~ ";;"
    end

    test "refuses non-keyword lists passed to prefix!/1" do
      assert_raise ArgumentError, fn -> ModuleChain.prefix!([:not_a_keyword]) end
    end

    test "refuses identifiers that are not plain names" do
      assert_raise ArgumentError, fn ->
        ModuleChain.guarded_constraint("public", @table, "x'y", "ALTER")
      end

      assert_raise ArgumentError, fn ->
        ModuleChain.guarded_constraint("public", "t-1", "x", "ALTER")
      end
    end
  end
end

defmodule PhoenixKit.Migrations.ModuleChainRuntimeRepoTest do
  # Swaps the application-wide repo, so it must not run beside other tests.
  use ExUnit.Case, async: false

  alias PhoenixKit.Migrations.ModuleChain
  alias PhoenixKit.Migrations.ModuleChain.UnreadableError

  defmodule ErrorRepo do
    def query(_sql, _params, _opts),
      do:
        {:error,
         %Postgrex.Error{postgres: %{code: :insufficient_privilege, message: "permission denied"}}}
  end

  setup do
    previous = Application.fetch_env(:phoenix_kit, :repo)
    Application.put_env(:phoenix_kit, :repo, ErrorRepo)

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:phoenix_kit, :repo, value)
        :error -> Application.delete_env(:phoenix_kit, :repo)
      end
    end)
  end

  test "the runtime reader uses PhoenixKit's configured repo and raises when it cannot read" do
    assert_raise UnreadableError, fn ->
      ModuleChain.migrated_version_runtime("pk_module_chain_probe", prefix: "public")
    end
  end
end
