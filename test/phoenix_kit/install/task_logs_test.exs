defmodule PhoenixKit.Install.TaskLogsTest do
  # The Logger level is global.
  use ExUnit.Case, async: false

  alias PhoenixKit.Install.TaskLogs

  setup do
    level = Logger.level()
    configured = Application.fetch_env(:logger, :level)

    on_exit(fn ->
      Logger.configure(level: level)

      case configured do
        {:ok, value} -> Application.put_env(:logger, :level, value, persistent: true)
        :error -> Application.delete_env(:logger, :level, persistent: true)
      end
    end)
  end

  # Starting the Logger application sets the running level from this config, and a
  # task starts it after `quiet/1` began: the running level alone did not last.
  test "a :debug level is raised in the config too, and both are restored" do
    Logger.configure(level: :debug)
    Application.put_env(:logger, :level, :debug, persistent: true)

    assert :result ==
             TaskLogs.quiet(fn ->
               assert Logger.level() == :info
               assert Application.fetch_env!(:logger, :level) == :info
               :result
             end)

    assert Logger.level() == :debug
    assert Application.fetch_env!(:logger, :level) == :debug
  end

  test "both are restored when the task raises, a missing config included" do
    Logger.configure(level: :debug)
    Application.delete_env(:logger, :level, persistent: true)

    assert_raise RuntimeError, fn -> TaskLogs.quiet(fn -> raise "stop" end) end

    assert Logger.level() == :debug
    assert Application.fetch_env(:logger, :level) == :error
  end

  test "a quieter level is left alone" do
    Logger.configure(level: :error)
    TaskLogs.quiet(fn -> assert Logger.level() == :error end)
    assert Logger.level() == :error
  end
end
