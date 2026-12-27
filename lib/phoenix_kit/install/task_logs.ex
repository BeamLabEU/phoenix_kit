defmodule PhoenixKit.Install.TaskLogs do
  @moduledoc false
  # The read-only tasks (`status`, `doctor`, `modules`) start the repo, and a host whose
  # dev Logger is at :debug then prints every query they make between the lines of the
  # report. While one runs, debug logs are off; the level is restored afterwards, so a
  # task run inside another process (a test) leaves the level as it found it.

  @spec quiet((-> result)) :: result when result: var
  def quiet(fun) do
    previous = Logger.level()

    if Logger.compare_levels(previous, :info) == :lt, do: Logger.configure(level: :info)

    try do
      fun.()
    after
      Logger.configure(level: previous)
    end
  end
end
