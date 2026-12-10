defmodule PhoenixKit.Test.ChannelsModule do
  @moduledoc """
  A feature module that contributes notification channels, for the channel
  tests. What it offers and whether it is enabled are read from the
  application environment, so a test switches them and restores them:

      Application.put_env(:phoenix_kit, :test_channels_module,
        enabled: false,
        channels: [PhoenixKit.Test.SpecChannel]
      )
  """

  def module_key, do: "test_channels"
  def module_name, do: "Test channels"

  # Asked in the caller's process; counted in `:test_channels_enabled_calls`.
  def enabled? do
    Process.put(
      :test_channels_enabled_calls,
      (Process.get(:test_channels_enabled_calls) || 0) + 1
    )

    Keyword.get(config(), :enabled, true)
  end

  def notification_channels,
    do: Keyword.get(config(), :channels, [PhoenixKit.Test.SpecChannel])

  defp config, do: Application.get_env(:phoenix_kit, :test_channels_module, [])
end
