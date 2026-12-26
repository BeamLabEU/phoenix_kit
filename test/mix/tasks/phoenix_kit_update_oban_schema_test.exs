defmodule Mix.Tasks.PhoenixKit.UpdateObanSchemaTest do
  @moduledoc """
  Where the Oban schema step sits in `mix phoenix_kit.update`: before the
  migrate step, whatever core's own state — the host already on the latest
  core is exactly the one an Oban upgrade leaves behind. What the step itself
  decides and writes is `PhoenixKit.Integration.ObanSchemaUpgradeTest`.
  """
  use ExUnit.Case, async: true

  alias Mix.Tasks.PhoenixKit.Update

  @staged [%{repo: SomeRepo, prefix: "public", from: 13, to: 14}]

  defmodule SchemaRepo do
    @moduledoc false
    def __adapter__, do: Ecto.Adapters.Postgres

    def query!(_sql, [prefix], _opts) do
      case prefix do
        "behind" -> %{rows: [["13"]]}
        "current" -> %{rows: [[to_string(Oban.Migrations.Postgres.current_version())]]}
        "unversioned" -> %{rows: [[nil]]}
        "missing" -> %{rows: []}
        "closed" -> exit(:connection_closed)
      end
    end
  end

  defp recording_steps(test_pid, overrides \\ %{}) do
    Map.merge(
      %{
        stage_oban: fn prefix ->
          send(test_pid, {:step, :stage_oban, prefix})
          @staged
        end,
        migrate: fn opts -> send(test_pid, {:step, :migrate, opts[:oban_staged]}) end,
        verify_oban: fn staged -> send(test_pid, {:step, :verify_oban, staged}) end,
        modules: fn _opts -> send(test_pid, {:step, :modules, nil}) end
      },
      overrides
    )
  end

  defp steps_run do
    receive_all([])
  end

  defp receive_all(acc) do
    receive do
      {:step, name, arg} -> receive_all([{name, arg} | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  test "the Oban step runs first, and its result reaches the migrate step" do
    Update.run_schema_steps([prefix: "public"], recording_steps(self()))

    assert steps_run() == [
             {:stage_oban, "public"},
             {:migrate, @staged},
             {:verify_oban, @staged},
             {:modules, nil}
           ]
  end

  describe "a module left unmigrated" do
    test "is what the schema steps return, after every step has run" do
      left_behind = %{modules: fn _opts -> {:module_failures, ["Shop", "Posts"]} end}

      assert Update.run_schema_steps([prefix: "public"], recording_steps(self(), left_behind)) ==
               ["Shop", "Posts"]

      assert [{:stage_oban, _}, {:migrate, _}, {:verify_oban, _}] = steps_run()
    end

    test "is none when the modules step reports none, or is replaced" do
      none = %{modules: fn _opts -> {:module_failures, []} end}
      assert Update.run_schema_steps([prefix: "public"], recording_steps(self(), none)) == []
      assert Update.run_schema_steps([prefix: "public"], recording_steps(self())) == []
    end

    test "fails the task: an install that is not up to date must not exit 0" do
      assert Update.raise_module_failures!([]) == :ok

      error = assert_raise Mix.Error, fn -> Update.raise_module_failures!(["Shop", "Posts"]) end

      assert error.message =~ "NOT finished"
      assert error.message =~ "Shop, Posts"
    end
  end

  test "it runs with nothing from core in the options — no core status gates it" do
    # The only input is the task's own options; nothing here says whether
    # core had a migration to run, and the Oban step must not need to know.
    Update.run_schema_steps([prefix: "auth"], recording_steps(self()))
    assert [{:stage_oban, "auth"} | _] = steps_run()
  end

  test "a declined migration still leaves the Oban file written, and stops there" do
    declined = %{migrate: fn _opts -> Mix.raise("Migration skipped at your request.") end}

    assert_raise Mix.Error, fn ->
      Update.run_schema_steps([prefix: "public"], recording_steps(self(), declined))
    end

    assert steps_run() == [{:stage_oban, "public"}]
  end

  test "a successful migrate step fails the update when Oban is still behind or unreadable" do
    for prefix <- ["behind", "unversioned", "missing", "closed"] do
      staged = [%{repo: SchemaRepo, prefix: prefix, from: 13, to: 14}]

      steps = %{
        stage_oban: fn _prefix -> staged end,
        migrate: fn _opts -> :ok end,
        modules: fn _opts -> send(self(), :modules_ran) end
      }

      assert_raise Mix.Error, ~r/Oban schema migration was not verified/, fn ->
        Update.run_schema_steps([prefix: "public"], steps)
      end

      refute_received :modules_ran
    end
  end

  test "a verified Oban migration lets the update continue to module migrations" do
    staged = [%{repo: SchemaRepo, prefix: "current", from: 13, to: 14}]

    steps = %{
      stage_oban: fn _prefix -> staged end,
      migrate: fn _opts -> :ok end,
      modules: fn _opts -> send(self(), :modules_ran) end
    }

    Update.run_schema_steps([prefix: "public"], steps)
    assert_received :modules_ran
  end

  describe "staged_oban_note/1 — the not-migrated message names the Oban step" do
    test "says nothing when no Oban migration is waiting" do
      assert Update.staged_oban_note([]) == ""
    end

    test "names each step and what it costs until it runs" do
      note = Update.staged_oban_note(@staged)
      assert note =~ "public v13 → v14"
      assert note =~ "unique Oban inserts fail"
    end
  end
end
