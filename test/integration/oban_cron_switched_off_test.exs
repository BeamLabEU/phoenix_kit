defmodule PhoenixKit.Integration.ObanCronSwitchedOffTest do
  @moduledoc """
  The default reading of "is this module switched off?", against a real settings table,
  under the conditions `mix phoenix_kit.update` runs the config pass in: `update_mode` on
  (every settings read answers "not set", so every module would call itself off) and only
  the settings cache started.
  """
  # async: false - registers modules, flips `update_mode` and swaps the global Mix shell.
  use PhoenixKit.DataCase, async: false

  import Igniter.Test

  alias PhoenixKit.Install.ObanConfig
  alias PhoenixKit.ModuleRegistry
  alias PhoenixKit.ObanCrons
  alias PhoenixKit.Settings

  @on_key "oban_cron_switched_off_probe_on_enabled"
  @off_key "oban_cron_switched_off_probe_off_enabled"

  defmodule OnWorker do
    use Oban.Worker, queue: :default

    @impl Oban.Worker
    def perform(_job), do: :ok
  end

  defmodule OffWorker do
    use Oban.Worker, queue: :default

    @impl Oban.Worker
    def perform(_job), do: :ok
  end

  # The `enabled?/0` every module package ships: a boolean setting, false when unread.
  defmodule OnModule do
    def module_name, do: "Search"

    def enabled?,
      do: Settings.get_boolean_setting("oban_cron_switched_off_probe_on_enabled", false)

    def oban_crons, do: [{"0 5 * * *", OnWorker}]
  end

  defmodule OffModule do
    def module_name, do: "Billing"

    def enabled?,
      do: Settings.get_boolean_setting("oban_cron_switched_off_probe_off_enabled", false)

    def oban_crons, do: [{"0 6 * * *", OffWorker}]
  end

  # `enabled?/0` that does not answer. Each reports the `update_mode` it was asked under, to
  # a registered name: the question is asked in a process of its own.
  defmodule RaisingModule do
    def enabled? do
      send(
        :oban_cron_switched_off_listener,
        {:asked_under, Application.get_env(:phoenix_kit, :update_mode)}
      )

      raise "boom"
    end
  end

  defmodule ExitingModule do
    def enabled? do
      send(
        :oban_cron_switched_off_listener,
        {:asked_under, Application.get_env(:phoenix_kit, :update_mode)}
      )

      exit(:pool_gone)
    end
  end

  defmodule ThrowingModule do
    def enabled? do
      send(
        :oban_cron_switched_off_listener,
        {:asked_under, Application.get_env(:phoenix_kit, :update_mode)}
      )

      throw(:nope)
    end
  end

  # A linked child that crashes sends an exit signal no `rescue` or `catch` sees.
  defmodule LinkedCrashModule do
    def enabled? do
      spawn_link(fn -> exit(:boom) end)
      Process.sleep(500)
      false
    end
  end

  defmodule TaskCrashModule do
    def enabled? do
      fn -> exit(:task_boom) end |> Task.async() |> Task.await()
    end
  end

  @comment "# PhoenixKit.Integration.ObanCronSwitchedOffTest.OffWorker: Billing was off " <>
             "when this was added: the job is expected to do nothing until it is enabled"

  @host """
  config :my_app, Oban,
    repo: MyApp.Repo,
    queues: [default: 10],
    plugins: [
      {Oban.Plugins.Cron,
       crontab: [
         {"* * * * *", PhoenixKit.ScheduledJobs.Workers.ProcessScheduledJobsWorker}
       ]}
    ]
  """

  setup do
    start_supervised!({PhoenixKit.Cache.Registry, []})
    start_supervised!({PhoenixKit.Cache, name: :settings})

    {:ok, _} = Settings.update_setting(@on_key, "true")
    {:ok, _} = Settings.update_setting(@off_key, "false")
    PhoenixKit.Cache.clear(:settings)

    previous = Application.fetch_env(:phoenix_kit, :update_mode)
    Application.put_env(:phoenix_kit, :update_mode, true)

    ModuleRegistry.register(OnModule)
    ModuleRegistry.register(OffModule)
    Mix.shell(Mix.Shell.Process)

    on_exit(fn ->
      Mix.shell(Mix.Shell.IO)
      ModuleRegistry.unregister(OnModule)
      ModuleRegistry.unregister(OffModule)

      case previous do
        {:ok, value} -> Application.put_env(:phoenix_kit, :update_mode, value)
        :error -> Application.delete_env(:phoenix_kit, :update_mode)
      end
    end)

    :ok
  end

  test "an update tells the enabled module from the switched-off one" do
    # The trap: in this mode the enabled module calls itself off too.
    refute OnModule.enabled?()

    updated = ObanConfig.update_content(@host, "my_app")

    assert above(updated, "OffWorker") == @comment
    refute above(updated, "OnWorker") =~ "#"
    assert {:ok, _} = Code.string_to_quoted(updated)
  end

  test "update_mode is left on, and settings read as unset again" do
    {_, _, owners} = ObanCrons.declared_with_owners([OnModule, OffModule])

    assert ObanCrons.switched_off(owners) == %{OffWorker => ["Billing"]}
    assert Application.get_env(:phoenix_kit, :update_mode) == true
    refute OnModule.enabled?()
  end

  for {how, module} <- [raises: RaisingModule, exits: ExitingModule, throws: ThrowingModule] do
    test "update_mode is back after a module that #{how}, and its worker is not marked" do
      module = unquote(module)
      Process.register(self(), :oban_cron_switched_off_listener)

      assert ObanCrons.switched_off(%{OnWorker => [module], OffWorker => [OffModule]}) ==
               %{OffWorker => ["Billing"]}

      # It was asked with the flag lifted, and the flag is back.
      assert_received {:asked_under, false}
      assert Application.get_env(:phoenix_kit, :update_mode) == true
    end
  end

  for {how, module} <- [process: LinkedCrashModule, task: TaskCrashModule] do
    @tag :capture_log
    test "a linked #{how} that crashes inside enabled?/0 cannot skip the restore" do
      module = unquote(module)

      assert ObanCrons.switched_off(%{OnWorker => [module], OffWorker => [OffModule]}) ==
               %{OffWorker => ["Billing"]}

      assert Application.get_env(:phoenix_kit, :update_mode) == true
    end
  end

  test "a settings table that cannot be read: nothing is asked or marked" do
    Process.register(self(), :oban_cron_switched_off_listener)
    Repo.query!("SET LOCAL search_path TO pg_catalog")

    assert ObanCrons.switched_off(%{OnWorker => [RaisingModule], OffWorker => [OffModule]}) ==
             %{}

    refute_received {:asked_under, _}
    assert Application.get_env(:phoenix_kit, :update_mode) == true
  end

  test "nothing read while the flag was lifted stays in the settings cache" do
    {_, _, owners} = ObanCrons.declared_with_owners([OnModule, OffModule])
    assert ObanCrons.switched_off(owners) == %{OffWorker => ["Billing"]}

    # A cached value is served even under `update_mode`; an empty cache reads as unset.
    assert Settings.get_setting_cached(@on_key) == nil
    assert Settings.get_setting_cached(@off_key) == nil
  end

  test "outside update_mode the modules are asked as they are" do
    Application.put_env(:phoenix_kit, :update_mode, false)
    {_, _, owners} = ObanCrons.declared_with_owners([OnModule, OffModule])

    assert ObanCrons.switched_off(owners) == %{OffWorker => ["Billing"]}
    assert Application.get_env(:phoenix_kit, :update_mode) == false
  end

  test "no repo to read from: nothing is marked and update_mode is left on" do
    repo = Application.get_env(:phoenix_kit, :repo)
    Application.put_env(:phoenix_kit, :repo, PhoenixKit.Test.RepoThatIsNotRunning)
    on_exit(fn -> Application.put_env(:phoenix_kit, :repo, repo) end)

    {_, _, owners} = ObanCrons.declared_with_owners([OnModule, OffModule])

    assert ObanCrons.switched_off(owners) == %{}
    assert Application.get_env(:phoenix_kit, :update_mode) == true
  end

  test "a fresh block written with a readable database is marked the same way" do
    lines = ObanConfig.generated_module_cron_lines()

    assert above(lines, "OffWorker") == @comment
    refute above(lines, "OnWorker") =~ "#"
  end

  test "a fresh install's whole block is marked, parses, and a later update adds nothing" do
    content =
      test_project(app_name: :my_app, files: %{"config/config.exs" => "import Config\n"})
      |> ObanConfig.add_oban_configuration()
      |> apply_igniter!()
      |> config_content()

    assert above(content, "OffWorker") == @comment
    assert {:ok, _} = Code.string_to_quoted(content)

    updated = ObanConfig.update_content(content, "my_app")

    assert updated == content
    assert ObanConfig.take_declined() == []
  end

  defp config_content(igniter) do
    igniter.rewrite |> Rewrite.source!("config/config.exs") |> Rewrite.Source.get(:content)
  end

  # The line above the first line of code (not a comment naming it) that holds `needle`,
  # trimmed.
  defp above(content, needle) do
    lines = String.split(content, ~r/\r?\n/)

    at =
      Enum.find_index(
        lines,
        &(String.contains?(&1, needle) and not String.starts_with?(String.trim(&1), "#"))
      )

    lines |> Enum.at(at - 1) |> String.trim()
  end
end

defmodule PhoenixKit.Integration.ObanCronSwitchedOffSandboxTest do
  @moduledoc """
  The modules are asked in processes of their own. Under a sandbox connection that only
  the test and its callees may use, those must count as callees: one that cannot read
  answers `false`, and its enabled module would be marked as switched off.
  """
  use PhoenixKit.DataCase, async: true

  alias PhoenixKit.ObanCrons
  alias PhoenixKit.Settings

  defmodule OnModule do
    def module_name, do: "Search"
    def enabled?, do: Settings.get_boolean_setting("oban_cron_sandbox_probe_on", false)
  end

  defmodule OffModule do
    def module_name, do: "Billing"
    def enabled?, do: Settings.get_boolean_setting("oban_cron_sandbox_probe_off", false)
  end

  test "a module asked from here reads the settings this process can read" do
    {:ok, _} = Settings.update_setting("oban_cron_sandbox_probe_on", "true")
    {:ok, _} = Settings.update_setting("oban_cron_sandbox_probe_off", "false")
    assert OnModule.enabled?()

    assert ObanCrons.switched_off(%{:on_worker => [OnModule], :off_worker => [OffModule]}) ==
             %{off_worker: ["Billing"]}
  end
end
