defmodule PhoenixKit.Integration.Notifications.ConfiguredFailureTest do
  @moduledoc """
  A channel whose `configured?/2` fails when a delivery job asks: the job
  fails, so Oban retries it — it is not discarded as "not configured". The
  digest sweep keeps its per-user guard.
  """

  use PhoenixKit.DataCase, async: false

  import ExUnit.CaptureLog

  alias PhoenixKit.ModuleRegistry
  alias PhoenixKit.Notifications.Channels
  alias PhoenixKit.Notifications.DeliveryWorker
  alias PhoenixKit.Notifications.DigestWorker
  alias PhoenixKit.Settings
  alias PhoenixKit.Test.ChannelsModule
  alias PhoenixKit.Test.RaisingChannel
  alias PhoenixKit.Test.SpecChannel
  alias PhoenixKit.Users.Auth

  setup do
    Settings.update_boolean_setting("notifications_enabled", true)
    Channels.reset_warnings()
    ModuleRegistry.register(ChannelsModule)

    Application.put_env(:phoenix_kit, :test_channels_module,
      channels: [RaisingChannel, SpecChannel]
    )

    Application.put_env(:phoenix_kit, :spec_channel_listener, self())

    on_exit(fn ->
      ModuleRegistry.unregister(ChannelsModule)
      Application.delete_env(:phoenix_kit, :test_channels_module)
      Application.delete_env(:phoenix_kit, :spec_channel_listener)
    end)

    :ok
  end

  defp register!(label) do
    {:ok, user} =
      Auth.register_user(%{
        email: "#{label}-#{System.unique_integer([:positive])}@example.com",
        password: "ValidPassword123!"
      })

    user
  end

  defp routed_user(channel_keys, cadence) do
    {:ok, user} =
      Auth.merge_user_custom_fields(
        register!("conf-rcpt"),
        Map.new(channel_keys, fn key ->
          {"notification_channel:#{key}",
           %{
             "types" => %{"comments.replies" => true},
             "cadences" => %{"comments.replies" => cadence}
           }}
        end),
        ensure_definitions: false
      )

    user
  end

  defp reply_entry(recipient) do
    {:ok, entry} =
      PhoenixKit.Activity.log(%{
        action: "comment.replied",
        module: "comments",
        actor_uuid: register!("conf-actor").uuid,
        target_uuid: recipient.uuid,
        resource_type: "project",
        resource_uuid: Ecto.UUID.generate(),
        metadata: %{"title" => "Standup"}
      })

    entry
  end

  test "a delivery job whose channel fails in configured?/2 fails, it is not discarded" do
    user = routed_user(["raising"], "immediate")
    entry = reply_entry(user)

    changeset =
      DeliveryWorker.build(%{
        "activity_uuid" => entry.uuid,
        "recipient_uuid" => user.uuid,
        "type_key" => "comments.replies",
        "channel" => "raising"
      })

    job = %Oban.Job{args: Ecto.Changeset.get_field(changeset, :args)}

    assert_raise RuntimeError, "configured? failed", fn -> DeliveryWorker.perform(job) end
  end

  test "the digest sweep guards each user: a failing channel is logged by the worker and spares the rest" do
    failing = routed_user(["raising"], "hourly")
    working = routed_user(["spec"], "hourly")
    reply_entry(failing)
    reply_entry(working)

    log =
      capture_log(fn ->
        assert :ok =
                 DigestWorker.perform(%Oban.Job{
                   args: %{"cadence" => "hourly"},
                   scheduled_at: DateTime.utc_now()
                 })
      end)

    assert log =~ "[DigestWorker] user #{failing.uuid} failed"
    assert_received {:spec_delivered, %{recipient_uuid: recipient}}
    assert recipient == working.uuid
  end
end
