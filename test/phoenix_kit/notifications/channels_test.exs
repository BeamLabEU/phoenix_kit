defmodule PhoenixKit.Notifications.ChannelsTest do
  use PhoenixKit.DataCase, async: false

  import ExUnit.CaptureLog

  alias PhoenixKit.ModuleRegistry
  alias PhoenixKit.Notifications.Channels
  alias PhoenixKit.Notifications.Channels.Email
  alias PhoenixKit.Test.ChannelsModule
  alias PhoenixKit.Test.RaisingChannel
  alias PhoenixKit.Test.SpecChannel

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

  defmodule OfflineModule do
    def enabled?, do: true
    def notification_channels, do: exit(:noproc)
  end

  test "a module that exits during discovery cannot hide the remaining channels" do
    ModuleRegistry.register(OfflineModule)
    on_exit(fn -> ModuleRegistry.unregister(OfflineModule) end)
    configure(channels: [SpecChannel])

    assert capture_log(fn -> assert SpecChannel in Channels.shown() end) =~
             "OfflineModule.notification_channels/0 failed"
  end

  describe "list/0 and shown/0" do
    test "a disabled module's channel is listed but not shown" do
      configure(enabled: false, channels: [SpecChannel])

      assert SpecChannel in Channels.list()
      refute SpecChannel in Channels.shown()
      assert Email in Channels.shown()
    end

    test "an enabled module's channel is in both, after core's" do
      configure(enabled: true, channels: [SpecChannel])

      assert SpecChannel in Channels.list()
      assert SpecChannel in Channels.shown()
      assert List.last(Channels.shown()) == SpecChannel
    end

    test "get_shown/1 finds a shown channel by key and nothing else" do
      configure(enabled: true, channels: [SpecChannel])
      assert Channels.get_shown("spec") == SpecChannel
      assert Channels.get_shown("email") == Email

      configure(enabled: false, channels: [SpecChannel])
      assert Channels.get_shown("spec") == nil
      assert Channels.get("spec") == SpecChannel
    end
  end

  describe "message_spec/1" do
    test "a channel that describes its wording answers its spec" do
      assert Channels.message_spec(SpecChannel) == %{
               parts: ["text"],
               variables: ~w(title text url),
               limits: %{"text" => 480}
             }
    end

    test "a channel without the callback has no spec" do
      assert Channels.message_spec(Email) == nil
    end

    defmodule Malformed do
      def key, do: "malformed"
      def message_spec, do: %{parts: ["text"], variables: ["text"], limits: %{}}
    end

    defmodule BadPartName do
      def key, do: "badpart"
      def message_spec, do: %{parts: ["Te xt"], variables: [], limits: %{"Te xt" => 10}}
    end

    defmodule ReservedPart do
      def key, do: "reserved"

      def message_spec,
        do: %{parts: ["updated_by"], variables: [], limits: %{"updated_by" => 10}}
    end

    defmodule NotAMap do
      def key, do: "notamap"
      def message_spec, do: :nope
    end

    test "a spec that does not have the shape is no spec, with a warning" do
      for mod <- [Malformed, BadPartName, ReservedPart, NotAMap] do
        log = capture_log(fn -> assert Channels.message_spec(mod) == nil end)
        assert log =~ inspect(mod)
      end
    end
  end

  describe "calls into a channel that fails" do
    test "every one degrades and logs a warning, and nothing raises" do
      log =
        capture_log(fn ->
          assert Channels.label(RaisingChannel) == "raising"
          assert Channels.icon(RaisingChannel) == nil
          assert Channels.configured?(RaisingChannel, "user-uuid", %{}) == false
          assert Channels.connect_path(RaisingChannel) == nil
          assert Channels.message_spec(RaisingChannel) == nil
          assert Channels.message_defaults(RaisingChannel, "en") == %{}
          assert Channels.message_preview(RaisingChannel, %{}, %{}, "en") == nil
          assert Channels.message_note(RaisingChannel, %{}, "en") == nil
        end)

      assert log =~ "[warning]"
      assert log =~ "RaisingChannel"
    end

    test "a healthy channel's answers pass through" do
      assert Channels.label(SpecChannel) == "Spec channel"
      assert Channels.icon(SpecChannel) == "hero-chat-bubble-left"
      assert Channels.configured?(SpecChannel, "user-uuid", %{}) == true
      assert Channels.connect_path(SpecChannel) == "/spec/connect"

      assert Channels.message_defaults(SpecChannel, "en") == %{
               "text" => "{{title}}: {{text}} {{url}}"
             }

      assert Channels.message_preview(SpecChannel, %{"text" => "hi"}, %{text: "x"}, "en") =~
               "PREVIEW hi"

      assert Channels.message_note(SpecChannel, %{"text" => "hi"}, "en") =~ "NOTE 2"
    end

    test "core channels without the optional callbacks answer nil" do
      assert Channels.message_defaults(Email, "en") == %{}
      assert Channels.message_preview(Email, %{}, %{}, "en") == nil
      assert Channels.message_note(Email, %{}, "en") == nil
    end
  end

  describe "warnings are throttled" do
    test "one per channel and call, until forgotten" do
      log =
        capture_log(fn ->
          for _ <- 1..5, do: Channels.label(RaisingChannel)
          for _ <- 1..5, do: Channels.icon(RaisingChannel)
        end)

      assert length(Regex.scan(~r/RaisingChannel\.label\/0 failed/, log)) == 1
      assert length(Regex.scan(~r/RaisingChannel\.icon\/0 failed/, log)) == 1

      Channels.reset_warnings()
      assert capture_log(fn -> Channels.label(RaisingChannel) end) =~ "label/0 failed"
    end
  end

  describe "target?/3" do
    test "a channel that fails stays a target while its module is enabled, not after" do
      configure(enabled: true, channels: [RaisingChannel])

      assert capture_log(fn -> assert Channels.target?(RaisingChannel, "u", %{}) end) =~
               "configured?/2 failed"

      configure(enabled: false, channels: [RaisingChannel])
      Channels.reset_warnings()
      capture_log(fn -> refute Channels.target?(RaisingChannel, "u", %{}) end)
    end

    test "the channel of a disabled module is no target, however it answers" do
      # Hidden from the settings, it could not be switched off there.
      configure(enabled: false, channels: [SpecChannel])

      refute Channels.target?(SpecChannel, "u", %{})
    end

    test "one that answers is believed" do
      configure(enabled: true, channels: [SpecChannel])

      assert Channels.target?(SpecChannel, "u", %{})
    end

    test "a core channel is asked as before" do
      assert Channels.target?(Email, "u", %{}) == Email.configured?("u", %{})
    end
  end

  describe "nonsense specs and defaults degrade" do
    defp with_spec(spec, fun) do
      Process.put(:spec_channel_specs, [spec])
      capture_log(fn -> fun.() end)
    after
      Process.delete(:spec_channel_specs)
    end

    @good %{parts: ["text"], variables: ["text"], limits: %{"text" => 10}}

    test "each is no spec, and nothing raises" do
      nonsense = [
        %{@good | parts: []},
        %{@good | parts: ["text", "text"], limits: %{"text" => 10}},
        %{@good | parts: ["subject"], limits: %{"subject" => 10}},
        %{@good | parts: ["markdown"], limits: %{"markdown" => 10}},
        %{@good | parts: [:text]},
        %{@good | parts: "text"},
        %{@good | limits: %{"text" => "10"}},
        %{@good | limits: %{"text" => 0}},
        %{@good | limits: %{"text" => -3}},
        %{@good | limits: %{"text" => 10.0}},
        %{@good | limits: %{text: 10}},
        %{@good | limits: [{"text", 10}]},
        %{@good | variables: "text"},
        %{@good | variables: [:text]},
        %{@good | variables: ["{{text}}"]},
        [parts: ["text"], variables: [], limits: %{"text" => 10}],
        %{"parts" => ["text"], "variables" => [], "limits" => %{"text" => 10}},
        %{parts: ["text"]},
        "text",
        42
      ]

      for spec <- nonsense do
        with_spec(spec, fn -> assert Channels.message_spec(SpecChannel) == nil end)
      end
    end

    test "the warning does not print a huge spec whole" do
      spec = %{
        @good
        | variables: Enum.map(1..500, &"variable_#{&1}_#{String.duplicate("x", 50)}") ++ [:bad]
      }

      log = with_spec(spec, fn -> assert Channels.message_spec(SpecChannel) == nil end)

      assert log =~ "is not a spec"
      assert byte_size(log) < 1_500
    end

    test "a very large limit is accepted" do
      spec = %{@good | limits: %{"text" => 1_000_000_000_000}}
      with_spec(spec, fn -> assert Channels.message_spec(SpecChannel) == spec end)
    end

    test "defaults that are not a map of strings degrade to what is usable" do
      for {given, expected} <- [
            {%{"text" => "a", "extra" => "b"}, %{"text" => "a", "extra" => "b"}},
            {%{"text" => 5, "x" => "y"}, %{"x" => "y"}},
            {%{text: "a"}, %{}},
            {nil, %{}},
            {["text"], %{}},
            {"text", %{}}
          ] do
        Process.put(:spec_channel_defaults, given)
        assert Channels.message_defaults(SpecChannel, "en") == expected
      end

      Process.delete(:spec_channel_defaults)
    end
  end
end
