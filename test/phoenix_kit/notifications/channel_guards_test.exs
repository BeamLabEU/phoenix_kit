defmodule PhoenixKit.Notifications.ChannelGuardsTest do
  # No database: what keeps one broken module channel from breaking the rest.
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias PhoenixKit.ModuleRegistry
  alias PhoenixKit.Notifications.Channels
  alias PhoenixKit.Notifications.Channels.Email
  alias PhoenixKit.Test.ChannelsModule
  alias PhoenixKit.Test.RaisingChannel
  alias PhoenixKit.Test.SpecChannel

  defmodule NoConfigured do
    # A channel that does not have `configured?/2`, which the behaviour requires.
    def key, do: "no_configured"
  end

  defmodule SpecDuplicate do
    def key, do: "spec"
  end

  setup do
    Channels.reset_warnings()
    ModuleRegistry.register(ChannelsModule)

    on_exit(fn ->
      ModuleRegistry.unregister(ChannelsModule)
      Application.delete_env(:phoenix_kit, :test_channels_module)
    end)

    :ok
  end

  defp configure(opts), do: Application.put_env(:phoenix_kit, :test_channels_module, opts)

  describe "target?/3" do
    test "a module channel without configured?/2 is not a target, enabled module or not" do
      configure(enabled: true, channels: [NoConfigured])
      assert NoConfigured in Channels.shown()
      refute Channels.target?(NoConfigured, "u", %{})

      configure(enabled: false, channels: [NoConfigured])
      refute Channels.target?(NoConfigured, "u", %{})
    end

    test "a module channel whose configured?/2 raises stays a target while its module is enabled" do
      configure(enabled: true, channels: [RaisingChannel])

      capture_log(fn -> assert Channels.target?(RaisingChannel, "u", %{}) end)

      configure(enabled: false, channels: [RaisingChannel])
      capture_log(fn -> refute Channels.target?(RaisingChannel, "u", %{}) end)
    end

    test "a module channel that answers is believed" do
      configure(enabled: true, channels: [SpecChannel])
      assert Channels.target?(SpecChannel, "u", %{})
    end

    test "a core channel is asked as before" do
      assert Channels.target?(Email, "u", %{}) == Email.configured?("u", %{})
    end
  end

  describe "the registry's own warnings" do
    test "a duplicate key is warned about once a minute, however often shown/0 runs" do
      configure(enabled: true, channels: [SpecChannel, SpecDuplicate])

      log = capture_log(fn -> for _ <- 1..5, do: Channels.shown() end)

      assert length(Regex.scan(~r/duplicate channel key "spec"/, log)) == 1
    end

    test "a notification_channels/0 that fails is warned about once a minute too" do
      defmodule FailingModule do
        def module_key, do: "failing_channels"
        def module_name, do: "Failing channels"
        def enabled?, do: true
        def notification_channels, do: raise("no channels today")
      end

      ModuleRegistry.register(FailingModule)
      on_exit(fn -> ModuleRegistry.unregister(FailingModule) end)

      log = capture_log(fn -> for _ <- 1..5, do: Channels.shown() end)

      # Once a minute, and by class only: the message can carry data.
      assert length(Regex.scan(~r/notification_channels\/0 failed: RuntimeError/, log)) == 1
      refute log =~ "no channels today"
    end
  end

  describe "the warning throttle" do
    defp cell(channel, fun), do: :persistent_term.get({Channels, :warned, {channel, fun}})

    test "logs once, again after reset_warnings/0" do
      log = capture_log(fn -> for _ <- 1..5, do: Channels.label(RaisingChannel) end)
      assert length(Regex.scan(~r/RaisingChannel\.label\/0 failed/, log)) == 1

      Channels.reset_warnings()
      assert capture_log(fn -> Channels.label(RaisingChannel) end) =~ "label/0 failed"
    end

    test "does not update its persistent term on later warnings (that would scan every process)" do
      capture_log(fn -> Channels.label(RaisingChannel) end)
      first = cell(RaisingChannel, :label)

      Channels.reset_warnings()
      capture_log(fn -> Channels.label(RaisingChannel) end)
      capture_log(fn -> Channels.label(RaisingChannel) end)

      assert cell(RaisingChannel, :label) === first
    end
  end
end
