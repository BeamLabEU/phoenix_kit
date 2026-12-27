defmodule PhoenixKit.Install.ConsoleHandoverTest do
  @moduledoc """
  The console's site side moved to `phoenix_kit_console`: a site linked with core 3.13
  keeps its row, and `mix phoenix_kit.update` and the doctor say which package to add.
  The updater also removes the crontab line naming core's old watchdog, and core keeps a
  no-op module under that name so a host that boots before updating still starts.
  """
  use PhoenixKit.DataCase, async: false

  alias Mix.Tasks.PhoenixKit.Doctor
  alias PhoenixKit.ConsoleAgent.WatchdogWorker
  alias PhoenixKit.Install.ConsoleHandover
  alias PhoenixKit.Install.ObanConfig
  alias PhoenixKit.Integrations.KeyRotation
  alias PhoenixKit.Test.Repo

  defp insert_link! do
    Repo.query!("""
    INSERT INTO phoenix_kit_console_agent_links
      (console_url, public_key, key_id, private_key, bound_url, status)
    VALUES ('https://console.example', 'pk', 'kid', 'enc:v1:x', 'https://shop.example', 'active')
    """)
  end

  describe "status/3" do
    test "no link row: nothing to say, with or without the package" do
      assert ConsoleHandover.status(Repo, "public", fn -> false end) == :no_links
      assert ConsoleHandover.status(Repo, "public", fn -> true end) == :no_links
    end

    test "a link row and no package: names the package to add" do
      insert_link!()
      assert {:module_missing, 1} = ConsoleHandover.status(Repo, "public", fn -> false end)
      assert ConsoleHandover.status(Repo, "public", fn -> true end) == :module_installed

      message = ConsoleHandover.missing_module_message(1)
      assert message =~ "phoenix_kit_console"
      assert message =~ "mix phoenix_kit.update --yes"
      assert message =~ "nothing needs linking again"
    end

    test "no table at all (a schema core never built): no links" do
      Repo.query!("CREATE SCHEMA IF NOT EXISTS pk_handover_empty")
      assert ConsoleHandover.status(Repo, "pk_handover_empty", fn -> false end) == :no_links
    end
  end

  describe "the doctor" do
    test "warns while a link waits for the package, passes once it is there" do
      insert_link!()

      assert {:warn, message} = Doctor.check_console_handover("public", [], fn -> false end)
      assert message =~ "phoenix_kit_console"

      assert {:pass, _} = Doctor.check_console_handover("public", [], fn -> true end)
    end

    test "names a crontab that still runs core's old watchdog" do
      config = [
        plugins: [
          {Oban.Plugins.Cron, crontab: [{"*/15 * * * *", PhoenixKit.ConsoleAgent.WatchdogWorker}]}
        ]
      ]

      assert {:warn, message} = Doctor.check_console_handover("public", config, fn -> true end)
      assert message =~ "PhoenixKit.ConsoleAgent.WatchdogWorker"
      assert message =~ "mix phoenix_kit.update removes it"
    end
  end

  describe "drop_retired_cron_entries/2" do
    test "removes the line the updater wrote, and nothing else" do
      content = """
      config :my_app, Oban,
        plugins: [
          {Oban.Plugins.Cron,
           crontab: [
             {"55 4 * * *", PhoenixKit.Handoff.PruneWorker},
             {"*/15 * * * *", PhoenixKit.ConsoleAgent.WatchdogWorker},
             {"0 * * * *", PhoenixKit.Notifications.DigestWorker, args: %{cadence: "hourly"}}
           ]}
        ]
      """

      updated =
        ExUnit.CaptureIO.capture_io(fn ->
          send(self(), {:out, ObanConfig.drop_retired_cron_entries(content, "my_app")})
        end)

      assert updated =~ "moved to phoenix_kit_console"
      assert_received {:out, out}
      refute out =~ "ConsoleAgent"
      assert out =~ "PhoenixKit.Handoff.PruneWorker},\n"
      assert out =~ "DigestWorker"
      assert {:ok, _} = Code.string_to_quoted(out)
    end

    test "removes the last-entry shape v3.13.0 appended without a trailing comma" do
      content = """
      config :my_app, Oban,
        plugins: [
          {Oban.Plugins.Cron,
           crontab: [
             {"55 4 * * *", PhoenixKit.Handoff.PruneWorker},
             {"*/15 * * * *", PhoenixKit.ConsoleAgent.WatchdogWorker}
           ]}
        ]
      """

      said =
        ExUnit.CaptureIO.capture_io(fn ->
          send(self(), {:out, ObanConfig.drop_retired_cron_entries(content, "my_app")})
        end)

      assert said =~ "moved to phoenix_kit_console"
      assert_received {:out, out}
      refute out =~ "ConsoleAgent"
      assert out =~ "PhoenixKit.Handoff.PruneWorker}\n"
      assert {:ok, _} = Code.string_to_quoted(out)
    end

    test "leaves a shape it did not write, says so, and records a manual step" do
      ObanConfig.take_manual_steps()

      content = """
      config :my_app, Oban,
        plugins: [
          {Oban.Plugins.Cron,
           crontab: [{"55 4 * * *", PhoenixKit.Handoff.PruneWorker}, {"*/15 * * * *", PhoenixKit.ConsoleAgent.WatchdogWorker}]}
        ]
      """

      said =
        ExUnit.CaptureIO.capture_io(fn ->
          assert ObanConfig.drop_retired_cron_entries(content, "my_app") == content
        end)

      assert said =~ "by hand"

      assert [{"Remove PhoenixKit.ConsoleAgent.WatchdogWorker from the Oban crontab", _}] =
               ObanConfig.take_manual_steps()
    end

    test "a line whose removal would break the file is left, and named" do
      content = """
      config :my_app, Oban,
        plugins: [
          {Oban.Plugins.Cron,
           crontab: [
             if(config_env() == :prod,
               do:
                 {"*/15 * * * *", PhoenixKit.ConsoleAgent.WatchdogWorker},
               else: {"0 * * * *", MyApp.DevWorker})
           ]}
        ]
      """

      said =
        ExUnit.CaptureIO.capture_io(fn ->
          assert ObanConfig.drop_retired_cron_entries(content, "my_app") == content
        end)

      assert said =~ "by hand"
    end

    test "a crontab without it is returned as it was" do
      content = ~s|config :my_app, Oban, plugins: [{Oban.Plugins.Cron, crontab: []}]\n|
      assert ObanConfig.drop_retired_cron_entries(content, "my_app") == content
    end
  end

  test "key rotation covers the link key while no module declares it" do
    assert {:ok, columns} = KeyRotation.declared_columns()

    assert {PhoenixKit, "phoenix_kit_console_agent_links", "uuid", "private_key"} in columns
  end

  test "the old watchdog's name still loads, as a worker that does nothing" do
    assert Code.ensure_loaded?(WatchdogWorker)
    assert WatchdogWorker.perform(%Oban.Job{}) == :ok
    refute Code.ensure_loaded?(PhoenixKit.ConsoleAgent)
  end

  describe "Doctor checks" do
    alias Mix.Tasks.PhoenixKit.Doctor

    test "check_missing_cron/3 passes when Oban 2.24 cron: false is set" do
      assert {:pass, msg} =
               Doctor.check_missing_cron(
                 [queues: [default: 10], cron: false],
                 ["PhoenixKit.Notifications.DigestWorker"],
                 ""
               )

      assert msg =~ "cron: false"
    end

    test "check_console_handover/3 detects WatchdogWorker past inspect/1's 50-element limit" do
      filler =
        for i <- 1..60 do
          {"0 * * * *", Module.concat([FillerWorker, "W#{i}"])}
        end

      oban_config = [
        plugins: [
          {Oban.Plugins.Cron,
           crontab: filler ++ [{"*/15 * * * *", PhoenixKit.ConsoleAgent.WatchdogWorker}]}
        ]
      ]

      assert {:warn, msg} = Doctor.check_console_handover("public", oban_config, fn -> false end)
      assert msg =~ "PhoenixKit.ConsoleAgent.WatchdogWorker"
    end
  end
end
