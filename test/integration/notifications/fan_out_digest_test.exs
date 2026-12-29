defmodule PhoenixKit.Integration.Notifications.FanOutDigestTest do
  @moduledoc """
  A fanned-out recipient on a digest cadence gets the events in their digest
  (V243, `PhoenixKit.Activity.Recipient`), per channel: an immediate channel at
  once, a digest channel once in the summary, never both.
  """

  use PhoenixKit.DataCase, async: false

  import ExUnit.CaptureLog

  alias PhoenixKit.Activity.Recipient
  alias PhoenixKit.ModuleRegistry
  alias PhoenixKit.Notifications
  alias PhoenixKit.Notifications.DigestWorker
  alias PhoenixKit.Notifications.Notification
  alias PhoenixKit.Settings
  alias PhoenixKit.Test.ChannelsModule
  alias PhoenixKit.Test.Repo
  alias PhoenixKit.Test.SpecChannel
  alias PhoenixKit.Users.Auth

  @type_key "comments.replies"

  # A host whose endpoint throws when asked for its address, which a channel's
  # digest asks for while it is put together, ahead of the delivery guard.
  defmodule ThrowingHostWeb.Endpoint do
    @moduledoc false
    def url, do: throw({:held, "https://site.test/users/magic-link/SIGNIN-TOKEN"})
  end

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

  defp configured!(fields) do
    {:ok, user} =
      Auth.merge_user_custom_fields(register!("fan-digest"), fields, ensure_definitions: false)

    user
  end

  # Logged with no stored target, as a project event is: the audience is fanned out.
  defp entry!(actor) do
    {:ok, entry} =
      PhoenixKit.Activity.log(%{
        action: "comment.replied",
        module: "comments",
        actor_uuid: actor.uuid,
        resource_type: "project",
        resource_uuid: Ecto.UUID.generate(),
        metadata: %{"title" => "Standup"}
      })

    entry
  end

  # The next daily tick after now, so this window holds what was logged now.
  defp daily_job do
    now = DateTime.utc_now()
    tick = DateTime.add(%{now | second: 0, microsecond: {0, 6}}, 120, :second)
    %Oban.Job{args: %{"cadence" => "daily"}, inserted_at: tick, scheduled_at: tick}
  end

  defp inbox(user), do: Repo.all(from(n in Notification, where: n.recipient_uuid == ^user.uuid))

  defp recipients(user), do: Repo.all(from(r in Recipient, where: r.user_uuid == ^user.uuid))

  # The inbox qualifies the user for the sweep; the channel after it holds a
  # value the sweep cannot read, and the exception's message would quote it.
  test "a sweep that fails for a user logs the exception's module, not what it was reading" do
    user =
      configured!(%{
        "notification_channel:inapp" => %{"cadences" => %{@type_key => "daily"}},
        "notification_channel:spec" => %{
          "types" => "https://site.test/users/magic-link/SIGNIN-TOKEN"
        }
      })

    log = capture_log(fn -> assert :ok = sweep(daily_job()) end)

    assert log =~ "[DigestWorker] user #{user.uuid} failed: Protocol.UndefinedError"
    assert log =~ ~r/Protocol\.UndefinedError on channel "spec"\n +\(/
    refute log =~ "SIGNIN-TOKEN"
  end

  test "a daily inbox gets one summary counting the fanned-out events, and no per-event row" do
    user =
      configured!(%{"notification_channel:inapp" => %{"cadences" => %{@type_key => "daily"}}})

    actor = register!("fan-actor")

    for _ <- 1..2 do
      assert [{:ok, :skipped}] = Notifications.fan_out_from_activity(entry!(actor), [user.uuid])
    end

    assert inbox(user) == []
    assert [%{channel: "inapp"}, %{channel: "inapp"}] = recipients(user)

    assert :ok = sweep(daily_job())
    assert [%Notification{activity_uuid: nil} = summary] = inbox(user)
    assert summary.metadata["notification_text"] =~ "You have 2 new"
  end

  test "inbox immediate, another channel daily: the inbox row now, the event once in the digest" do
    user =
      configured!(%{
        "notification_channel:spec" => %{
          "types" => %{@type_key => true},
          "cadences" => %{@type_key => "daily"}
        }
      })

    actor = register!("fan-actor")

    assert [{:ok, %Notification{}}] =
             Notifications.fan_out_from_activity(entry!(actor), [user.uuid])

    # Only the digest channel has a row; the inbox was delivered.
    assert [%{channel: "spec"}] = recipients(user)
    refute_received {:spec_delivered, _}

    assert :ok = sweep(daily_job())
    assert_received {:spec_delivered, envelope}
    assert envelope.text =~ "You have 1 new"
    refute_received {:spec_delivered, _}

    # No inbox summary: the inbox is immediate and already had its row.
    assert [%Notification{activity_uuid: activity_uuid}] = inbox(user)
    refute is_nil(activity_uuid)
  end

  test "a recipient fanned out after its entry's window was read is counted in the next digest" do
    user =
      configured!(%{"notification_channel:inapp" => %{"cadences" => %{@type_key => "daily"}}})

    actor = register!("fan-actor")
    old = entry!(actor)
    old = %{old | inserted_at: DateTime.add(old.inserted_at, -2, :day)}

    assert [{:ok, :skipped}] = Notifications.fan_out_from_activity(old, [user.uuid])
    assert [recipient] = recipients(user)
    assert DateTime.diff(DateTime.utc_now(), recipient.inserted_at, :second) < 60

    assert :ok = sweep(daily_job())
    assert [%Notification{activity_uuid: nil} = summary] = inbox(user)
    assert summary.metadata["notification_text"] =~ "You have 1 new"
  end

  test "no row for the entry's own stored target, who is counted by target_uuid" do
    user =
      configured!(%{"notification_channel:inapp" => %{"cadences" => %{@type_key => "daily"}}})

    actor = register!("fan-actor")
    entry = %{entry!(actor) | target_uuid: user.uuid}

    Notifications.fan_out_from_activity(entry, [user.uuid])
    assert recipients(user) == []
  end

  test "rows go with their activity entry" do
    user =
      configured!(%{"notification_channel:inapp" => %{"cadences" => %{@type_key => "daily"}}})

    entry = entry!(register!("fan-actor"))
    Notifications.fan_out_from_activity(entry, [user.uuid])
    assert [_] = recipients(user)

    Repo.delete_all(from(e in PhoenixKit.Activity.Entry, where: e.uuid == ^entry.uuid))
    assert recipients(user) == []
  end

  test "deactivated users receive no digest" do
    user =
      configured!(%{"notification_channel:inapp" => %{"cadences" => %{@type_key => "daily"}}})

    actor = register!("fan-actor")
    assert [{:ok, :skipped}] = Notifications.fan_out_from_activity(entry!(actor), [user.uuid])

    Repo.update_all(
      from(u in PhoenixKit.Users.Auth.User, where: u.uuid == ^user.uuid),
      set: [is_active: false]
    )

    assert :ok = sweep(daily_job())
    assert inbox(user) == []
  end

  test "permanent delivery failure pauses the channel during a digest sweep" do
    defmodule PermanentFailDigestChannel do
      @behaviour PhoenixKit.Notifications.Channel
      @impl true
      def key, do: "perm_fail_digest"
      @impl true
      def label, do: "Perm Fail"
      @impl true
      def configured?(_uuid, _config), do: true
      @impl true
      def deliver(_envelope, _config), do: {:error, {:permanent, "bot_blocked"}}
    end

    Application.put_env(:phoenix_kit, :test_channels_module,
      channels: [PermanentFailDigestChannel]
    )

    user =
      configured!(%{
        "notification_channel:perm_fail_digest" => %{
          "enabled" => true,
          "types" => %{@type_key => true},
          "cadences" => %{@type_key => "daily"}
        }
      })

    actor = register!("fan-actor")

    assert [{:ok, %Notification{}}] =
             Notifications.fan_out_from_activity(entry!(actor), [user.uuid])

    assert :ok = sweep(daily_job())

    reloaded = Repo.get!(PhoenixKit.Users.Auth.User, user.uuid)
    cfg = reloaded.custom_fields["notification_channel:perm_fail_digest"]
    assert cfg["enabled"] == false
    assert cfg["status"] == "disabled"
    assert cfg["disabled_reason"] == "bot_blocked"
  end

  # Settings live in the user's JSON: one that is not the shape the sweep reads
  # must cost its owner that channel, and nobody anything else.
  test "a setting that cannot be read leaves everyone else their digest" do
    held = "https://site.test/users/magic-link/SIGNIN-TOKEN"

    broken =
      for fields <- [
            %{"notification_channel:spec" => %{"types" => held}},
            %{"notification_channel:spec" => %{"types" => [held]}},
            %{
              "notification_channel:spec" => %{
                "types" => %{@type_key => true},
                "cadences" => held
              }
            },
            %{"notification_channel:inapp" => %{"cadences" => held}},
            # One channel that can be read beside one that cannot.
            %{
              "notification_channel:inapp" => %{"cadences" => %{@type_key => "daily"}},
              "notification_channel:spec" => %{"types" => held}
            }
          ] do
        configured!(fields)
      end

    user =
      configured!(%{"notification_channel:inapp" => %{"cadences" => %{@type_key => "daily"}}})

    actor = register!("fan-actor")
    assert [{:ok, :skipped}] = Notifications.fan_out_from_activity(entry!(actor), [user.uuid])

    log = capture_log(fn -> assert :ok = sweep(daily_job()) end)

    assert [%Notification{activity_uuid: nil} = summary] = inbox(user)
    assert summary.metadata["notification_text"] =~ "You have 1 new"

    for %{uuid: uuid} <- broken do
      assert [_one] = Regex.scan(~r/\[DigestWorker\] user #{uuid} /, log)
    end

    refute log =~ "SIGNIN-TOKEN"
  end

  # An Oban retry of a sweep that stopped half way sends the delivered digests
  # again, so a throw ends one person's digests and no more.
  test "a throw while one user's digest is built leaves everyone else theirs" do
    # A stored site address would be used instead of asking the endpoint.
    {:ok, _} = Settings.update_setting("site_url", "")
    previous = Application.fetch_env(:phoenix_kit, :parent_module)

    on_exit(fn ->
      case previous do
        {:ok, module} -> Application.put_env(:phoenix_kit, :parent_module, module)
        :error -> Application.delete_env(:phoenix_kit, :parent_module)
      end
    end)

    thrown =
      configured!(%{
        "notification_channel:spec" => %{
          "enabled" => true,
          "types" => %{@type_key => true},
          "cadences" => %{@type_key => "daily"}
        }
      })

    user =
      configured!(%{"notification_channel:inapp" => %{"cadences" => %{@type_key => "daily"}}})

    actor = register!("fan-actor")
    Notifications.fan_out_from_activity(entry!(actor), [thrown.uuid, user.uuid])

    Application.put_env(:phoenix_kit, :parent_module, __MODULE__.ThrowingHost)
    log = capture_log(fn -> assert :ok = sweep(daily_job()) end)

    assert [%Notification{activity_uuid: nil}] = inbox(user)
    assert log =~ "[DigestWorker] user #{thrown.uuid} failed: throw"
    assert log =~ ~r/throw on channel "spec"\n +\(/
    refute log =~ "SIGNIN-TOKEN"
  end

  # Channels are read in key order: an unreadable one before the inbox or after
  # it costs neither the inbox summary, and a person gets one line a run.
  test "an unreadable channel does not cost the inbox, before it or after it" do
    held = "https://site.test/users/magic-link/SIGNIN-TOKEN"
    inapp = %{"cadences" => %{@type_key => "daily"}}

    users =
      for broken <- [["email"], ["telegram"], ["email", "telegram"]] do
        fields = Map.new(broken, &{"notification_channel:" <> &1, %{"types" => held}})
        {broken, configured!(Map.put(fields, "notification_channel:inapp", inapp))}
      end

    actor = register!("fan-actor")
    Notifications.fan_out_from_activity(entry!(actor), Enum.map(users, &elem(&1, 1).uuid))
    log = capture_log(fn -> assert :ok = sweep(daily_job()) end)

    for {broken, user} <- users do
      assert [%Notification{activity_uuid: nil}] = inbox(user)

      assert [_before, line] = String.split(log, "[DigestWorker] user #{user.uuid} ")
      [line | _others] = String.split(line, "[DigestWorker] user ")
      for key <- broken, do: assert(line =~ ~s(on channel "#{key}"))
    end

    refute log =~ "SIGNIN-TOKEN"
  end
end
