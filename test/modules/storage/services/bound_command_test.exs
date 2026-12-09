defmodule PhoenixKit.Modules.Storage.BoundCommandTest do
  @moduledoc """
  A program run through `BoundCommand` dies with the process that runs it.

  A port only closes its pipes when its owner dies. FFmpeg ignores `SIGPIPE`,
  so a job killed at its timeout left its transcode running to the end. The
  stand-in below does the same: it ignores `SIGPIPE` and writes to the closed
  pipe while it runs.
  """

  use ExUnit.Case, async: true

  alias PhoenixKit.Modules.Storage.BoundCommand

  @stand_in ~S"""
  echo $$ > "$1"; trap '' PIPE; i=0
  while [ $i -lt 100 ]; do echo tick >&2; sleep 0.1; i=$((i+1)); done
  """

  defp alive?(os_pid),
    do: match?({_, 0}, System.cmd("kill", ["-0", os_pid], stderr_to_stdout: true))

  defp wait_for(fun, tries \\ 50) do
    cond do
      fun.() -> true
      tries == 0 -> false
      true -> Process.sleep(50) && wait_for(fun, tries - 1)
    end
  end

  @tag :tmp_dir
  test "the program is killed when its caller is", %{tmp_dir: dir} do
    pidfile = Path.join(dir, "pid")

    caller =
      spawn(fn ->
        BoundCommand.cmd("sh", ["-c", @stand_in, "stand-in", pidfile], stderr_to_stdout: true)
      end)

    assert wait_for(fn -> File.exists?(pidfile) and File.read!(pidfile) =~ ~r/\d/ end)
    os_pid = pidfile |> File.read!() |> String.trim()
    assert alive?(os_pid)

    Process.exit(caller, :kill)

    assert wait_for(fn -> not alive?(os_pid) end), "the program outlived its caller"
  end

  test "output and exit status come back as from System.cmd" do
    assert BoundCommand.cmd("sh", ["-c", "echo out; echo err >&2; exit 3"],
             stderr_to_stdout: true
           ) ==
             {"out\nerr\n", 3}

    assert BoundCommand.cmd("sh", ["-c", "echo ok"]) == {"ok\n", 0}
  end

  test "the program reads no input from the port" do
    assert {"", 0} = BoundCommand.cmd("sh", ["-c", "cat"])
  end

  test "a missing program raises as System.cmd does" do
    assert_raise ErlangError, fn ->
      BoundCommand.cmd("pk-no-such-program-#{System.unique_integer()}", [])
    end
  end
end
