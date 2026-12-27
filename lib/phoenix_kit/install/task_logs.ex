defmodule PhoenixKit.Install.TaskLogs do
  @moduledoc false
  # The read-only tasks (`status`, `doctor`, `modules`) start the repo, and a host whose
  # dev Logger is at :debug then prints every query they make between the lines of the
  # report. While one runs, debug logs are off; the level is restored afterwards, so a
  # task run inside another process (a test) leaves the level as it found it.
  #
  # Both the running level and `config :logger, :level` are changed: Mix has not started
  # the Logger application when a task begins, and starting it (with the host's app, or
  # with `:phoenix_kit`) sets the running level from the config again. `persistent: true`
  # as Mix's own config, or loading the application would drop the value.

  @spec quiet((-> result)) :: result when result: var
  def quiet(fun) do
    previous = Logger.level()

    if Logger.compare_levels(previous, :info) == :lt,
      do: at_info(previous, fun),
      else: fun.()
  end

  defp at_info(previous, fun) do
    configured = Application.fetch_env(:logger, :level)
    Application.put_env(:logger, :level, :info, persistent: true)
    Logger.configure(level: :info)

    try do
      fun.()
    after
      Logger.configure(level: previous)

      case configured do
        {:ok, level} -> Application.put_env(:logger, :level, level, persistent: true)
        :error -> Application.delete_env(:logger, :level, persistent: true)
      end
    end
  end
end
