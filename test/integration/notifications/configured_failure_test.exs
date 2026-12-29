defmodule PhoenixKit.Integration.Notifications.ConfiguredFailureTest do
  @moduledoc """
  A channel whose `configured?/2` fails when a delivery job asks: the job
  fails, so Oban retries it — it is not discarded as "not configured". The
  digest sweep keeps its per-user guard, and a channel that fails there costs
  the same user none of their other channels.
  """

  use PhoenixKit.DataCase, async: false

  import ExUnit.CaptureLog

  alias PhoenixKit.ModuleRegistry
  alias PhoenixKit.Notifications.Channels
  alias PhoenixKit.Notifications.DeliveryWorker
  alias PhoenixKit.Notifications.DigestWorker
  alias PhoenixKit.Notifications.Routing
  alias PhoenixKit.Settings
  alias PhoenixKit.Test.ChannelsModule
  alias PhoenixKit.Test.DeliverRaisingChannel
  alias PhoenixKit.Test.RaisingChannel
  alias PhoenixKit.Test.Repo
  alias PhoenixKit.Test.SpecChannel
  alias PhoenixKit.Users.Auth

  setup do
    start_supervised!(
      {Oban, name: Oban, repo: PhoenixKit.Test.Repo, testing: :manual, queues: [], plugins: []}
    )

    Settings.update_boolean_setting("notifications_enabled", true)
    Channels.reset_warnings()
    ModuleRegistry.register(ChannelsModule)

    Application.put_env(:phoenix_kit, :test_channels_module,
      channels: [RaisingChannel, DeliverRaisingChannel, SpecChannel]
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

  defp run_digest do
    # Logging the activity already routed it through the failing channel, and
    # that warning took the minute's slot: the digest's own would be throttled.
    Channels.reset_warnings()

    capture_log(fn ->
      assert :ok =
               DigestWorker.perform(%Oban.Job{
                 args: %{"cadence" => "hourly"},
                 # The tick after the entries just logged: a job counts up to
                 # the minute it was inserted in.
                 inserted_at: DateTime.add(DateTime.utc_now(), 60, :second),
                 scheduled_at: DateTime.utc_now()
               })

      Oban.drain_queue(queue: :notifications)
    end)
  end

  test "a channel that fails in configured?/2 is left to the delivery job, and spares the rest" do
    failing = routed_user(["raising"], "hourly")
    working = routed_user(["spec"], "hourly")
    reply_entry(failing)
    reply_entry(working)

    log = run_digest()

    assert log =~ "RaisingChannel.configured?/2 failed"
    assert_received {:spec_delivered, %{recipient_uuid: recipient}}
    assert recipient == working.uuid
    refute_received {:spec_delivered, _}

    # Its job asks again, and Oban retries it.
    assert [%{state: "retryable"}] =
             Enum.filter(Repo.all(Oban.Job), &(&1.args["channel"] == "raising"))
  end

  test "the same user's healthy channel is delivered after a channel that fails in configured?/2" do
    user = routed_user(["raising", "spec"], "hourly")
    reply_entry(user)

    run_digest()

    assert_received {:spec_delivered, %{recipient_uuid: recipient}}
    assert recipient == user.uuid
  end

  test "the same user's healthy channel is delivered after a channel that fails in deliver/2" do
    # A small map is walked in key order: "deliver_raising" comes before "spec".
    user = routed_user(["deliver_raising", "spec"], "hourly")
    reply_entry(user)

    log = run_digest()

    assert log =~ "DeliverRaisingChannel failed to deliver a digest to #{user.uuid}"
    assert_received {:spec_delivered, %{recipient_uuid: recipient}}
    assert recipient == user.uuid
  end

  defp channels_routed(user) do
    user
    |> Routing.targets_for_type("comments.replies")
    |> Enum.map(&elem(&1, 0))
  end

  describe "the channel of a disabled module" do
    # The settings no longer show it, so its user could not switch it off.
    setup do
      Application.put_env(:phoenix_kit, :test_channels_module,
        enabled: false,
        channels: [SpecChannel]
      )

      :ok
    end

    test "is not routed to" do
      user = routed_user(["spec"], "immediate")

      refute SpecChannel in channels_routed(user)

      Application.put_env(:phoenix_kit, :test_channels_module, channels: [SpecChannel])
      assert SpecChannel in channels_routed(user)
    end

    test "gets no digest" do
      user = routed_user(["spec"], "hourly")
      reply_entry(user)

      run_digest()

      refute_received {:spec_delivered, _}
    end

    test "a delivery job queued before the module was switched off is discarded" do
      user = routed_user(["spec"], "immediate")
      entry = reply_entry(user)

      changeset =
        DeliveryWorker.build(%{
          "activity_uuid" => entry.uuid,
          "recipient_uuid" => user.uuid,
          "type_key" => "comments.replies",
          "channel" => "spec"
        })

      job = %Oban.Job{args: Ecto.Changeset.get_field(changeset, :args)}

      assert :ok = DeliveryWorker.perform(job)
      refute_received {:spec_delivered, _}

      Application.put_env(:phoenix_kit, :test_channels_module, channels: [SpecChannel])
      assert :ok = DeliveryWorker.perform(job)
      assert_received {:spec_delivered, _}
    end
  end
end
