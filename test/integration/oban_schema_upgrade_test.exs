defmodule PhoenixKit.Integration.ObanSchemaUpgradeTest do
  @moduledoc """
  The behaviour `PhoenixKit.ObanSchema` exists for, on a real database.

  A scratch schema is migrated to Oban's schema version 13 — what a host keeps
  when it moves to an Oban whose library expects 14 without migrating. A
  unique insert through an Oban instance on that schema fails exactly as on
  such a host; the migration the updater generates is then applied the way
  `mix ecto.migrate` applies it (`Ecto.Migrator`, inside its DDL transaction),
  and the same insert goes through.

  ## Why sandbox `:auto` mode

  Same reason as `PhoenixKit.Integration.PrefixMigrationTest`: the migrator
  runs in its own process with its own connections, so a sandbox checkout
  cannot cover it — and inside a sandbox transaction Postgres refuses to use
  an enum value added by `ALTER TYPE ... ADD VALUE` in that same transaction,
  which is exactly the value this test needs. `async: false`, so the flip runs
  after every async test has finished.
  """

  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias Ecto.Adapters.SQL.Sandbox
  alias Ecto.Migration.Runner
  alias PhoenixKit.Jobs.PruneWorker
  alias PhoenixKit.Jobs.SweepWorker
  alias PhoenixKit.Migrations.Postgres
  alias PhoenixKit.Modules.Storage.AnnotationThumbnailJob
  alias PhoenixKit.Modules.Storage.ApplyImageEditJob
  alias PhoenixKit.Modules.Storage.ProcessFileJob
  alias PhoenixKit.Modules.Storage.Workers.BucketLogPruneWorker
  alias PhoenixKit.Modules.Storage.Workers.PurgeLibraryJob
  alias PhoenixKit.Notifications.DeliveryWorker
  alias PhoenixKit.ObanSchema
  alias PhoenixKit.Test.Repo

  @moduletag :integration
  @moduletag :tmp_dir

  # Scratch schemas: one left at Oban v13, one at the library's version, one
  # with no Oban tables at all. Every test gets names of its own (`setup`): a
  # schema dropped and made again under one name has a new enum type, while a
  # pooled connection still holds the insert it prepared for the old one.
  # Plain names, so the generated file is too.

  @migrated_at 13

  defmodule ObanToV13 do
    @moduledoc false
    use Ecto.Migration

    def change do
      Oban.Migration.up(prefix: prefix(), version: 13, create_schema: false)
    end
  end

  defmodule ObanToCurrent do
    @moduledoc false
    use Ecto.Migration

    def change, do: Oban.Migration.up(prefix: prefix(), create_schema: false)
  end

  # Another repo module on the same database — enough for "Oban runs on a
  # repo other than the host's": what matters is the module identity.
  defmodule OtherRepo do
    @moduledoc false
    defdelegate __adapter__, to: PhoenixKit.Test.Repo
    defdelegate query!(sql, params, opts), to: PhoenixKit.Test.Repo

    # A test points `priv` at migrations of its own.
    def config do
      config = Repo.config()

      case Process.get(__MODULE__) do
        nil -> config
        priv -> Keyword.put(config, :priv, priv)
      end
    end
  end

  defmodule UniqueWorker do
    @moduledoc false
    use Oban.Worker, queue: :default, unique: [period: 60]

    @impl Oban.Worker
    def perform(_job), do: :ok
  end

  defmodule PlainWorker do
    @moduledoc false
    use Oban.Worker, queue: :default

    @impl Oban.Worker
    def perform(_job), do: :ok
  end

  setup do
    n = System.unique_integer([:positive])
    behind = "pk_oban_v13_probe_#{n}"
    current = "pk_oban_cur_probe_#{n}"
    empty = "pk_oban_none_probe_#{n}"

    Sandbox.mode(Repo, :auto)

    on_exit(fn ->
      try do
        for schema <- [behind, current, empty] do
          Repo.query!("DROP SCHEMA IF EXISTS #{schema} CASCADE")
        end
      after
        Sandbox.mode(Repo, :manual)
      end
    end)

    for schema <- [behind, current, empty] do
      Repo.query!("DROP SCHEMA IF EXISTS #{schema} CASCADE")
      Repo.query!("CREATE SCHEMA #{schema}")
    end

    # A host's v13 schema was built by an older Oban, whose V01 created the
    # enum without 'suspended' (V09 adds 'cancelled'). The installed Oban's own
    # V01 creates it WITH 'suspended', so migrating a fresh schema "to 13" with
    # today's library would not reproduce anything. V01 skips creating the type
    # when one exists, so give it the old shape first.
    Repo.query!("""
    CREATE TYPE #{behind}.oban_job_state AS ENUM
      ('available', 'scheduled', 'executing', 'retryable', 'completed', 'discarded')
    """)

    run_change(ObanToV13, behind)
    run_change(ObanToCurrent, current)

    expected = Oban.Migration.current_version(repo: Repo)

    # The scenario only exists while the library is past 13; on an Oban where
    # it is not, this suite has nothing to reproduce and says so loudly.
    assert expected > @migrated_at,
           "Oban #{Application.spec(:oban, :vsn)} expects schema v#{expected}; " <>
             "this test needs a library past v#{@migrated_at}"

    %{expected: expected, behind: behind, current: current, empty: empty}
  end

  describe "detection — per prefix, read from the comment on oban_jobs" do
    test "each prefix reports its own version", %{
      behind: behind,
      current: current,
      empty: empty,
      expected: expected
    } do
      assert ObanSchema.check(Repo, behind) == {:behind, @migrated_at, expected}
      assert ObanSchema.check(Repo, current) == {:current, expected}
      assert ObanSchema.check(Repo, empty) == :no_table
      assert ObanSchema.check(Repo, "pk_oban_no_such_schema") == :no_table
    end

    test "the version is the table comment, nothing else", %{current: current, expected: expected} do
      Repo.query!("COMMENT ON TABLE #{current}.oban_jobs IS NULL")
      assert ObanSchema.check(Repo, current) == {:unversioned, nil}

      Repo.query!("COMMENT ON TABLE #{current}.oban_jobs IS '#{expected + 1}'")
      assert ObanSchema.check(Repo, current) == {:ahead, expected + 1, expected}

      Repo.query!("COMMENT ON TABLE #{current}.oban_jobs IS '#{@migrated_at}'")
      assert ObanSchema.check(Repo, current) == {:behind, @migrated_at, expected}
    end
  end

  describe "a schema behind the library" do
    # The kit's own unique workers name their states, so their jobs go in on a
    # schema that has not been migrated yet.
    test "still takes the kit's unique jobs", %{behind: behind} do
      oban = start_oban(behind)
      uuid = Ecto.UUID.generate()

      for changeset <- [
            DeliveryWorker.new(%{
              source_uuid: uuid,
              recipient_uuid: uuid,
              channel: "email"
            }),
            SweepWorker.new(%{}),
            PruneWorker.new(%{}),
            PurgeLibraryJob.new(%{library_uuid: uuid}),
            BucketLogPruneWorker.new(%{}),
            ProcessFileJob.new(%{file_uuid: uuid, filename: "a.jpg"}),
            AnnotationThumbnailJob.new(%{file_uuid: uuid}),
            ApplyImageEditJob.new(%{
              file_uuid: uuid,
              mode: "apply",
              nonce: uuid
            })
          ] do
        assert {:ok, %Oban.Job{}} = Oban.insert(oban, changeset)
      end
    end

    test "fails a unique insert on default states, and a cron-style batch with it", %{
      behind: behind
    } do
      oban = start_oban(behind)

      # The plain insert works — the schema is not broken, only behind.
      assert {:ok, %Oban.Job{}} = Oban.insert(oban, PlainWorker.new(%{}))

      error =
        assert_raise Postgrex.Error, fn -> Oban.insert(oban, UniqueWorker.new(%{})) end

      assert Exception.message(error) =~
               ~s(invalid input value for enum #{behind}.oban_job_state: "suspended")

      # Only uniqueness that looks in `suspended` fails: Oban's default states,
      # the `:incomplete` group and `Oban.Job.states()` all include it; an
      # explicit list without it does not.
      assert {:ok, %Oban.Job{}} =
               Oban.insert(oban, PlainWorker.new(%{}, unique: [states: [:available, :scheduled]]))

      for states <- [:incomplete, Oban.Job.states() -- [:completed, :cancelled, :discarded]] do
        assert_raise Postgrex.Error, fn ->
          Oban.insert(oban, PlainWorker.new(%{states: inspect(states)}, unique: [states: states]))
        end
      end

      # Oban.Cron inserts one minute's jobs in a single transaction with
      # `Oban.insert!`: the unique one takes every other job down with it.
      before = count_jobs(behind)

      # Inside the outer transaction Oban's own insert transaction is nested,
      # so the failed query surfaces as `{:error, :rollback}` and `insert!`
      # raises that — the `RuntimeError :rollback` Oban.Cron dies with.
      batch =
        try do
          Repo.transaction(fn ->
            Oban.insert!(oban, PlainWorker.new(%{batch: true}))
            Oban.insert!(oban, UniqueWorker.new(%{batch: true}))
          end)
        rescue
          exception -> {:raised, exception}
        end

      assert {:raised, %RuntimeError{} = exception} = batch
      assert Exception.message(exception) =~ "rollback"
      assert count_jobs(behind) == before
    end

    test "is named at boot by the running instance's own repo and prefix", %{
      behind: behind,
      current: current
    } do
      oban = start_oban(behind)
      log = capture_log(fn -> assert ObanSchema.warn_if_behind(oban: oban) == :ok end)

      assert log =~ "Oban schema v13, Oban expects v"
      assert log =~ ~s(prefix "#{behind}")
      assert log =~ "mix phoenix_kit.update"

      on_current = start_oban(current)
      assert capture_log(fn -> ObanSchema.warn_if_behind(oban: on_current) end) == ""
    end
  end

  describe "the generated migration, as mix phoenix_kit.update writes it" do
    test "core current and Oban behind: written once, applied, and unique inserts work",
         %{behind: behind, current: current, empty: empty, tmp_dir: dir, expected: expected} do
      # The host case: PhoenixKit's own chain has nothing to do, so no core
      # update migration is generated — the Oban step must not depend on one.
      assert Postgres.migrated_version_runtime(%{prefix: "public", escaped_prefix: "public"}) ==
               Postgres.current_version()

      targets = [{Repo, current}, {Repo, behind}, {Repo, empty}]
      timestamp = fn index -> "2026100412000#{index}" end

      staged = ObanSchema.stage(Repo, targets, dir, timestamp)

      assert [
               %{prefix: ^current, status: {:current, ^expected}, file: {:created, current_file}},
               %{prefix: ^behind, status: {:behind, 13, ^expected}, file: {:created, path}},
               %{prefix: ^empty, status: :no_table, file: nil}
             ] = staged

      assert Path.basename(path) ==
               "20261004120001_phoenix_kit_update_oban_#{behind}_v13_to_v#{expected}.exs"

      source = File.read!(path)

      assert source =~
               "defmodule PhoenixKit.Test.Repo.Migrations.PhoenixKitUpdateOban_#{behind}_V13ToV#{expected} do"

      assert source =~
               ~s|Oban.Migration.up(version: #{expected}, prefix: "#{behind}", create_schema: false)|

      assert source =~ "def down, do: :ok"

      # A second run before the migration is applied finds the same file.
      assert [%{file: nil}, %{file: {:exists, ^path}}, _] =
               ObanSchema.stage(Repo, targets, dir, timestamp)

      files = Enum.sort([Path.basename(current_file), Path.basename(path)])
      assert Enum.sort(File.ls!(dir)) == files

      [{migration, _}] = Code.compile_file(path)
      version = path |> Path.basename() |> String.split("_") |> hd() |> String.to_integer()

      # Ecto.Migrator wraps the migration in its DDL transaction, exactly as
      # `mix ecto.migrate` does; `prefix:` keeps its bookkeeping table inside
      # the scratch schema.
      assert :ok = Ecto.Migrator.up(Repo, version, migration, prefix: behind, log: false)
      assert ObanSchema.check(Repo, behind) == {:current, expected}

      oban = start_oban(behind)
      assert {:ok, %Oban.Job{id: id}} = Oban.insert(oban, UniqueWorker.new(%{}))
      assert {:ok, %Oban.Job{id: ^id, conflict?: true}} = Oban.insert(oban, UniqueWorker.new(%{}))

      # Applied: nothing more to write.
      assert [%{file: nil}, %{status: {:current, ^expected}, file: nil}, _] =
               ObanSchema.stage(Repo, targets, dir, timestamp)

      assert Enum.sort(File.ls!(dir)) == files

      # Down leaves the schema: this database may have been there before.
      assert :ok = Ecto.Migrator.down(Repo, version, migration, prefix: behind, log: false)
      assert ObanSchema.check(Repo, behind) == {:current, expected}
    end

    test "written from a database already there, it steps up one that is behind",
         %{behind: behind, current: current, tmp_dir: dir, expected: expected} do
      # The developer's database is current (a fresh one), production's is not.
      assert [%{file: {:created, path}}] =
               ObanSchema.stage(Repo, [{Repo, current}], dir, fn _ -> "20261004140000" end)

      source =
        path
        |> File.read!()
        |> String.replace(~s("#{current}"), ~s("#{behind}"))
        |> String.replace("_#{current}_", "_#{behind}_")

      [{migration, _}] = Code.compile_string(source)

      assert :ok =
               Ecto.Migrator.up(Repo, 20_261_004_140_000, migration, prefix: behind, log: false)

      assert ObanSchema.check(Repo, behind) == {:current, expected}
    end

    # A deploy (`--migrate-only`) writes only what its own database needs: a file
    # for a database already there would be written again on every deploy.
    test "without write_current, a database already there gets no file", %{
      behind: behind,
      current: current,
      tmp_dir: dir
    } do
      assert [%{file: :not_written}] =
               ObanSchema.stage(Repo, [{Repo, current}], dir, fn _ -> "1" end,
                 write_current: false
               )

      assert File.ls!(dir) == []

      assert [%{status: {:behind, 13, _}, file: {:created, _}}] =
               ObanSchema.stage(Repo, [{Repo, behind}], dir, fn _ -> "2" end,
                 write_current: false
               )
    end

    test "nothing is written where the project steps the prefix up by hand",
         %{current: current, tmp_dir: dir, expected: expected} do
      File.write!(Path.join(dir, "1_oban.exs"), """
      defmodule MyApp.Repo.Migrations.Oban do
        use Ecto.Migration
        def up, do: Oban.Migration.up(version: #{expected}, prefix: "#{current}")
      end
      """)

      assert [%{file: nil}] = ObanSchema.stage(Repo, [{Repo, current}], dir, fn _ -> "2" end)
      assert File.ls!(dir) == ["1_oban.exs"]
    end

    test "a fresh install, noted by the installer, gets no step",
         %{current: current, tmp_dir: dir, expected: expected} do
      File.write!(Path.join(dir, "1_add_phoenix_kit_tables.exs"), """
      defmodule MyApp.Repo.Migrations.AddPhoenixKitTables do
        use Ecto.Migration
        #{ObanSchema.install_note(current, expected)}
      end
      """)

      assert [%{file: nil}] = ObanSchema.stage(Repo, [{Repo, current}], dir, fn _ -> "2" end)
      assert File.ls!(dir) == ["1_add_phoenix_kit_tables.exs"]
    end

    test "nothing is written for a prefix with no Oban tables", %{empty: empty, tmp_dir: dir} do
      staged = ObanSchema.stage(Repo, [{Repo, empty}], dir, fn _ -> "1" end)

      assert Enum.all?(staged, &is_nil(&1.file))
      assert File.ls!(dir) == []
    end

    test "Oban on another repo: checked there, but no file is written for it",
         %{behind: behind, tmp_dir: dir, expected: expected} do
      # The host's Oban config names `repo: OtherRepo` (not the first of
      # :ecto_repos). The behind schema is found on that repo — and a file in
      # the host repo's migrations would run against the host repo's
      # database, so none is written.
      assert [{Repo, "public"}, {OtherRepo, ^behind}] =
               targets = ObanSchema.targets(Repo, "public", repo: OtherRepo, prefix: behind)

      assert [
               %{repo: Repo, prefix: "public", file: {:created, own}},
               %{repo: OtherRepo, status: {:behind, 13, ^expected}, file: :other_repo}
             ] = ObanSchema.stage(Repo, targets, dir, fn _ -> "1" end)

      # The host's own schema gets its step; the other repo's gets no file.
      assert File.ls!(dir) == [Path.basename(own)]

      assert [{"public", _}, {label, {:behind, 13, ^expected}}] =
               ObanSchema.check_all(Repo, targets)

      assert label == "#{inspect(OtherRepo)} #{behind}"
    end

    test "Oban on another repo, at version 14: told when its migrations have no step",
         %{current: current, tmp_dir: dir, expected: expected} do
      migrations = Path.join(dir, "other/migrations")
      File.mkdir_p!(migrations)

      # `Ecto.Migrator.migrations_path/1` starts at the application's directory.
      ups = Enum.map(tl(Path.split(Application.app_dir(:phoenix_kit))), fn _ -> ".." end)
      Process.put(OtherRepo, Path.join(ups ++ tl(Path.split(Path.join(dir, "other")))))

      stage = fn ->
        ObanSchema.stage(Repo, [{OtherRepo, current}], Path.join(dir, "host"), fn _ -> "1" end)
      end

      assert [%{status: {:current, ^expected}, file: :other_repo}] = stage.()

      File.write!(Path.join(migrations, "1_oban.exs"), """
      defmodule MyApp.JobsRepo.Migrations.Oban do
        use Ecto.Migration
        def up, do: Oban.Migration.up(version: #{expected}, prefix: "#{current}")
      end
      """)

      assert [%{file: nil}] = stage.()
    end
  end

  describe "the boot check" do
    # Jobs are being lost, so it is an error and not a warning.
    test "the supervisor's delayed Oban check names a schema behind the library", %{
      behind: behind
    } do
      oban = start_oban(behind)

      log =
        capture_log([level: :error], fn ->
          assert PhoenixKit.Supervisor.oban_boot_checks(delay: 0, oban: oban) == :ok
        end)

      assert log =~ "Oban schema v13, Oban expects v"
    end

    test "reports a schema whose version cannot be read", %{behind: behind} do
      Repo.query!("COMMENT ON TABLE #{behind}.oban_jobs IS NULL")
      oban = start_oban(behind)

      log =
        capture_log([level: :error], fn ->
          assert ObanSchema.warn_if_behind(oban: oban) == :ok
        end)

      assert log =~ "no readable version"
    end

    test "the full child list runs that check" do
      previous = Application.get_env(:phoenix_kit, :update_mode)
      Application.put_env(:phoenix_kit, :update_mode, false)

      on_exit(fn ->
        if is_nil(previous),
          do: Application.delete_env(:phoenix_kit, :update_mode),
          else: Application.put_env(:phoenix_kit, :update_mode, previous)
      end)

      {:ok, {_flags, children}} = PhoenixKit.Supervisor.init([])
      check = Enum.find(children, &(&1.id == :oban_queue_check))

      assert check.start == {Task, :start_link, [PhoenixKit.Supervisor, :oban_boot_checks, []]}
    end
  end

  defp run_change(module, prefix) do
    Runner.run(Repo, Repo.config(), 0, module, :forward, :change, :up, prefix: prefix, log: false)
  end

  # Inserts run in the calling process: no queues, plugins, stager or peer —
  # nothing else touches the database — and `testing: :disabled`, so Oban does
  # not refuse to start on an outdated schema the way a test mode would.
  defp start_oban(prefix) do
    name = Module.concat(__MODULE__, "Oban#{System.unique_integer([:positive])}")

    start_supervised!(
      {Oban,
       name: name,
       repo: Repo,
       prefix: prefix,
       testing: :disabled,
       queues: false,
       plugins: false,
       peer: false,
       stager: false,
       notifier: Oban.Notifiers.Isolated},
      id: name
    )

    name
  end

  defp count_jobs(prefix) do
    %{rows: [[count]]} = Repo.query!("SELECT count(*) FROM #{prefix}.oban_jobs")
    count
  end
end
