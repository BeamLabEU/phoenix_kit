defmodule Mix.Tasks.PhoenixKit.Update.MigrateOnlyTest do
  @moduledoc """
  `mix phoenix_kit.update --migrate-only`: every database step with only the
  repo started. The steps are injected, so these tests observe the order and
  that the application itself is never started.
  """
  use ExUnit.Case, async: false

  import ExUnit.CaptureIO

  alias Mix.Tasks.PhoenixKit.Update
  alias PhoenixKit.Migrations.Postgres, as: MigrationsPostgres

  defp steps(test_pid, status) do
    %{
      app_config: fn -> send(test_pid, {:step, :app_config}) end,
      with_repo: fn fun ->
        send(test_pid, {:step, :repo_started})
        result = fun.()
        send(test_pid, {:step, :repo_stopped})
        result
      end,
      installation_status: fn prefix ->
        send(test_pid, {:step, {:status, prefix}})
        status
      end,
      core_migration: fn status, _prefix -> send(test_pid, {:step, {:core, status}}) end,
      stage_oban: fn _prefix ->
        send(test_pid, {:step, :stage_oban})
        []
      end,
      migrate: fn -> send(test_pid, {:step, :migrate}) end,
      verify_core: fn prefix -> send(test_pid, {:step, {:verify_core, prefix}}) end,
      verify_oban: fn _ -> send(test_pid, {:step, :verify_oban}) end,
      modules: fn _ -> send(test_pid, {:step, :modules}) end,
      deletions_notice: fn _prefix -> send(test_pid, {:step, :deletions_notice}) end
    }
  end

  defp steps_run(acc \\ []) do
    receive do
      {:step, name} -> steps_run([name | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  test "a module left unmigrated fails the task, after the repo is stopped" do
    floor = MigrationsPostgres.minimum_version()

    steps =
      Map.put(steps(self(), {:current_version, floor}), :modules, fn _ ->
        send(self(), {:step, :modules})
        {:module_failures, ["Shop"]}
      end)

    capture_io(fn ->
      error =
        assert_raise Mix.Error, fn ->
          Update.run_migrate_only_update([prefix: "public"], steps)
        end

      assert error.message =~ "Not migrated: Shop"
    end)

    assert List.last(steps_run()) == :repo_stopped
  end

  test "runs core, Oban and module migrations inside the repo, never app.start" do
    floor = MigrationsPostgres.minimum_version()
    status = {:current_version, floor}

    capture_io(fn ->
      Update.run_migrate_only_update([prefix: "public"], steps(self(), status))
    end)

    assert steps_run() == [
             :app_config,
             :repo_started,
             {:status, "public"},
             {:core, status},
             :stage_oban,
             :migrate,
             {:verify_core, "public"},
             :verify_oban,
             :modules,
             :deletions_notice,
             :repo_stopped
           ]
  end

  test "a core migration the migrator did not apply fails the run" do
    floor = MigrationsPostgres.minimum_version()
    behind = MigrationsPostgres.current_version() - 1

    steps =
      Map.put(steps(self(), {:current_version, floor}), :verify_core, fn prefix ->
        Update.verify_core_migrated({:current_version, behind}, prefix)
      end)

    error =
      assert_raise Mix.Error, fn ->
        capture_io(fn -> Update.run_migrate_only_update([prefix: "public"], steps) end)
      end

    assert error.message =~ "was not verified"
    # nothing after the failed check runs, and no success line is printed
    refute_received {:step, :modules}
  end

  describe "verify_core_migrated/2" do
    test "passes at the current version and reports it" do
      current = MigrationsPostgres.current_version()

      assert capture_io(fn ->
               Update.verify_core_migrated({:current_version, current}, "public")
             end) =~ "migrated"
    end

    test "raises below the current version, or on any other status" do
      current = MigrationsPostgres.current_version()

      for status <- [
            {:current_version, current - 1},
            {:not_installed},
            {:unknown_version},
            {:unreachable, :econnrefused}
          ] do
        assert_raise Mix.Error, ~r/not verified at "public"/, fn ->
          Update.verify_core_migrated(status, "public")
        end
      end
    end
  end

  test "below the floor it refuses before writing anything" do
    floor = MigrationsPostgres.minimum_version()

    assert_raise Mix.Error, ~r/below this release's floor/, fn ->
      capture_io(fn ->
        Update.run_migrate_only_update(
          [prefix: "public"],
          steps(self(), {:current_version, floor - 1})
        )
      end)
    end

    assert steps_run() == [:app_config, :repo_started, {:status, "public"}]
  end

  describe "the core step-up file" do
    setup do
      dir = Path.join(System.tmp_dir!(), "pk_migrate_only_#{System.unique_integer([:positive])}")
      File.mkdir_p!(dir)
      on_exit(fn -> File.rm_rf!(dir) end)
      {:ok, dir: dir}
    end

    # The suite's first `:ecto_repos` entry is `PhoenixKit.Test.Repo`, whose
    # `:priv` is test/support/postgres (config/test.exs): the file goes where
    # `ecto.migrate -r` reads that repo's migrations, not to a hardcoded
    # priv/repo/migrations it never scans.
    @repo_dir "test/support/postgres/migrations"

    test "is written from the database's version into the repo's own migrations dir",
         %{dir: dir} do
      target = MigrationsPostgres.current_version()

      capture_io(fn ->
        File.cd!(dir, fn ->
          Update.write_core_migration_file({:current_version, 230}, "public")
        end)
      end)

      refute File.exists?(Path.join(dir, "priv/repo/migrations"))
      [file] = File.ls!(Path.join(dir, @repo_dir))
      assert file =~ "_phoenix_kit_update_v230_to_v#{target}.exs"

      content = File.read!(Path.join([dir, @repo_dir, file]))
      assert content =~ "PhoenixKit.Migrations.up_to!(#{target}"
      assert {:ok, _} = Code.string_to_quoted(content)

      # a second run reuses it
      capture_io(fn ->
        File.cd!(dir, fn ->
          Update.write_core_migration_file({:current_version, 230}, "public")
        end)
      end)

      assert length(File.ls!(Path.join(dir, @repo_dir))) == 1
    end

    test "one an earlier release left in priv/repo/migrations is not the file this repo runs",
         %{dir: dir} do
      target = MigrationsPostgres.current_version()
      old_dir = Path.join(dir, "priv/repo/migrations")
      File.mkdir_p!(old_dir)

      File.write!(
        Path.join(old_dir, "20260101000000_phoenix_kit_update_v230_to_v#{target}.exs"),
        ""
      )

      capture_io(fn ->
        File.cd!(dir, fn ->
          Update.write_core_migration_file({:current_version, 230}, "public")
        end)
      end)

      # The empty file stays where it was. The repo's own directory gets the step-up.
      assert File.read!(
               Path.join(old_dir, "20260101000000_phoenix_kit_update_v230_to_v#{target}.exs")
             ) ==
               ""

      [file] = File.ls!(Path.join(dir, @repo_dir))
      assert file =~ "_phoenix_kit_update_v230_to_v#{target}.exs"

      assert File.read!(Path.join([dir, @repo_dir, file])) =~
               "PhoenixKit.Migrations.up_to!(#{target}"
    end

    test "a step-up already in the repo's migrations dir is reused", %{dir: dir} do
      target = MigrationsPostgres.current_version()
      repo_dir = Path.join(dir, @repo_dir)
      File.mkdir_p!(repo_dir)
      name = "20260101000000_phoenix_kit_update_v230_to_v#{target}.exs"
      File.write!(Path.join(repo_dir, name), "")

      out =
        capture_io(fn ->
          File.cd!(dir, fn ->
            Update.write_core_migration_file({:current_version, 230}, "public")
          end)
        end)

      assert out =~ "already exists"
      assert File.ls!(repo_dir) == [name]
      assert File.read!(Path.join(repo_dir, name)) == ""
    end

    test "the configured repo wins over the first ecto repo" do
      assert Update.choose_host_repo(PhoenixKit.Configured, [
               PhoenixKit.First,
               PhoenixKit.Configured
             ]) ==
               PhoenixKit.Configured

      assert Update.choose_host_repo(nil, [PhoenixKit.First, PhoenixKit.Configured]) ==
               PhoenixKit.First

      assert Update.choose_host_repo(nil, []) == nil
    end

    test "nothing to write when current", %{dir: dir} do
      current = MigrationsPostgres.current_version()

      out =
        capture_io(fn ->
          File.cd!(dir, fn ->
            Update.write_core_migration_file({:current_version, current}, "public")
          end)
        end)

      assert out =~ "already up to date"
      refute File.exists?(Path.join(dir, "priv/repo/migrations"))
    end

    test "nothing to write, and a warning, when the database is ahead of this code",
         %{dir: dir} do
      ahead = MigrationsPostgres.current_version() + 1

      out =
        capture_io(fn ->
          File.cd!(dir, fn ->
            Update.write_core_migration_file({:current_version, ahead}, "public")
          end)
        end)

      assert out =~ "ahead of this release"
      refute out =~ "already up to date"
      refute File.exists?(Path.join(dir, "priv/repo/migrations"))
    end

    test "not installed is refused" do
      assert_raise Mix.Error, ~r/No PhoenixKit installation/, fn ->
        Update.write_core_migration_file({:not_installed}, "public")
      end
    end
  end

  describe "the switch" do
    test "both option parsers declare it" do
      %Igniter.Mix.Task.Info{schema: schema} = Update.info([], nil)
      assert schema[:migrate_only] == :boolean

      [_, switches] =
        Regex.run(
          ~r/OptionParser\.parse\(argv,\s*switches:\s*\[(.*?)\]\s*,\s*aliases/s,
          File.read!("lib/mix/tasks/phoenix_kit.update.ex")
        )

      assert switches =~ "migrate_only: :boolean"
    end

    test "--help documents it" do
      assert capture_io(fn -> Update.run(["--help"]) end) =~ "--migrate-only"
    end

    test "--dry-run --migrate-only only describes" do
      out = capture_io(fn -> Update.run(["--migrate-only", "--dry-run"]) end)
      assert out =~ "nothing was written or migrated"
    end
  end

  test "the generated step-up (full update path) calls the floor-aware entry" do
    {name, content} = Update.update_migration("public", 230, 237, false)
    assert name =~ "_phoenix_kit_update_v230_to_v237.exs"
    assert content =~ "PhoenixKit.Migrations.up_to!(237"
    refute content =~ "Migrations.up("
    assert content =~ "@disable_ddl_transaction true"
    assert {:ok, _} = Code.string_to_quoted(content)
  end

  describe "the full update's decision for a readable version" do
    defp decide(version, force) do
      Update.handle_installation_status(
        {:current_version, version},
        Igniter.Test.test_project(),
        "public",
        force,
        []
      )
    end

    defp new_files(igniter), do: Rewrite.sources(igniter.rewrite) |> Enum.map(& &1.path)

    test "--force on a current database writes no migration and says it re-applies nothing" do
      igniter = decide(MigrationsPostgres.current_version(), true)

      refute Enum.any?(new_files(igniter), &String.contains?(&1, "phoenix_kit"))
      assert Enum.any?(igniter.notices, &(&1 =~ "--force does not re-apply"))
    end

    test "a database ahead of this release writes nothing, with or without --force" do
      for force <- [false, true] do
        igniter = decide(MigrationsPostgres.current_version() + 2, force)

        refute Enum.any?(new_files(igniter), &String.contains?(&1, "phoenix_kit"))
        assert Enum.any?(igniter.notices, &(&1 =~ "ahead of this release"))
        refute Enum.any?(igniter.notices, &(&1 =~ "already up to date"))
      end
    end
  end
end
