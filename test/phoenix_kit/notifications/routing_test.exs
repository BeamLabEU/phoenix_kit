defmodule PhoenixKit.Notifications.RoutingTest do
  use PhoenixKit.DataCase, async: false

  import ExUnit.CaptureLog

  alias PhoenixKit.ModuleRegistry
  alias PhoenixKit.Notifications
  alias PhoenixKit.Notifications.Channels
  alias PhoenixKit.Notifications.Routing
  alias PhoenixKit.Settings
  alias PhoenixKit.Test.ChannelsModule
  alias PhoenixKit.Test.RaisingChannel
  alias PhoenixKit.Test.SpecChannel
  alias PhoenixKit.Users.Auth

  setup do
    ModuleRegistry.register(ChannelsModule)

    Application.put_env(:phoenix_kit, :test_channels_module,
      channels: [RaisingChannel, SpecChannel]
    )

    on_exit(fn ->
      ModuleRegistry.unregister(ChannelsModule)
      Application.delete_env(:phoenix_kit, :test_channels_module)
    end)

    :ok
  end

  defp config_for(channel_keys, type_key) do
    Map.new(channel_keys, fn key ->
      {"notification_channel:#{key}", %{"types" => %{type_key => true}}}
    end)
  end

  setup do
    Channels.reset_warnings()
    :ok
  end

  defmodule ShadowSpec do
    def key, do: "spec"
    def configured?(_user_uuid, _config), do: true
  end

  defmodule LaterSpecModule do
    def module_key, do: "later_spec"
    def enabled?, do: true
    def notification_channels, do: [PhoenixKit.Test.SpecChannel]
  end

  test "a channel that raises in configured?/2 costs the other channels nothing" do
    user = %{
      uuid: "00000000-0000-7000-8000-000000000001",
      custom_fields: config_for(~w(raising spec), "comments")
    }

    log =
      capture_log(fn ->
        # The failing channel stays a target: its delivery job asks again and
        # Oban retries it, so a failure of the moment loses nothing.
        assert [{RaisingChannel, _}, {SpecChannel, _}] =
                 Routing.targets_for_type(user, "comments")
      end)

    assert log =~ "RaisingChannel"
  end

  test "an enabled module still delivers a key a disabled module claimed first" do
    # `list/0` keeps the earlier disabled module. `shown/0` never sees it, so
    # the later enabled module owns the key a person can switch. Immediate
    # delivery has to ask that module.
    Application.put_env(:phoenix_kit, :test_channels_module,
      enabled: false,
      channels: [ShadowSpec]
    )

    ModuleRegistry.register(LaterSpecModule)
    on_exit(fn -> ModuleRegistry.unregister(LaterSpecModule) end)

    user = %{
      uuid: "00000000-0000-7000-8000-000000000002",
      custom_fields: config_for(~w(spec), "comments")
    }

    capture_log(fn ->
      assert ShadowSpec in Channels.list()
      refute SpecChannel in Channels.list()
    end)

    assert SpecChannel in Channels.shown()
    assert [{SpecChannel, _}] = Routing.targets_for_type(user, "comments")
  end

  test "the in-app row is still created for a user routed to a failing channel" do
    Settings.update_boolean_setting("notifications_enabled", true)

    {:ok, actor} =
      Auth.register_user(%{
        email: "routing-actor-#{System.unique_integer([:positive])}@example.com",
        password: "ValidPassword123!"
      })

    {:ok, recipient} =
      Auth.register_user(%{
        email: "routing-rcpt-#{System.unique_integer([:positive])}@example.com",
        password: "ValidPassword123!"
      })

    {:ok, recipient} =
      Auth.merge_user_custom_fields(
        recipient,
        config_for(~w(raising spec), "comments.replies"),
        ensure_definitions: false
      )

    {:ok, entry} =
      PhoenixKit.Activity.log(%{
        action: "comment.replied",
        module: "comments",
        actor_uuid: actor.uuid,
        resource_type: "project",
        resource_uuid: Ecto.UUID.generate(),
        metadata: %{"title" => "Standup"}
      })

    capture_log(fn ->
      assert [{:ok, %Notifications.Notification{}}] =
               Notifications.fan_out_from_activity(entry, [recipient.uuid])
    end)
  end

  test "a raise inside the target check answers no targets, logged by class only" do
    # A map without custom_fields makes ChannelConfig.all_for/1 raise
    # (KeyError). Fail-closed means no targets for the ask — not a crashed
    # creation that costs the recipient's in-app row.
    user = %{uuid: "00000000-0000-7000-8000-000000000003"}

    log =
      capture_log(fn ->
        assert Routing.targets_for_type(user, "comments") == []
        assert Routing.targets_for_action(user, "comment.replied") == []
      end)

    assert log =~ "target check failed: KeyError"
    # The class only: the exception's message names the missing key.
    refute log =~ "custom_fields"
  end
end
