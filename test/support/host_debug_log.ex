defmodule PhoenixKit.Test.HostDebugLog do
  @moduledoc """
  Captures the log the way a host in development writes it: at debug, where
  LiveView logs every event with its parameters, and with the parameter filter
  `PhoenixKit.boot/1` installs.

  Both matter for a "the secret is not in the log" assertion:

    * the suite logs at warning (`config/test.exs`), so a plain `capture_log/1`
      around a LiveView event is empty whatever the event carried, and the
      assertion cannot fail;
    * the test application does not run `PhoenixKit.boot/1`, so without its filter
      a parameter such as `secret_key` is printed, which no host sees.

  The Logger level and `:phoenix, :filter_parameters` are global: use this from
  `async: false` tests only. The console stays quiet while it runs.

  Assert that the log holds the event (its name) before refuting the secret, so
  the test fails if the capture ever goes empty again.
  """

  @spec capture((-> any())) :: String.t()
  def capture(fun) when is_function(fun, 0) do
    level = Logger.level()
    filter = Application.fetch_env(:phoenix, :filter_parameters)
    {:ok, %{level: console_level}} = :logger.get_handler_config(:default)

    Logger.configure(level: :debug)
    :logger.set_handler_config(:default, :level, :emergency)
    Application.put_env(:phoenix, :filter_parameters, PhoenixKit.hardened_filter_parameters())

    try do
      ExUnit.CaptureLog.capture_log([level: :debug], fun)
    after
      Logger.configure(level: level)
      :logger.set_handler_config(:default, :level, console_level)

      case filter do
        {:ok, value} -> Application.put_env(:phoenix, :filter_parameters, value)
        :error -> Application.delete_env(:phoenix, :filter_parameters)
      end
    end
  end
end
