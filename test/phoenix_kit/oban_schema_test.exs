defmodule PhoenixKit.ObanSchemaTest do
  @moduledoc """
  The pure half of keeping a host's Oban schema in step with its Oban
  library: what a catalog answer means, which prefixes are checked, the
  migration the updater writes, and the doctor's verdict. The database half —
  a real schema at v13 failing a unique insert, and the generated migration
  fixing it — is `PhoenixKit.Integration.ObanSchemaUpgradeTest`.
  """
  use ExUnit.Case, async: true

  import ExUnit.CaptureIO

  alias Mix.Tasks.PhoenixKit.Doctor
  alias PhoenixKit.ObanSchema

  doctest PhoenixKit.ObanSchema

  describe "classify/2 — the version is the COMMENT on oban_jobs" do
    test "a comment equal to the library's version is current" do
      assert ObanSchema.classify({:comment, "14"}, 14) == {:current, 14}
    end

    test "an older version is behind, naming both versions" do
      assert ObanSchema.classify({:comment, "13"}, 14) == {:behind, 13, 14}
      assert ObanSchema.classify({:comment, "9"}, 14) == {:behind, 9, 14}
    end

    test "a newer version is ahead, never behind" do
      assert ObanSchema.classify({:comment, "15"}, 14) == {:ahead, 15, 14}
    end

    test "no table is its own answer, not version 0" do
      # Oban's migrated_version/1 folds a missing table and a missing comment
      # into 0; "migrate from 0" over tables that exist is the guess this
      # module refuses to make, so the two must stay apart.
      assert ObanSchema.classify(:no_table, 14) == :no_table
      assert ObanSchema.classify({:comment, nil}, 14) == {:unversioned, nil}
    end

    test "∞ is current: Oban reads it as \"never migrate this schema\"" do
      # Oban.Migrations.Postgres.migrated_version/1 returns :infinity for it, and
      # up/1 then migrates nothing — advising a restamp would be harmful.
      assert ObanSchema.classify({:comment, "∞"}, 14) == {:current, :infinity}
      assert ObanSchema.classify({:comment, " ∞ "}, 14) == {:current, :infinity}
      assert ObanSchema.describe({:current, :infinity}) =~ "v∞"
    end

    test "a comment that is not a positive integer is unversioned" do
      for comment <- ["", "0", "v13", "13 rows", "-1", "∞∞"] do
        assert ObanSchema.classify({:comment, comment}, 14) == {:unversioned, comment},
               "expected #{inspect(comment)} to be unversioned"
      end
    end

    test "surrounding whitespace in the comment is tolerated" do
      assert ObanSchema.classify({:comment, " 13\n"}, 14) == {:behind, 13, 14}
    end
  end

  describe "check/2 — the adapter is asked, not assumed" do
    defmodule SQLiteRepo do
      def __adapter__, do: Ecto.Adapters.SQLite3
    end

    defmodule BrokenRepo do
      def __adapter__, do: Ecto.Adapters.Postgres
      def query!(_sql, _params, _opts), do: raise(DBConnection.ConnectionError, "closed")
    end

    test "a repo that is not Postgres is reported and never queried" do
      assert ObanSchema.check(SQLiteRepo, "public") ==
               {:unsupported_adapter, Ecto.Adapters.SQLite3}
    end

    test "an unreachable database is an error value, never a raise" do
      assert {:error, message} = ObanSchema.check(BrokenRepo, "public")
      assert message =~ "closed"
    end
  end

  describe "targets/3 — which schema, on which repo" do
    test "core's prefix on the host repo always comes first" do
      assert ObanSchema.targets(Host, "auth", prefix: "jobs") == [{Host, "auth"}, {Host, "jobs"}]
    end

    test "an Oban config without prefix runs at public, Oban's default" do
      assert ObanSchema.targets(Host, "auth", queues: [default: 10]) ==
               [{Host, "auth"}, {Host, "public"}]

      assert ObanSchema.targets(Host, "public", queues: [default: 10]) == [{Host, "public"}]
    end

    test "Oban's prefix is checked on the repo Oban's config names" do
      assert ObanSchema.targets(Host, "public", repo: Jobs) == [
               {Host, "public"},
               {Jobs, "public"}
             ]

      assert ObanSchema.targets(Host, "auth", repo: Jobs, prefix: "auth") == [
               {Host, "auth"},
               {Jobs, "auth"}
             ]

      assert ObanSchema.targets(Host, "auth", repo: Host, prefix: "auth") == [{Host, "auth"}]
    end

    test "a config that is not a keyword list, or a non-string prefix, adds nothing" do
      assert ObanSchema.targets(Host, "auth", nil) == [{Host, "auth"}]
      assert ObanSchema.targets(Host, "auth", %{prefix: "x"}) == [{Host, "auth"}]
      assert ObanSchema.targets(Host, "auth", prefix: false) == [{Host, "auth"}]
    end

    test "labels name the repo only when it is not the host's" do
      assert ObanSchema.label({Host, "auth"}, Host) == "auth"
      assert ObanSchema.label({Jobs, "auth"}, Host) == "Jobs auth"
    end
  end

  describe "migration_source/4" do
    setup do
      source = ObanSchema.migration_source("MyApp.Repo.Migrations", "auth", 13, 14)
      %{source: source, ast: Code.string_to_quoted!(source)}
    end

    test "is valid Elixir defining a host migration module", %{ast: ast, source: source} do
      assert {:defmodule, _, [{:__aliases__, _, parts}, _]} = ast
      assert parts == [:MyApp, :Repo, :Migrations, :PhoenixKitUpdateOban_auth_V13ToV14]
      assert source =~ "use Ecto.Migration"
    end

    test "up steps to the library's version at the prefix, never creating the schema",
         %{source: source} do
      assert source =~
               ~s|Oban.Migration.up(version: 14, prefix: "auth", create_schema: false)|
    end

    # The file may run on a database that was already at the version (the step
    # is written whatever the developer's own database says), so rolling it back
    # must not take that database below where it was.
    test "down leaves the schema", %{source: source} do
      assert source =~ "def down, do: :ok"
      refute source =~ "Oban.Migration.down"

      multi = ObanSchema.migration_source("MyApp.Repo.Migrations", "public", 11, 14)
      assert multi =~ ~s|Oban.Migration.up(version: 14, prefix: "public", create_schema: false)|
    end

    # A database that lost the comment on oban_jobs (the developer's has it, so
    # the update cannot see it) fails in Oban; the file says what to do.
    test "says what to do when the version comment is lost", %{source: source} do
      assert source =~ "worker_length"
      assert source =~ ~s|COMMENT ON TABLE "auth".oban_jobs IS|
    end

    test "the module name follows the prefix, so two prefixes never collide" do
      public = ObanSchema.migration_source("MyApp.Repo.Migrations", "public", 13, 14)
      assert public =~ "defmodule MyApp.Repo.Migrations.PhoenixKitUpdateObanV13ToV14 do"

      assert ObanSchema.migration_suffix("public", 13, 14) !=
               ObanSchema.migration_suffix("auth", 13, 14)

      # Macro.camelize/1 would fold these pairs into one module name; the
      # prefix goes in verbatim, so every pair stays apart.
      for {a, b} <- [{"x", "_x"}, {"a_1b", "a1b"}, {"a_b", "a__b"}] do
        refute module_of(a) == module_of(b), "#{a} and #{b} collide"
        assert {:defmodule, _, _} = Code.string_to_quoted!(src(a))
      end
    end

    test "a schema name that cannot go into a file or module name is refused" do
      for prefix <- ["jobs\n", "My-Schema", "jobs\"; drop", ""] do
        assert_raise ArgumentError, fn -> src(prefix) end
      end
    end
  end

  describe "write_migration/5" do
    @describetag :tmp_dir

    test "writes the file once and finds it on the next run", %{tmp_dir: dir} do
      assert {:created, path} =
               ObanSchema.write_migration(
                 dir,
                 "MyApp.Repo.Migrations",
                 "public",
                 {13, 14},
                 "20261004120000"
               )

      assert Path.basename(path) == "20261004120000_phoenix_kit_update_oban_v13_to_v14.exs"

      assert File.read!(path) ==
               ObanSchema.migration_source("MyApp.Repo.Migrations", "public", 13, 14)

      # An interrupted update (file written, migrate failed) re-runs: a second
      # copy would carry a duplicate module name, which Ecto refuses outright.
      assert ObanSchema.write_migration(
               dir,
               "MyApp.Repo.Migrations",
               "public",
               {13, 14},
               "20261004130000"
             ) ==
               {:exists, path}

      assert File.ls!(dir) == [Path.basename(path)]
    end

    test "a different step or prefix is a different file", %{tmp_dir: dir} do
      {:created, _} =
        ObanSchema.write_migration(dir, "MyApp.Repo.Migrations", "public", {13, 14}, "1")

      {:created, _} =
        ObanSchema.write_migration(dir, "MyApp.Repo.Migrations", "auth", {13, 14}, "2")

      {:created, _} =
        ObanSchema.write_migration(dir, "MyApp.Repo.Migrations", "public", {14, 15}, "3")

      assert length(File.ls!(dir)) == 3
    end

    test "refuses a schema name it cannot write, before touching the disk", %{tmp_dir: dir} do
      assert_raise ArgumentError, fn ->
        ObanSchema.write_migration(dir, "MyApp.Repo.Migrations", "jobs\n", {13, 14}, "1")
      end

      assert File.ls!(dir) == []
    end

    test "creates the directory when the host has none yet", %{tmp_dir: dir} do
      nested = Path.join(dir, "priv/repo/migrations")

      assert {:created, _} =
               ObanSchema.write_migration(
                 nested,
                 "MyApp.Repo.Migrations",
                 "public",
                 {13, 14},
                 "1"
               )
    end

    test "stepped_to/3 treats prefix: nil as public", %{tmp_dir: dir} do
      path = Path.join(dir, "20261231000001_oban.exs")

      File.write!(path, """
      defmodule MyApp.Repo.Migrations.ObanV14 do
        use Ecto.Migration
        def up, do: Oban.Migration.up(version: 14, prefix: nil)
      end
      """)

      assert ObanSchema.stepped_to(dir, "public", false) == {14, path}
    end
  end

  describe "generatable_prefix?/1" do
    test "plain schema names only — they go into a filename and a module name" do
      assert ObanSchema.generatable_prefix?("public")
      assert ObanSchema.generatable_prefix?("my_app_jobs")
      refute ObanSchema.generatable_prefix?("My-Schema")
      refute ObanSchema.generatable_prefix?("1jobs")
      refute ObanSchema.generatable_prefix?("jobs\"; drop")
      # ^/$ would let a trailing newline through; \\A/\\z do not.
      refute ObanSchema.generatable_prefix?("jobs\n")
      refute ObanSchema.generatable_prefix?("")
    end
  end

  describe "stepped_to/3 — how far the project's own migrations take a prefix" do
    @describetag :tmp_dir

    defp migration(dir, name, body) do
      File.write!(Path.join(dir, name), """
      defmodule MyApp.Repo.Migrations.M#{System.unique_integer([:positive])} do
        use Ecto.Migration
        #{body}
      end
      """)
    end

    test "counts a step the host wrote, at its prefix", %{tmp_dir: dir} do
      migration(dir, "1_oban.exs", "def up, do: Oban.Migration.up(version: 14)")

      migration(
        dir,
        "2_jobs.exs",
        ~s|def up, do: Oban.Migrations.up(version: 15, prefix: "jobs")|
      )

      assert {14, path} = ObanSchema.stepped_to(dir, "public", false)
      assert Path.basename(path) == "1_oban.exs"
      assert {15, _} = ObanSchema.stepped_to(dir, "jobs", false)
      assert ObanSchema.stepped_to(dir, "auth", false) == {0, nil}
    end

    test "counts neither a step with no version nor another library's", %{tmp_dir: dir} do
      # It ran with whatever Oban was installed that day.
      migration(dir, "1_oban.exs", "def up, do: Oban.Migration.up()")
      migration(dir, "2_kit.exs", "def up, do: PhoenixKit.Migration.up(version: 135)")
      migration(dir, "3_old.exs", "def up, do: Oban.Migration.up(version: 12)")
      migration(dir, "4_down.exs", "def down, do: Oban.Migration.down(version: 14)")
      # A rollback that goes up again is not a step.
      migration(dir, "5_undo.exs", "def down, do: Oban.Migration.up(version: 15)")

      assert {12, _} = ObanSchema.stepped_to(dir, "public", false)
    end

    test "counts the installer's note only where asked to", %{tmp_dir: dir} do
      migration(dir, "1_add_phoenix_kit_tables.exs", ObanSchema.install_note("public", 14))

      assert {14, _} = ObanSchema.stepped_to(dir, "public", true)
      assert ObanSchema.stepped_to(dir, "public", false) == {0, nil}
      assert ObanSchema.stepped_to(dir, "auth", true) == {0, nil}
    end

    test "reading a host's migration prints none of its parser warnings", %{tmp_dir: dir} do
      migration(dir, "1_quoted.exs", ~s|def up, do: execute("SELECT 1", :"plain")|)

      output = capture_io(:stderr, fn -> ObanSchema.stepped_to(dir, "public", false) end)
      # Stderr is shared by the whole VM: only this file's warning is looked for.
      refute output =~ "quoted atom"
    end

    test "a directory that is not there steps nothing" do
      assert ObanSchema.stepped_to("no/such/dir", "public", true) == {0, nil}
    end
  end

  describe "boot_warning/3" do
    test "names the versions, the prefix, the consequence and the fix" do
      message = ObanSchema.boot_warning("public", {:behind, 13, 14}, MyApp.JobsRepo)
      # For a repo or a schema name the update writes no file for.
      assert message =~ "MyApp.JobsRepo"
      assert message =~ ~s|Oban.Migration.up(version: 14, prefix: "public", create_schema: false)|
      assert message =~ "schema v13, Oban expects v14"
      assert message =~ ~s(prefix "public")
      assert message =~ "unique job inserts"
      assert message =~ "mix phoenix_kit.update"
    end

    test "says what to check when the version cannot be read" do
      message = ObanSchema.boot_warning("public", {:unversioned, "custom"}, MyApp.Repo)
      assert message =~ ~s(prefix "public")
      assert message =~ "no readable version"
      assert message =~ "version 14"
      assert message =~ "mix phoenix_kit.doctor"
    end
  end

  describe "warn_if_behind/1" do
    test "is silent and returns :ok when no Oban instance runs under that name" do
      assert ObanSchema.warn_if_behind(oban: __MODULE__.NoSuchOban) == :ok
    end
  end

  describe "the doctor's Oban Schema verdict" do
    test "matching the library passes" do
      assert {:pass, detail} = Doctor.oban_schema_verdict([{"public", {:current, 14}}])
      assert detail =~ ~s("public": v14, matches Oban)

      assert {:pass, detail} = Doctor.oban_schema_verdict([{"public", {:current, :infinity}}])
      assert detail =~ "v∞"
    end

    test "behind warns, naming both versions and the command" do
      assert {:warn, detail} = Doctor.oban_schema_verdict([{"public", {:behind, 13, 14}}])
      # Workers that name their states still go in, the kit's own among them.
      assert detail =~ "on Oban's default states"
      assert detail =~ "schema v13, Oban expects v14"
      assert detail =~ "mix phoenix_kit.update"
    end

    test "newer than the library is reported, not warned" do
      assert {:pass, detail} = Doctor.oban_schema_verdict([{"public", {:ahead, 15, 14}}])
      assert detail =~ "newer than this Oban"
    end

    test "one prefix behind warns even when another is current" do
      assert {:warn, detail} =
               Doctor.oban_schema_verdict([
                 {"auth", {:current, 14}},
                 {"public", {:behind, 13, 14}}
               ])

      assert detail =~ ~s("auth": v14)
      assert detail =~ ~s("public": schema v13)
    end

    test "an unreadable version or database warns" do
      assert {:warn, _} = Doctor.oban_schema_verdict([{"public", {:unversioned, nil}}])
      assert {:warn, _} = Doctor.oban_schema_verdict([{"public", {:error, "closed"}}])
    end

    test "no oban_jobs anywhere passes, and a missing table is not listed beside a real one" do
      assert {:pass, detail} = Doctor.oban_schema_verdict([{"public", :no_table}])
      assert detail =~ "No oban_jobs table"

      assert {:pass, detail} =
               Doctor.oban_schema_verdict([{"auth", {:current, 14}}, {"public", :no_table}])

      refute detail =~ "public"
    end
  end

  defp src(prefix), do: ObanSchema.migration_source("MyApp.Repo.Migrations", prefix, 13, 14)

  defp module_of(prefix) do
    {:defmodule, _, [{:__aliases__, _, parts}, _]} = Code.string_to_quoted!(src(prefix))
    parts
  end
end
