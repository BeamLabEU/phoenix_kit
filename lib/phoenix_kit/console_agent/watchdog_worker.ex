defmodule PhoenixKit.ConsoleAgent.WatchdogWorker do
  @moduledoc """
  Deprecated, and does nothing: the console's site side moved to `phoenix_kit_console`
  (`PhoenixKitConsole.Agent.WatchdogWorker`).

  Kept only so a host whose `config.exs` crontab still names it starts: Oban refuses to
  start with a cron entry whose worker is not loaded. `mix phoenix_kit.update` removes that
  line (`PhoenixKit.Install.ObanConfig.drop_retired_cron_entries/2`) and the doctor names
  it. Goes away in core 4.0.
  """
  use Oban.Worker, queue: :default, max_attempts: 1

  @impl Oban.Worker
  def perform(_job), do: :ok
end
