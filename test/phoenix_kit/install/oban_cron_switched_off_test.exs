defmodule PhoenixKit.Install.ObanCronSwitchedOffTest do
  @moduledoc """
  Cron entries of a switched-off module: `mix phoenix_kit.install` / `update` still write
  them, as active entries, and say that their module is off, both on a comment line above
  the entry in `config.exs` and in the task output.

  The settings read is injected here (`:read`), so nothing depends on a database; the
  default reader is covered by `PhoenixKit.Integration.ObanCronSwitchedOffTest`.
  """
  # async: false - the tests swap the global Mix shell.
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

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
    def module_name do
      send(:oban_cron_switched_off_listener, :named)
      "Telling"
    end

    def enabled? do
      send(:oban_cron_switched_off_listener, :asked)
      false
    end

    def oban_crons, do: [{"0 6 * * *", NightlyWorker}]
  end

  defmodule MultilineNameModule do
    def module_name, do: "Bil\nling\r\n  }]\u2028x"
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

  defmodule OffHourlyModule do
    def module_name, do: "Shop"
    def enabled?, do: false
    def oban_crons, do: [{"@hourly", HourlyWorker}]
  end

  # A name that spells out its own worker, with braces: its note must not read as an entry.
  defmodule BracedNameModule do
    def module_name, do: "PhoenixKit.Install.ObanCronSwitchedOffTest.NightlyWorker {x}"
    def enabled?, do: false
    def oban_crons, do: [{"0 6 * * *", NightlyWorker}]
  end

  defmodule LongNameModule do
    def module_name, do: String.duplicate("Billing ", 600)
    def enabled?, do: false
    def oban_crons, do: [{"0 6 * * *", NightlyWorker}]
  end

  # A linked child that crashes takes the asking process with it.
  defmodule LinkedCrashModule do
    def module_name, do: "Crashing"

    def enabled? do
      spawn_link(fn -> exit(:boom) end)
      Process.sleep(500)
      false
    end
  end

  defmodule HangingModule do
    def module_name, do: "Hanging"
    def enabled?, do: Process.sleep(:infinity)
  end

  @tail "off when this was added: the job is expected to do nothing until it is enabled"
  @comment "# PhoenixKit.Install.ObanCronSwitchedOffTest.NightlyWorker: Billing was " <> @tail
  @hourly_comment "# PhoenixKit.Install.ObanCronSwitchedOffTest.HourlyWorker: Shop was " <> @tail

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
      Process.register(self(), :oban_cron_switched_off_listener)
      assert ObanCrons.switched_off(%{NightlyWorker => [TellingModule]}, unreadable()) == %{}
      refute_received :asked
    end

    test "a reader that raises or exits marks nothing" do
      owners = %{NightlyWorker => [OffModule]}

      assert ObanCrons.switched_off(owners, read: fn _ -> raise "boom" end) == %{}
      assert ObanCrons.switched_off(owners, read: fn _ -> exit(:boom) end) == %{}
    end

    test "a false answer followed by an unreadable settings table marks nothing" do
      owners = %{NightlyWorker => [OffModule], HourlyWorker => [OnModule]}

      for confirm <- [fn -> raise "connection lost" end, fn -> exit(:noproc) end] do
        assert ObanCrons.switched_off(owners, readable() ++ [confirm: confirm]) == %{}
      end
    end

    test "with the time for all answers used up, the modules left are not asked or marked" do
      Process.register(self(), :oban_cron_switched_off_listener)

      assert ObanCrons.switched_off(
               %{NightlyWorker => [TellingModule]},
               readable() ++ [total_timeout: 0]
             ) == %{}

      refute_received :asked
    end

    test "a confirmation that outlasts the shared deadline marks nothing" do
      confirm = fn -> Process.sleep(250) end
      opts = readable() ++ [confirm: confirm, total_timeout: 50]
      assert ObanCrons.switched_off(%{NightlyWorker => [OffModule]}, opts) == %{}
    end

    test "multiple workers from the same module share a single name lookup" do
      Process.register(self(), :oban_cron_switched_off_listener)
      owners = %{NightlyWorker => [TellingModule], WeeklyWorker => [TellingModule]}

      assert ObanCrons.switched_off(owners, readable()) ==
               %{NightlyWorker => ["Telling"], WeeklyWorker => ["Telling"]}

      assert_received :named
      refute_received :named
    end

    test "only a false answer is confirmed, once per module that gave it" do
      test = self()
      confirm = fn -> send(test, :confirmed) end

      assert ObanCrons.switched_off(
               %{HourlyWorker => [OnModule]},
               readable() ++ [confirm: confirm]
             ) == %{}

      refute_received :confirmed

      assert ObanCrons.switched_off(
               %{NightlyWorker => [OffModule, OtherOffModule]},
               readable() ++ [confirm: confirm]
             ) == %{NightlyWorker => ["Billing", "Shop"]}

      assert_received :confirmed
      assert_received :confirmed
      refute_received :confirmed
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

      assert name == "Bil ling ] x"

      assert ObanCrons.switched_off(%{NightlyWorker => [NamelessModule]}, readable()) ==
               %{NightlyWorker => ["The module"]}
    end

    test "a module name loses its braces and is cut to 80 characters" do
      assert %{NightlyWorker => [braced]} =
               ObanCrons.switched_off(%{NightlyWorker => [BracedNameModule]}, readable())

      assert braced == "PhoenixKit.Install.ObanCronSwitchedOffTest.NightlyWorker x"

      assert %{NightlyWorker => [long]} =
               ObanCrons.switched_off(%{NightlyWorker => [LongNameModule]}, readable())

      assert String.length(long) == 80
      assert String.ends_with?(long, "...")
    end

    @tag :capture_log
    test "a module whose linked process crashes is not marked, and the caller lives" do
      owners = %{NightlyWorker => [LinkedCrashModule], HourlyWorker => [OffHourlyModule]}

      assert ObanCrons.switched_off(owners, readable()) == %{HourlyWorker => ["Shop"]}
    end

    test "a module that does not answer in time is not marked" do
      owners = %{NightlyWorker => [HangingModule], HourlyWorker => [OffHourlyModule]}

      assert ObanCrons.switched_off(owners, [timeout: 100] ++ readable()) ==
               %{HourlyWorker => ["Shop"]}
    end

    test "an answer that arrives too late does not stay in the caller's mailbox" do
      owners = %{NightlyWorker => [OffModule]}

      for _ <- 1..2_000, do: ObanCrons.switched_off(owners, [timeout: 0] ++ readable())

      assert {:messages, []} = Process.info(self(), :messages)
    end

    test "says why at debug level when a module cannot be asked" do
      Logger.put_module_level(ObanCrons, :debug)
      on_exit(fn -> Logger.delete_module_level(ObanCrons) end)

      log =
        capture_log([level: :debug], fn ->
          ObanCrons.switched_off(%{WeeklyWorker => [RaisingEnabledModule]}, readable())
          ObanCrons.switched_off(%{WeeklyWorker => [ExitingEnabledModule]}, readable())
          ObanCrons.switched_off(%{NightlyWorker => [LinkedCrashModule]}, readable())

          ObanCrons.switched_off(%{NightlyWorker => [OffModule]},
            read: fn _ -> raise "bad read" end
          )
        end)

      assert log =~ "RaisingEnabledModule"
      assert log =~ "no settings"
      assert log =~ "ExitingEnabledModule"
      assert log =~ "pool_gone"
      assert log =~ "LinkedCrashModule"
      assert log =~ "bad read"
    end
  end

  describe "the updater's backfill" do
    test "puts a comment line above the entry of a switched-off module, and no other" do
      {entries, off} = declared([OffModule, OnModule, RaisingEnabledModule])

      updated = ObanConfig.ensure_module_cron_entries(@host, "my_app", entries, off)

      assert above(updated, "NightlyWorker") == @comment
      assert line(updated, "NightlyWorker") == "#{@nightly},"
      assert above(updated, "HourlyWorker") == "#{@nightly},"
      assert above(updated, "WeeklyWorker") == "#{@hourly},"
      assert length(String.split(updated, "when this was added")) == 2
      assert {:ok, _} = Code.string_to_quoted(updated)
    end

    test "the comment line sits at the entry's indentation" do
      {entries, off} = declared([OffModule])

      updated = ObanConfig.ensure_module_cron_entries(@host, "my_app", entries, off)

      assert indentation(updated, "when this was added") == indentation(updated, "NightlyWorker")
      assert indentation(updated, "NightlyWorker") == indentation(updated, "ProcessScheduled")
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

    # The comment line is not an entry: whatever it says, it declines nothing.
    test "deleting the entry but leaving its comment does not decline it" do
      {entries, off} = declared([BracedNameModule])
      # Names the caller gives are used as they are: braces in them must not matter either.
      braced = %{NightlyWorker => ["A {b}"]}

      for names <- [off, braced] do
        first = ObanConfig.ensure_module_cron_entries(@host, "my_app", entries, names)
        orphaned = delete_entry(first, "NightlyWorker")
        assert orphaned =~ "when this was added"
        refute ConfigSplice.crontab_entry_used?(orphaned, "my_app", inspect(NightlyWorker))
        _ = shell_messages()
        ObanConfig.take_declined()

        again = ObanConfig.ensure_module_cron_entries(orphaned, "my_app", entries, names)

        assert ConfigSplice.crontab_entry_used?(again, "my_app", inspect(NightlyWorker))
        assert ObanConfig.take_declined() == []
        assert notes(again) == 1
      end
    end

    test "re-adding an entry replaces the comment it left at the end of the list" do
      {entries, off} = declared([OffModule])

      for host <- [@host, String.replace(@host, "\n", "\r\n")] do
        once = ObanConfig.ensure_module_cron_entries(host, "my_app", entries, off)
        orphaned = delete_entry(once, "NightlyWorker")

        again = ObanConfig.ensure_module_cron_entries(orphaned, "my_app", entries, off)

        assert notes(again) == 1
        assert above(again, "NightlyWorker") == @comment
        assert again == once
      end
    end

    test "re-adding an entry takes its comment from above another entry" do
      {entries, off} = declared([OffModule, OffHourlyModule])
      assert [{_, HourlyWorker}, {_, NightlyWorker}] = entries
      once = ObanConfig.ensure_module_cron_entries(@host, "my_app", entries, off)
      orphaned = delete_entry(once, "HourlyWorker")
      # Left behind, it now sits on top of the other entry's comment, and says whose it is.
      assert orphaned =~ @hourly_comment <> "\n       " <> @comment

      again = ObanConfig.ensure_module_cron_entries(orphaned, "my_app", entries, off)

      assert notes(again) == 2
      assert above(again, "HourlyWorker") == @hourly_comment
      assert above(again, "NightlyWorker") == @comment
      assert again |> lines() |> Enum.at(index(again, "NightlyWorker") - 2) =~ "ProcessScheduled"
      assert {:ok, _} = Code.string_to_quoted(again)
    end

    test "re-adding an entry of a module switched on since drops the stale comment" do
      {entries, off} = declared([OffModule])
      once = ObanConfig.ensure_module_cron_entries(@host, "my_app", entries, off)
      orphaned = delete_entry(once, "NightlyWorker")

      again = ObanConfig.ensure_module_cron_entries(orphaned, "my_app", entries, %{})

      assert notes(again) == 0
      assert ConfigSplice.crontab_entry_used?(again, "my_app", inspect(NightlyWorker))
    end

    test "only the updater's own comment about that entry, in that crontab, is removed" do
      host = """
      config :other_app, Oban,
        plugins: [
          {Oban.Plugins.Cron,
           crontab: [
             #{@comment}
             {"* * * * *", Other.Tick}
           ]}
        ]

      config :my_app, Oban,
        repo: MyApp.Repo,
        plugins: [
          {Oban.Plugins.Cron,
           crontab: [
             # ops: nightly jobs are watched by the on-call rota
             #{@hourly_comment}
             {"* * * * *", MyApp.Tick}
           ]}
        ]
      """

      {entries, off} = declared([OffModule])
      updated = ObanConfig.ensure_module_cron_entries(host, "my_app", entries, off)

      assert updated =~ "# ops: nightly jobs are watched by the on-call rota"
      assert updated =~ @hourly_comment
      assert notes(updated) == 3
    end

    # Hosts format config.exs: the first run must already look the way the formatter leaves it.
    test "formatting leaves the comment where it is, the entry active and declinable" do
      {entries, off} = declared([OffModule, OnModule])
      once = ObanConfig.ensure_module_cron_entries(@host, "my_app", entries, off)
      formatted = once |> Code.format_string!() |> IO.iodata_to_binary()

      for content <- [once, formatted] do
        assert above(content, "NightlyWorker") == @comment
        assert line(content, "NightlyWorker") == "#{@nightly},"
      end

      assert ConfigSplice.crontab_entry_used?(formatted, "my_app", inspect(NightlyWorker))
      _ = shell_messages()
      ObanConfig.take_declined()
      assert ObanConfig.ensure_module_cron_entries(formatted, "my_app", entries, off) == formatted
      assert ObanConfig.take_declined() == []

      declined = String.replace(formatted, @nightly, "# " <> @nightly)
      refute declined == formatted
      assert ObanConfig.ensure_module_cron_entries(declined, "my_app", entries, off) == declined
      assert ObanConfig.take_declined() == [inspect(NightlyWorker)]
    end

    test "an entry appended after a marked one leaves the comment where it was" do
      {first, off} = declared([OffModule])
      once = ObanConfig.ensure_module_cron_entries(@host, "my_app", first, off)

      {later, none} = declared([OnModule])
      twice = ObanConfig.ensure_module_cron_entries(once, "my_app", later, none)

      assert above(twice, "NightlyWorker") == @comment
      assert line(twice, "NightlyWorker") == "#{@nightly},"
      assert above(twice, "HourlyWorker") == "#{@nightly},"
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

      assert above(updated, "NightlyWorker") == @comment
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

      assert above(updated, "NightlyWorker") == @comment
      assert {:ok, _} = Code.string_to_quoted(updated)
      refute updated =~ ~r/(?<!\r)\n/
    end

    test "two switched-off modules sharing a worker are both named" do
      {entries, off} = declared([OffModule, OtherOffModule])
      updated = ObanConfig.ensure_module_cron_entries(@host, "my_app", entries, off)

      assert above(updated, "NightlyWorker") ==
               "# PhoenixKit.Install.ObanCronSwitchedOffTest.NightlyWorker: " <>
                 "Billing and Shop were off when this was added: " <>
                 "the job is expected to do nothing until one of them is enabled"
    end

    test "nothing known about the state means no comment" do
      {entries, _, owners} = ObanCrons.declared_with_owners([OffModule])
      off = ObanCrons.switched_off(owners, unreadable())

      updated = ObanConfig.ensure_module_cron_entries(@host, "my_app", entries, off)

      assert line(updated, "NightlyWorker") == @nightly
      refute updated =~ "when this was added"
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
      assert note =~ "expected to do nothing"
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
    test "puts the comment line above the switched-off module's entry, and says so" do
      {entries, off} = declared([OffModule, OnModule, RaisingEnabledModule])

      lines = ObanConfig.generated_module_cron_lines(entries, off)

      assert lines ==
               ",\n       #{@comment}\n       #{@nightly}" <>
                 ",\n       #{@hourly}" <> ",\n       #{@weekly}"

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

  describe "ConfigSplice.append_to_list/5 with comments:" do
    @added [~s({"0 1 * * *", B}), ~s({"0 2 * * *", C})]
    @above_c %{~s({"0 2 * * *", C}) => "# about C"}
    @appended ~s(       {"0 1 * * *", B},\n       # about C\n       {"0 2 * * *", C})

    # Splices onto a Cron plugin whose `crontab:` is `list`, and returns the new list.
    defp splice(list) do
      head = "config :my_app, Oban,\n  plugins: [\n    {Oban.Plugins.Cron,\n     crontab: "
      tail = "\n     ]}\n  ]\n"
      host = head <> list <> tail

      assert {:ok, result} =
               ConfigSplice.append_to_list(host, "my_app", :crontab, @added, comments: @above_c)

      assert {:ok, _} = Code.string_to_quoted(result)
      assert ConfigSplice.preserves_original?(host, result, @added)
      assert String.starts_with?(result, head) and String.ends_with?(result, tail)

      result |> String.replace_prefix(head, "") |> String.replace_suffix(tail, "")
    end

    test "after a trailing comma" do
      list = ~s|[\n       {"* * * * *", A},|

      assert splice(list) == list <> "\n" <> @appended
    end

    test "after an end-of-line comment on the last entry, which stays with it" do
      assert splice(~s|[\n       {"* * * * *", A} # every minute|) ==
               ~s|[\n       {"* * * * *", A}, # every minute\n| <> @appended
    end

    test "when the first entry is on the line that opens the list" do
      list = ~s|[{"* * * * *", A},\n       {"5 * * * *", D}|

      assert splice(list) == list <> ",\n" <> @appended
    end

    test "after a last entry whose args are themselves lists" do
      list = ~s|[\n       {"0 * * * *", A, args: %{ids: [1, 2]}, tags: ["x"]}|

      assert splice(list) == list <> ",\n" <> @appended
    end

    test "refuses comments that are not a map, or that name an entry not being added" do
      for comments <- [[a: "# x"], "# x", %{~s({"0 3 * * *", Other}) => "# about Other"}] do
        assert_raise ArgumentError, fn ->
          ConfigSplice.append_to_list(@host, "my_app", :crontab, @added, comments: comments)
        end
      end
    end

    test "refuses a comment that is not one line starting with #" do
      for comment <- ["about C", "# about C\n{:injected}", ""] do
        assert_raise ArgumentError, fn ->
          ConfigSplice.append_to_list(@host, "my_app", :crontab, @added,
            comments: %{~s({"0 2 * * *", C}) => comment}
          )
        end
      end
    end
  end

  defp delete_entry(content, worker),
    do: String.replace(content, ~r/\r?\n[ \t]*\{"[^\r\n]*\.#{worker}\}[^\r\n]*/, "")

  defp notes(content), do: length(Regex.scan(~r/when this was added/, content))

  defp lines(content), do: String.split(content, ~r/\r?\n/)

  # The first line of code that holds `needle` (not a comment line naming it), trimmed.
  defp line(content, needle),
    do: content |> lines() |> Enum.at(index(content, needle)) |> String.trim()

  # The line above it, trimmed.
  defp above(content, needle),
    do: content |> lines() |> Enum.at(index(content, needle) - 1) |> String.trim()

  defp index(content, needle) do
    content
    |> lines()
    |> Enum.find_index(&(String.contains?(&1, needle) and String.trim(&1) =~ ~r/^[^#]/))
  end

  defp indentation(content, needle) do
    found = content |> lines() |> Enum.find(&String.contains?(&1, needle))
    byte_size(found) - byte_size(String.trim_leading(found))
  end

  defp shell_messages(acc \\ []) do
    receive do
      {:mix_shell, _kind, [message]} -> shell_messages([message | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end
end
