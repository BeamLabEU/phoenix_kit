defmodule Mix.Tasks.PhoenixKit.CreateOwnerBootTest do
  @moduledoc """
  `mix phoenix_kit.create_owner` starts the repo-only console boot
  (`PhoenixKit.Console.Boot`), not `app.start`: the host's whole tree (Oban
  queues, pollers, bots) used to start next to the running app just to
  create one account.
  """
  use ExUnit.Case, async: true

  alias Mix.Tasks.PhoenixKit.CreateOwner

  defp boot(test_pid) do
    fn ->
      send(test_pid, :booted)
      throw(:stop_after_boot)
    end
  end

  test "valid arguments boot through the given boot, before any account work" do
    assert catch_throw(CreateOwner.run(["owner@example.com"], boot(self()))) ==
             :stop_after_boot

    assert_received :booted
  end

  test "invalid arguments stop before the boot" do
    ExUnit.CaptureIO.capture_io(:stderr, fn ->
      assert catch_exit(CreateOwner.run(["--nope", "x@example.com"], boot(self()))) ==
               {:shutdown, 1}
    end)

    refute_received :booted
  end

  test "run/1 uses the console boot, never app.start" do
    source = File.read!("lib/mix/tasks/phoenix_kit.create_owner.ex")

    assert source =~ "def run(argv), do: run(argv, &Boot.start!/0)"
    refute source =~ ~s|Mix.Task.run("app.start")|
  end
end
