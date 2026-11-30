defmodule PhoenixKit.Install.ObanCronSwitchedOffTest do
  @moduledoc """
  Cron entries of a switched-off module: `mix phoenix_kit.install` / `update` still write
  them, as active entries, and say that their module is off, both beside the entry in
  `config.exs` and in the task output.

  The settings read is injected here (`:read`), so nothing depends on a database; the
  default reader is covered by `PhoenixKit.Integration.ObanCronSwitchedOffTest`.
  """
  # async: false - the tests swap the global Mix shell.
  use ExUnit.Case, async: false

  alias PhoenixKit.Install.ConfigSplice
  alias PhoenixKit.Install.ObanConfig
  alias PhoenixKit.ObanCrons

  defmodule NightlyWorker do
    use Oban.Worker, queue: :default

    @impl Oban.Worker
    def perform(_job), do: :ok
  end

  defmodule HourlyWorker do
    use Oban.Worker, queue: :default

    @impl Oban.Worker
    def perform(_job), do: :ok
  end

  defmodule WeeklyWorker do
    use Oban.Worker, queue: :default

    @impl Oban.Worker
    def perform(_job), do: :ok
  end

  defmodule OffModule do
    def module_name, do: "Billing"
    def enabled?, do: false
    def oban_crons, do: [{"0 6 * * *", NightlyWorker}]
  end

  defmodule OtherOffModule do
    def module_name, do: "Shop"
    def enabled?, do: false
    def oban_crons, do: [{"0 6 * * *", NightlyWorker}]
  end

  defmodule OnModule do
    def module_name, do: "Search"
    def enabled?, do: true
    def oban_crons, do: [{"@hourly", HourlyWorker}]
  end

  defmodule OnSharingModule do
    def module_name, do: "Reports"
    def enabled?, do: true
    def oban_crons, do: [{"0 6 * * *", NightlyWorker}]
  end

  defmodule RaisingEnabledModule do
    def module_name, do: "Raising"
    def enabled?, do: raise("no settings")
    def oban_crons, do: [{"0 7 * * 1", WeeklyWorker}]
  end

  defmodule ExitingEnabledModule do
    def module_name, do: "Exiting"
    def enabled?, do: exit(:pool_gone)
    def oban_crons, do: [{"0 7 * * 1", WeeklyWorker}]
  end

  defmodule NilEnabledModule do
    def module_name, do: "Nil"
    def enabled?, do: nil
    def oban_crons, do: [{"0 7 * * 1", WeeklyWorker}]
  end

  defmodule NoEnabledModule do
    def oban_crons, do: [{"0 7 * * 1", WeeklyWorker}]
  end

  defmodule TellingModule do
    def module_name, do: "Telling"

    def enabled? do
      send(self(), :asked)
      false
    end

    def oban_crons, do: [{"0 6 * * *", NightlyWorker}]
  end

  defmodule MultilineNameModule do
    def module_name, do: "Bil\nling\r\n  }] x"
    def enabled?, do: false
    def oban_crons, do: [{"0 6 * * *", NightlyWorker}]
  end

  defmodule NamelessModule do
    def module_name, do: raise("no name")
    def enabled?, do: false
    def oban_crons, do: [{"0 6 * * *", NightlyWorker}]
  end

  defmodule RivalScheduleModule do
    def oban_crons, do: [{"30 6 * * *", NightlyWorker}]
  end

  @comment "# Billing was off when this was added: the job does nothing until it is enabled"

  @nightly ~s({"0 6 * * *", PhoenixKit.Install.ObanCronSwitchedOffTest.NightlyWorker})
  @hourly ~s({"@hourly", PhoenixKit.Install.ObanCronSwitchedOffTest.HourlyWorker})
  @weekly ~s({"0 7 * * 1", PhoenixKit.Install.ObanCronSwitchedOffTest.WeeklyWorker})

  @host """
  config :my_app, Oban,
    repo: MyApp.Repo,
    plugins: [
      {Oban.Plugins.Cron,
       crontab: [
         {"* * * * *", PhoenixKit.ScheduledJobs.Workers.ProcessScheduledJobsWorker}
       ]}
    ]
  """

  setup do
    Mix.shell(Mix.Shell.Process)
    on_exit(fn -> Mix.shell(Mix.Shell.IO) end)
    :ok
  end

  # The settings can be read: the module is asked.
  defp readable, do: [read: fn ask -> ask.() end]
  # They cannot (no database): nobody is asked.
  defp unreadable, do: [read: fn _ask -> :unreadable end]

  defp declared(modules) do
    {entries, [], owners} = ObanCrons.declared_with_owners(modules)
    {entries, ObanCrons.switched_off(owners, readable())}
  end

  describe "declared_with_owners/1" do
    test "names every module that declares each worker, shared and conflicting alike" do
      {entries, [_conflict], owners} =
        ObanCrons.declared_with_owners([OtherOffModule, OffModule, RivalScheduleModule])

      assert [{_, NightlyWorker}] = entries

      assert Enum.sort(owners[NightlyWorker]) ==
               Enum.sort([OffModule, OtherOffModule, RivalScheduleModule])
    end
  end

  describe "switched_off/2" do
    test "names the switched-off module of a worker, and leaves an enabled one out" do
      {_, _, owners} = ObanCrons.declared_with_owners([OffModule, OnModule])

      assert ObanCrons.switched_off(owners, readable()) == %{NightlyWorker => ["Billing"]}
    end

    test "a state nobody can tell is not 'off'" do
      for module <- [
            RaisingEnabledModule,
            ExitingEnabledModule,
            NilEnabledModule,
            NoEnabledModule
          ] do
        assert ObanCrons.switched_off(%{WeeklyWorker => [module]}, readable()) == %{},
               inspect(module)
      end
    end

    test "settings that cannot be read mark nothing, and no module is asked" do
      assert ObanCrons.switched_off(%{NightlyWorker => [TellingModule]}, unreadable()) == %{}
      refute_received :asked
    end

    test "a reader that raises or exits marks nothing" do
      owners = %{NightlyWorker => [OffModule]}

      assert ObanCrons.switched_off(owners, read: fn _ -> raise "boom" end) == %{}
      assert ObanCrons.switched_off(owners, read: fn _ -> exit(:boom) end) == %{}
    end

    test "a worker an enabled module declares too is not marked" do
      assert ObanCrons.switched_off(%{NightlyWorker => [OffModule, OnSharingModule]}, readable()) ==
               %{}
    end

    test "a worker every one of whose modules is off names them all" do
      assert ObanCrons.switched_off(%{NightlyWorker => [OffModule, OtherOffModule]}, readable()) ==
               %{NightlyWorker => ["Billing", "Shop"]}
    end

    test "a module name is kept to one line, and a missing one has a fallback" do
      assert %{NightlyWorker => [name]} =
               ObanCrons.switched_off(%{NightlyWorker => [MultilineNameModule]}, readable())

      assert name == "Bil ling }] x"

      assert ObanCrons.switched_off(%{NightlyWorker => [NamelessModule]}, readable()) ==
               %{NightlyWorker => ["The module"]}
    end
  end

  describe "the updater's backfill" do
    test "comments the entry of a switched-off module, and no other" do
      {entries, off} = declared([OffModule, OnModule, RaisingEnabledModule])

      updated = ObanConfig.ensure_module_cron_entries(@host, "my_app", entries, off)

      assert line_with(updated, "NightlyWorker") =~ @comment
      refute line_with(updated, "HourlyWorker") =~ "#"
      refute line_with(updated, "WeeklyWorker") =~ "#"
      assert {:ok, _} = Code.string_to_quoted(updated)
    end

    test "a marked entry that is not the last keeps its comma before the comment" do
      {entries, off} = declared([OffModule, OnModule])
      assert [{_, NightlyWorker}, {_, HourlyWorker}] = entries

      updated = ObanConfig.ensure_module_cron_entries(@host, "my_app", entries, off)

      assert line_with(updated, "NightlyWorker") |> String.trim() == "#{@nightly},   #{@comment}"
      assert line_with(updated, "HourlyWorker") |> String.trim() == @hourly
      assert {:ok, _} = Code.string_to_quoted(updated)
    end

    test "the marked entry is an active one" do
      {entries, off} = declared([OffModule])
      updated = ObanConfig.ensure_module_cron_entries(@host, "my_app", entries, off)

      assert ConfigSplice.crontab_entry_used?(updated, "my_app", inspect(NightlyWorker))
    end

    test "a later run neither offers it again nor reads it as declined" do
      {entries, off} = declared([OffModule])
      once = ObanConfig.ensure_module_cron_entries(@host, "my_app", entries, off)
      _ = shell_messages()
      ObanConfig.take_declined()

      assert ObanConfig.ensure_module_cron_entries(once, "my_app", entries, off) == once
      assert shell_messages() == []
      assert ObanConfig.take_declined() == []
    end

    test "commenting out the whole marked line declines the entry" do
      {entries, off} = declared([OffModule])
      once = ObanConfig.ensure_module_cron_entries(@host, "my_app", entries, off)
      declined = String.replace(once, @nightly, "# " <> @nightly)
      refute declined == once
      _ = shell_messages()

      assert ObanConfig.ensure_module_cron_entries(declined, "my_app", entries, off) == declined
      assert Enum.any?(shell_messages(), &(&1 =~ "commented out"))
      assert ObanConfig.take_declined() == [inspect(NightlyWorker)]
    end

    # A formatter moves a trailing comment above its line, and hosts format config.exs.
    test "after formatting, the entry is still active and still declinable" do
      {entries, off} = declared([OffModule, OnModule])
      once = ObanConfig.ensure_module_cron_entries(@host, "my_app", entries, off)
      formatted = once |> Code.format_string!() |> IO.iodata_to_binary()

      lines = formatted |> String.split("\n") |> Enum.map(&String.trim/1)
      at = Enum.find_index(lines, &(&1 == @comment))
      assert lines |> Enum.at(at + 1) |> String.contains?("NightlyWorker")

      assert ConfigSplice.crontab_entry_used?(formatted, "my_app", inspect(NightlyWorker))
      _ = shell_messages()
      ObanConfig.take_declined()
      assert ObanConfig.ensure_module_cron_entries(formatted, "my_app", entries, off) == formatted
      assert ObanConfig.take_declined() == []

      declined = String.replace(formatted, "{\"0 6 * * *\",", "# {\"0 6 * * *\",")
      refute declined == formatted
      assert ObanConfig.ensure_module_cron_entries(declined, "my_app", entries, off) == declined
      assert ObanConfig.take_declined() == [inspect(NightlyWorker)]
    end

    test "an entry appended after a marked one leaves the comment where it was" do
      {first, off} = declared([OffModule])
      once = ObanConfig.ensure_module_cron_entries(@host, "my_app", first, off)

      {later, none} = declared([OnModule])
      twice = ObanConfig.ensure_module_cron_entries(once, "my_app", later, none)

      assert line_with(twice, "NightlyWorker") |> String.trim() == "#{@nightly},   #{@comment}"
      assert line_with(twice, "HourlyWorker") |> String.trim() == @hourly
      assert {:ok, _} = Code.string_to_quoted(twice)
    end

    test "a one-line crontab gets the comment inside the list, and still parses" do
      host = """
      config :my_app, Oban,
        repo: MyApp.Repo,
        plugins: [{Oban.Plugins.Cron, crontab: [{"* * * * *", MyApp.Tick}]}]
      """

      {entries, off} = declared([OffModule])
      updated = ObanConfig.ensure_module_cron_entries(host, "my_app", entries, off)

      assert line_with(updated, "NightlyWorker") =~ @comment
      assert {:ok, _} = Code.string_to_quoted(updated)
      assert ConfigSplice.crontab_entry_used?(updated, "my_app", inspect(NightlyWorker))
    end

    test "an empty crontab and CRLF line endings work too" do
      host =
        String.replace(
          "config :my_app, Oban,\n  plugins: [\n    {Oban.Plugins.Cron, crontab: []}\n  ]\n",
          "\n",
          "\r\n"
        )

      {entries, off} = declared([OffModule, OnModule])
      updated = ObanConfig.ensure_module_cron_entries(host, "my_app", entries, off)

      assert line_with(updated, "NightlyWorker") =~ @comment
      assert {:ok, _} = Code.string_to_quoted(updated)
      refute updated =~ ~r/(?<!\r)\n/
    end

    test "two switched-off modules sharing a worker are both named" do
      {entries, off} = declared([OffModule, OtherOffModule])
      updated = ObanConfig.ensure_module_cron_entries(@host, "my_app", entries, off)

      assert line_with(updated, "NightlyWorker") =~
               "# Billing and Shop were off when this was added: " <>
                 "the job does nothing until one of them is enabled"
    end

    test "nothing known about the state means no comment" do
      {entries, _, owners} = ObanCrons.declared_with_owners([OffModule])
      off = ObanCrons.switched_off(owners, unreadable())

      updated = ObanConfig.ensure_module_cron_entries(@host, "my_app", entries, off)

      assert line_with(updated, "NightlyWorker") |> String.trim() == @nightly
      assert updated == ObanConfig.ensure_module_cron_entries(@host, "my_app", entries)
    end
  end

  describe "the task output" do
    test "names the entries added for switched-off modules and how to decline them" do
      {entries, off} = declared([OffModule, OnModule])
      ObanConfig.ensure_module_cron_entries(@host, "my_app", entries, off)

      assert [note] = Enum.filter(shell_messages(), &(&1 =~ "switched off"))
      assert note =~ "PhoenixKit.Install.ObanCronSwitchedOffTest.NightlyWorker (Billing)"
      assert note =~ "comment its line out"
      refute note =~ "HourlyWorker"
    end

    test "says nothing about switched-off modules when none of the added entries is" do
      {entries, off} = declared([OnModule])
      ObanConfig.ensure_module_cron_entries(@host, "my_app", entries, off)

      refute Enum.any?(shell_messages(), &(&1 =~ "switched off"))
    end

    test "says nothing when the entry could not be written" do
      host = """
      config :my_app, Oban,
        repo: MyApp.Repo,
        plugins: [{Oban.Plugins.Cron, crontab: my_crontab}]
      """

      {entries, off} = declared([OffModule])
      assert ObanConfig.ensure_module_cron_entries(host, "my_app", entries, off) == host

      messages = shell_messages()
      assert Enum.any?(messages, &(&1 =~ "Could not add worker cron entries"))
      refute Enum.any?(messages, &(&1 =~ "switched off"))
      ObanConfig.take_manual_steps()
    end
  end

  describe "a freshly generated crontab" do
    test "comments the switched-off module's line, after its comma, and says so" do
      {entries, off} = declared([OffModule, OnModule, RaisingEnabledModule])

      lines = ObanConfig.generated_module_cron_lines(entries, off)

      assert lines ==
               ",\n       #{@nightly},   #{@comment}" <>
                 "\n       #{@hourly}," <> "\n       #{@weekly}"

      assert {:ok, _} = Code.string_to_quoted("[:core" <> lines <> "\n]")
      assert [note] = Enum.filter(shell_messages(), &(&1 =~ "switched off"))
      assert note =~ "NightlyWorker (Billing)"
    end

    test "is unchanged, and silent, when no module is known to be off" do
      {entries, off} = declared([OnModule])

      assert ObanConfig.generated_module_cron_lines(entries, off) ==
               ",\n       #{@hourly}"

      assert shell_messages() == []
    end
  end

  defp line_with(content, needle) do
    content |> String.split(~r/\r?\n/) |> Enum.find(&String.contains?(&1, needle))
  end

  defp shell_messages(acc \\ []) do
    receive do
      {:mix_shell, _kind, [message]} -> shell_messages([message | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end
end
