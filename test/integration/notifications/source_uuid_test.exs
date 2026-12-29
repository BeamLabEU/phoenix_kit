defmodule PhoenixKit.Integration.Notifications.SourceUuidTest do
  @moduledoc """
  The envelope carries `source_uuid`, a channel's idempotency key: the
  activity's or notification's uuid for a single delivery, a key derived from
  the window the digest job was inserted in for a digest, the same on every
  retry (Oban rewrites `scheduled_at` on a retry; `inserted_at` stays).
  """

  use PhoenixKit.DataCase, async: false

  alias PhoenixKit.ModuleRegistry
  alias PhoenixKit.Notifications.DeliveryWorker
  alias PhoenixKit.Notifications.DigestWorker
  alias PhoenixKit.Settings
  alias PhoenixKit.Test.ChannelsModule
  alias PhoenixKit.Test.SpecChannel
  alias PhoenixKit.Users.Auth

  setup do
    start_supervised!(
      {Oban, name: Oban, repo: PhoenixKit.Test.Repo, testing: :manual, queues: [], plugins: []}
    )

    Settings.update_boolean_setting("notifications_enabled", true)
    ModuleRegistry.register(ChannelsModule)

    Application.put_env(:phoenix_kit, :test_channels_module, channels: [SpecChannel])
    Application.put_env(:phoenix_kit, :spec_channel_listener, self())

    on_exit(fn ->
      ModuleRegistry.unregister(ChannelsModule)
      Application.delete_env(:phoenix_kit, :test_channels_module)
      Application.delete_env(:phoenix_kit, :spec_channel_listener)
    end)

    :ok
  end

  # Delivery runs in jobs of its own: the sweep, then what it queued.
  defp sweep(job) do
    result = DigestWorker.perform(job)
    Oban.drain_queue(queue: :notifications)
    result
  end

  defp register!(label) do
    {:ok, user} =
      Auth.register_user(%{
        email: "#{label}-#{System.unique_integer([:positive])}@example.com",
        password: "ValidPassword123!"
      })

    user
  end

  defp routed_user(types, cadences \\ %{}) do
    user = register!("src-rcpt")

    {:ok, user} =
      Auth.merge_user_custom_fields(
        user,
        %{
          "notification_channel:spec" => %{
            "types" => Map.new(types, &{&1, true}),
            "cadences" => cadences
          }
        },
        ensure_definitions: false
      )

    user
  end

  defp reply_entry(actor, recipient) do
    {:ok, entry} =
      PhoenixKit.Activity.log(%{
        action: "comment.replied",
        module: "comments",
        actor_uuid: actor.uuid,
        target_uuid: recipient.uuid,
        resource_type: "project",
        resource_uuid: Ecto.UUID.generate(),
        metadata: %{"title" => "Standup"}
      })

    entry
  end

  defp digest_job(cadence, inserted_at, scheduled_at \\ nil),
    do: %Oban.Job{
      args: %{"cadence" => cadence},
      inserted_at: inserted_at,
      scheduled_at: scheduled_at || inserted_at
    }

  test "an activity-driven delivery carries the activity's uuid" do
    actor = register!("src-actor")
    user = routed_user(["comments.replies"])
    entry = reply_entry(actor, user)

    changeset =
      DeliveryWorker.build(%{
        "activity_uuid" => entry.uuid,
        "recipient_uuid" => user.uuid,
        "type_key" => "comments.replies",
        "channel" => "spec"
      })

    assert :ok =
             DeliveryWorker.perform(%Oban.Job{args: Ecto.Changeset.get_field(changeset, :args)})

    assert_received {:spec_delivered, envelope}
    assert envelope.source_uuid == entry.uuid
    assert envelope.notification_uuid == nil
  end

  test "a standalone notification's delivery carries the notification's uuid" do
    user = routed_user(["account"])

    assert {:ok, %PhoenixKit.Notifications.Notification{} = notification} =
             PhoenixKit.Notifications.create(%{
               recipient_uuid: user.uuid,
               text: "Your export is ready."
             })

    changeset =
      DeliveryWorker.build(%{
        "notification_uuid" => notification.uuid,
        "recipient_uuid" => user.uuid,
        "type_key" => "account",
        "channel" => "spec"
      })

    assert :ok =
             DeliveryWorker.perform(%Oban.Job{args: Ecto.Changeset.get_field(changeset, :args)})

    assert_received {:spec_delivered, envelope}
    assert envelope.source_uuid == notification.uuid
    assert envelope.notification_uuid == notification.uuid
  end

  describe "digest" do
    setup do
      actor = register!("src-actor")
      user = routed_user(["comments.replies"], %{"comments.replies" => "hourly"})
      reply_entry(actor, user)
      %{user: user}
    end

    test "a retried job yields the same source_uuid; another window a different one", %{
      user: user
    } do
      # The next hourly tick: the reply logged in setup is in the hour before it.
      now = DateTime.utc_now()
      first = DateTime.add(%{now | minute: 0, second: 0, microsecond: {0, 6}}, 3600, :second)
      retried = DateTime.add(first, 95, :second)
      next_hour = DateTime.add(first, 3600, :second)

      # And a reply in the hour after it, for the next window's digest.
      later_entry = reply_entry(register!("src-actor-later"), user)

      Repo.update_all(
        from(e in PhoenixKit.Activity.Entry, where: e.uuid == ^later_entry.uuid),
        set: [inserted_at: DateTime.add(first, 60, :second)]
      )

      assert :ok = sweep(digest_job("hourly", first))
      assert_received {:spec_delivered, one}
      assert one.recipient_uuid == user.uuid

      assert :ok = sweep(digest_job("hourly", first, retried))
      assert_received {:spec_delivered, again}

      # The retry that Oban reschedules over the next hour is still the first window's digest.
      assert :ok = sweep(digest_job("hourly", first, next_hour))
      assert_received {:spec_delivered, rescheduled}

      assert :ok = sweep(digest_job("hourly", next_hour))
      assert_received {:spec_delivered, later}

      assert is_binary(one.source_uuid)
      assert {:ok, _} = Ecto.UUID.cast(one.source_uuid)
      assert again.source_uuid == one.source_uuid
      assert rescheduled.source_uuid == one.source_uuid
      assert later.source_uuid != one.source_uuid
    end

    test "a job that runs late counts its own window, not the period before now", %{user: user} do
      now = DateTime.utc_now()
      tick = DateTime.add(%{now | minute: 0, second: 0, microsecond: {0, 6}}, 3600, :second)
      actor = register!("src-actor-window")

      # One reply before the previous tick's window began, and one after this
      # tick: neither belongs to this job, however late it executes.
      for at <- [DateTime.add(tick, -3601, :second), DateTime.add(tick, 30, :second)] do
        entry = reply_entry(actor, user)

        Repo.update_all(from(e in PhoenixKit.Activity.Entry, where: e.uuid == ^entry.uuid),
          set: [inserted_at: at]
        )
      end

      assert DigestWorker.job_range(digest_job("hourly", tick), "hourly") ==
               {DateTime.add(tick, -3600, :second), tick}

      # Executed seven minutes late (`scheduled_at` moved by a retry).
      assert :ok =
               sweep(digest_job("hourly", tick, DateTime.add(tick, 420, :second)))

      assert_received {:spec_delivered, envelope}
      # Only the reply logged in setup.
      assert envelope.text =~ "You have 1 new"
    end

    test "the key differs by user, type and cadence" do
      at = DateTime.from_naive!(~N[2026-12-02 10:00:00], "Etc/UTC")
      key = &DigestWorker.digest_source_uuid(&1, &2, &3, at)

      base = key.("user-a", "comments.replies", "hourly")
      assert base == key.("user-a", "comments.replies", "hourly")
      refute base == key.("user-b", "comments.replies", "hourly")
      refute base == key.("user-a", "comments.likes", "hourly")
      refute base == key.("user-a", "comments.replies", "daily")
    end
  end

  test "digest_envelope/4 keeps working and carries a source_uuid" do
    envelope =
      DigestWorker.digest_envelope(
        %PhoenixKit.Users.Auth.User{uuid: Ecto.UUID.generate()},
        "comments",
        2,
        "daily"
      )

    assert is_binary(envelope.source_uuid)
  end
end
