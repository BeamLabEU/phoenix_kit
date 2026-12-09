defmodule PhoenixKit.Modules.Storage.BoundCommand do
  @moduledoc """
  `System.cmd/3` for a program that must not outlive the process that runs it.

  When the Erlang process that owns a port dies (an Oban job killed at its
  timeout, a task killed with its caller), the port closes its pipes and does
  nothing else: the program goes on. FFmpeg ignores `SIGPIPE`, so even its
  progress lines on a closed pipe do not stop it, and a killed job's
  transcode kept the CPU, and wrote its rendition into a temp file nobody
  would ever remove, until it finished.

  `cmd/3` runs the program under a small POSIX `sh` script that watches its
  own standard input, the port's pipe, and kills the program with `SIGKILL`
  when that pipe closes. The program's standard input is `/dev/null`; its
  output and exit status come back as from `System.cmd/3`. A missing program
  raises as `System.cmd/3` does; without `sh` the program runs unwatched.
  """

  @script ~S"""
  exec 3<&0
  "$@" </dev/null 3<&- &
  child=$!
  ( while read -r line <&3; do :; done; kill -KILL "$child" 2>/dev/null ) >/dev/null 2>&1 &
  watcher=$!
  exec 3<&-
  wait "$child"
  status=$?
  kill -KILL "$watcher" 2>/dev/null
  exit "$status"
  """

  @doc "As `System.cmd/3`; the program is killed if the calling process dies first."
  @spec cmd(String.t(), [String.t()], keyword()) :: {Collectable.t(), non_neg_integer()}
  def cmd(command, args, opts \\ []) do
    case {System.find_executable(command), System.find_executable("sh")} do
      {nil, _} -> System.cmd(command, args, opts)
      {_program, nil} -> System.cmd(command, args, opts)
      {program, sh} -> System.cmd(sh, ["-c", @script, "sh", program | args], opts)
    end
  end
end
