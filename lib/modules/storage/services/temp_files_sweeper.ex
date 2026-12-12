defmodule PhoenixKit.Modules.Storage.TempFiles.Sweeper do
  @moduledoc """
  Runs `PhoenixKit.Modules.Storage.TempFiles.sweep/1` on this node: once
  shortly after boot (what a node that went down mid-job left), then every
  hour. One per node because the temp dir is the machine's: an Oban cron runs
  on one node of a cluster and would leave the others' temp dirs alone.

  The sweep runs in a task, so a slow disk never blocks this process; a sweep
  still running when the next one is due is not doubled.
  """
  use GenServer

  alias PhoenixKit.Modules.Storage.TempFiles

  @boot_delay :timer.seconds(30)
  @interval :timer.hours(1)

  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(opts) do
    Process.send_after(self(), :sweep, Keyword.get(opts, :boot_delay, @boot_delay))
    {:ok, %{task: nil, interval: Keyword.get(opts, :interval, @interval)}}
  end

  @impl true
  def handle_info(:sweep, %{task: nil} = state) do
    Process.send_after(self(), :sweep, state.interval)
    # Not linked: a sweep that exits must not take this process with it.
    # The :DOWN below is what clears `task` so the next hour can run.
    task =
      if Process.whereis(PhoenixKit.TaskSupervisor) do
        Task.Supervisor.async_nolink(PhoenixKit.TaskSupervisor, fn -> TempFiles.sweep() end)
      end

    {:noreply, %{state | task: task}}
  end

  def handle_info(:sweep, state) do
    Process.send_after(self(), :sweep, state.interval)
    {:noreply, state}
  end

  def handle_info({ref, _removed}, %{task: %Task{ref: ref}} = state) do
    Process.demonitor(ref, [:flush])
    {:noreply, %{state | task: nil}}
  end

  def handle_info({:DOWN, ref, :process, _pid, _reason}, %{task: %Task{ref: ref}} = state),
    do: {:noreply, %{state | task: nil}}

  def handle_info(_message, state), do: {:noreply, state}
end
