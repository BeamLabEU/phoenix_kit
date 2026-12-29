defmodule PhoenixKit.Integration.Notifications.DigestDeliveryTest do
  @moduledoc """
  A digest is delivered by a job of its own: one per recipient, type, window and
  channel, retried while the channel fails for a while and given up on when the
  summary is stale. The sweep counts and queues, and posts the inbox summary
  itself, once a window.
  """

  use PhoenixKit.DataCase, async: false

  import ExUnit.CaptureLog

  alias PhoenixKit.ModuleRegistry
  alias PhoenixKit.Notifications
  alias PhoenixKit.Notifications.DigestWorker
  alias PhoenixKit.Notifications.Notification
  alias PhoenixKit.Settings
  alias PhoenixKit.Test.ChannelsModule
  alias PhoenixKit.Test.Repo
  alias PhoenixKit.Users.Auth

  @type_key "comments.replies"

  defmodule ScriptedChannel do
    @moduledoc false
    @behaviour PhoenixKit.Notifications.Channel

    @impl true
    def key, do: "scripted"
    @impl true
    def label, do: "Scripted"
    @impl true
    def icon, do: "hero-bell"
    @impl true
    def configured?(_user_uuid, _config), do: true

    # Reports every call, then answers what the test queued, and `:ok` after.
    @impl true
    def deliver(envelope, _config) do
      send(Application.get_env(:phoenix_kit, :spec_channel_listener), {:scripted, envelope})

      case Application.get_env(:phoenix_kit, :scripted_answers, []) do
        [answer | rest] ->
          Application.put_env(:phoenix_kit, :scripted_answers, rest)
          answer.()

        [] ->
          :ok
      end
    end
  end

  setup do
    start_supervised!(
      {Oban, name: Oban, repo: PhoenixKit.Test.Repo, testing: :manual, queues: [], plugins: []}
    )

    Settings.update_boolean_setting("notifications_enabled", true)
    ModuleRegistry.register(ChannelsModule)
    Application.put_env(:phoenix_kit, :test_channels_module, channels: [ScriptedChannel])
    Application.put_env(:phoenix_kit, :spec_channel_listener, self())

    on_exit(fn ->
      ModuleRegistry.unregister(ChannelsModule)
      Application.delete_env(:phoenix_kit, :test_channels_module)
      Application.delete_env(:phoenix_kit, :spec_channel_listener)
      Application.delete_env(:phoenix_kit, :scripted_answers)
    end)

    :ok
  end

  defp answers(list), do: Application.put_env(:phoenix_kit, :scripted_answers, list)

  defp register!(label) do
    {:ok, user} =
      Auth.register_user(%{
        email: "#{label}-#{System.unique_integer([:positive])}@example.com",
        password: "ValidPassword123!"
      })

    user
  end

  @on_channel %{
    "notification_channel:scripted" => %{
      "types" => %{@type_key => true},
      "cadences" => %{@type_key => "daily"}
    }
  }
  @in_inbox %{"notification_channel:inapp" => %{"cadences" => %{@type_key => "daily"}}}

  # A recipient with one event to report.
  defp recipient!(fields) do
    {:ok, user} =
      Auth.merge_user_custom_fields(register!("digest-rcpt"), fields, ensure_definitions: false)

    {:ok, _entry} =
      PhoenixKit.Activity.log(%{
        action: "comment.replied",
        module: "comments",
        actor_uuid: register!("digest-actor").uuid,
        target_uuid: user.uuid,
        resource_type: "project",
        resource_uuid: Ecto.UUID.generate(),
        metadata: %{"title" => "Standup"}
      })

    # The inbox row of the event itself is not what these tests are about.
    Repo.delete_all(from(n in Notification, where: n.recipient_uuid == ^user.uuid))
    user
  end

  defp reconfigure!(user, key, fields) do
    {:ok, _} =
      Auth.merge_user_custom_fields(user, %{key => fields}, ensure_definitions: false)
  end

  # The next tick after now, so this window holds what was logged now.
  defp tick do
    now = DateTime.utc_now()
    DateTime.add(%{now | second: 0, microsecond: {0, 6}}, 120, :second)
  end

  defp job(tick, cadence \\ "daily"),
    do: %Oban.Job{args: %{"cadence" => cadence}, inserted_at: tick, scheduled_at: tick}

  defp drain(opts \\ []), do: Oban.drain_queue([queue: :notifications] ++ opts)

  defp sweep(job) do
    result = DigestWorker.perform(job)
    drain()
    result
  end

  defp deliveries,
    do: Enum.filter(Repo.all(Oban.Job), &(&1.worker =~ "DigestDeliveryWorker"))

  defp inbox(user), do: Repo.all(from(n in Notification, where: n.recipient_uuid == ^user.uuid))

  describe "one window" do
    test "a sweep run twice delivers each digest once" do
      recipient!(@on_channel)
      user = recipient!(@in_inbox)
      job = job(tick())

      assert :ok = sweep(job)
      assert :ok = sweep(job)

      assert_received {:scripted, _}
      refute_received {:scripted, _}
      assert [_one] = inbox(user)
    end

    test "an inbox summary that was read, or dismissed, is not posted again" do
      read = recipient!(@in_inbox)
      dismissed = recipient!(@in_inbox)
      job = job(tick())
      assert :ok = sweep(job)

      [summary] = inbox(read)
      {:ok, _} = Notifications.mark_seen(read.uuid, summary.uuid)
      [summary] = inbox(dismissed)
      {:ok, _} = Notifications.dismiss(dismissed.uuid, summary.uuid)

      assert :ok = sweep(job)
      assert [_one] = inbox(read)
      assert [_one] = inbox(dismissed)
    end

    test "the job holds the window's end, the count and when the summary is stale" do
      user = recipient!(@on_channel)
      tick = tick()
      assert :ok = DigestWorker.perform(job(tick))

      assert [%{args: args, priority: 3, queue: "notifications"}] = deliveries()
      assert %{"recipient_uuid" => recipient, "channel" => "scripted", "count" => 1} = args
      assert recipient == user.uuid
      assert %{"type_key" => @type_key, "cadence" => "daily", "source_uuid" => source} = args
      assert source == DigestWorker.digest_source_uuid(user.uuid, @type_key, "daily", tick)
      assert {:ok, expires_at, 0} = DateTime.from_iso8601(args["expires_at"])
      assert DateTime.diff(expires_at, tick) == 86_400
    end
  end

  describe "a delivery that fails" do
    test "a temporary failure is retried, and the digest is delivered once" do
      recipient!(@on_channel)
      answers([fn -> {:error, {:transient, :down}} end])
      job = job(tick())

      assert :ok = sweep(job)
      assert_received {:scripted, first}
      assert [%{state: "retryable"}] = deliveries()

      drain(with_scheduled: true)
      assert_received {:scripted, second}
      assert second.source_uuid == first.source_uuid
      assert [%{state: "completed"}] = deliveries()

      assert :ok = sweep(job)
      refute_received {:scripted, _}
    end

    test "a raise is retried, and the job keeps only what kind of failure it was" do
      recipient!(@on_channel)
      answers([fn -> raise "https://site.test/users/magic-link/SIGNIN-TOKEN" end])

      log = capture_log(fn -> assert :ok = sweep(job(tick())) end)

      assert [%{state: "retryable", errors: errors}] = deliveries()
      assert inspect(errors) =~ "RuntimeError"
      refute inspect(errors) =~ "SIGNIN-TOKEN"
      refute log =~ "SIGNIN-TOKEN"
    end

    test "one that must not be repeated is given up with a warning" do
      recipient!(@on_channel)
      answers([fn -> {:error, {:dropped, :may_have_gone}} end])

      log = capture_log([level: :warning], fn -> assert :ok = sweep(job(tick())) end)

      assert [%{state: "completed"}] = deliveries()
      assert log =~ "[DigestDeliveryWorker]"
    end

    test "a recipient with no address for the channel is not a warning" do
      recipient!(@on_channel)
      answers([fn -> {:error, {:dropped, :no_recipient_email}} end])

      log = capture_log([level: :warning], fn -> assert :ok = sweep(job(tick())) end)

      assert [%{state: "completed"}] = deliveries()
      refute log =~ "[DigestDeliveryWorker]"
    end
  end

  describe "the inbox summary of a window" do
    # Two sweeps at once: this one looks, finds nothing, and the unique index
    # refuses its row. The view hides the other's row until something has been
    # inserted; a sequence keeps that across the refused statement. All of it is
    # rolled back with the test.
    test "posted by another sweep in between is taken as posted" do
      user = recipient!(@in_inbox)
      job = job(tick())
      assert :ok = sweep(job)
      assert [_winner] = inbox(user)

      for sql <- [
            "CREATE SEQUENCE digest_inserts_seen",
            """
            CREATE FUNCTION digest_note_insert() RETURNS trigger LANGUAGE plpgsql AS $$
            BEGIN PERFORM nextval('digest_inserts_seen'); RETURN NEW; END $$
            """,
            "ALTER TABLE phoenix_kit_notifications RENAME TO phoenix_kit_notifications_away",
            """
            CREATE TRIGGER digest_note_insert BEFORE INSERT ON phoenix_kit_notifications_away
            FOR EACH ROW EXECUTE FUNCTION digest_note_insert()
            """,
            """
            CREATE VIEW phoenix_kit_notifications AS
            SELECT * FROM phoenix_kit_notifications_away
            WHERE (SELECT is_called FROM digest_inserts_seen)
            """
          ] do
        Repo.query!(sql)
      end

      assert :ok = sweep(job)

      # The sweep did try to insert, and was refused.
      assert %{rows: [[true]]} = Repo.query!("SELECT is_called FROM digest_inserts_seen")
      assert [_still_one] = inbox(user)
    end
  end

  describe "a sweep that cannot count" do
    test "fails, so that Oban runs it again" do
      recipient!(@on_channel)
      # Rolled back with the test.
      Repo.query!("ALTER TABLE phoenix_kit_activities RENAME TO phoenix_kit_activities_away")

      log = capture_log(fn -> assert {:error, _} = DigestWorker.perform(job(tick())) end)

      assert deliveries() == []
      assert log =~ "[DigestWorker]"
    end
  end

  describe "what the recipient changed since the sweep" do
    setup do
      user = recipient!(@on_channel)
      assert :ok = DigestWorker.perform(job(tick()))
      assert [_] = deliveries()
      %{user: user}
    end

    test "a type switched off is not sent", %{user: user} do
      reconfigure!(user, "notification_channel:scripted", %{"types" => %{@type_key => false}})
      drain()

      refute_received {:scripted, _}
      assert [%{state: "completed"}] = deliveries()
    end

    test "a channel switched off is not sent", %{user: user} do
      reconfigure!(user, "notification_channel:scripted", %{
        "enabled" => false,
        "types" => %{@type_key => true}
      })

      drain()
      refute_received {:scripted, _}
    end

    test "nothing is sent while notifications are off" do
      Settings.update_boolean_setting("notifications_enabled", false)
      drain()

      refute_received {:scripted, _}
    end

    test "another cadence does not take back what was already counted", %{user: user} do
      reconfigure!(user, "notification_channel:scripted", %{"types" => %{@type_key => true}})
      drain()

      assert_received {:scripted, _}
    end
  end

  describe "a sweep that cannot queue" do
    test "goes on to everyone else, and fails" do
      recipient!(@on_channel)
      user = recipient!(@in_inbox)
      stop_supervised!(Oban)

      log = capture_log(fn -> assert {:error, _} = DigestWorker.perform(job(tick())) end)

      assert [_one] = inbox(user)
      assert log =~ "[DigestWorker]"
    end
  end
end
