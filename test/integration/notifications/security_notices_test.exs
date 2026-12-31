defmodule PhoenixKit.Integration.Notifications.SecurityNoticesTest do
  @moduledoc """
  The security events core emails itself (a new sign-in, a passkey added or
  removed): one email whatever the switches say, and the other channels with the
  inbox off too.
  """

  use PhoenixKitWeb.ConnCase, async: false

  alias PhoenixKit.Notifications.ChannelConfig
  alias PhoenixKit.Notifications.DigestWorker
  alias PhoenixKit.Notifications.Notification
  alias PhoenixKit.Notifications.Prefs
  alias PhoenixKit.Settings
  alias PhoenixKit.Test.Repo
  alias PhoenixKit.Test.SoftAuthenticator
  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Users.Auth.Passkey
  alias PhoenixKit.Users.LoginAlerts
  alias PhoenixKit.Users.Passkeys

  defmodule Pager do
    @moduledoc false
    @behaviour PhoenixKit.Notifications.Channel
    def key, do: "pager"
    def label, do: "Pager"
    def icon, do: "hero-bell"
    def configured?(_user_uuid, config), do: config["number"] != nil

    def deliver(envelope, _config) do
      send(Application.get_env(:phoenix_kit, :pager_test), {:paged, envelope})
      :ok
    end
  end

  defmodule PagerModule do
    @moduledoc false
    def module_key, do: "pager"
    def module_name, do: "Pager"
    def enabled?, do: true
    def notification_channels, do: [Pager]
  end

  setup do
    start_supervised!({Oban, name: Oban, repo: Repo, testing: :manual, queues: [], plugins: []})
    Settings.update_boolean_setting("notifications_enabled", true)
    {:ok, _} = Settings.update_setting("new_login_alert_enabled", "true")
    Application.put_env(:phoenix_kit, :pager_test, self())
    PhoenixKit.ModuleRegistry.register(PagerModule)

    on_exit(fn ->
      PhoenixKit.ModuleRegistry.unregister(PagerModule)
      Application.delete_env(:phoenix_kit, :pager_test)
      Application.delete_env(:phoenix_kit, :notification_type_defaults)
    end)
  end

  defp host_defaults do
    Application.put_env(:phoenix_kit, :notification_type_defaults, %{
      "security" => %{"inapp" => false, "email" => true}
    })
  end

  defp user! do
    {:ok, user} =
      Auth.register_user(%{
        email: "security-#{System.unique_integer([:positive])}@example.com",
        password: "ValidPassword123!"
      })

    {:ok, user} = Auth.admin_confirm_user(user)
    emails()
    user
  end

  defp switches!(user, inbox, email) do
    {:ok, user} = Prefs.merge(user, %{"security" => inbox})
    {:ok, user} = ChannelConfig.put(user, "email", %{"types" => %{"security" => email}})
    user
  end

  defp pager!(user) do
    {:ok, user} =
      ChannelConfig.put(user, "pager", %{"number" => "7", "types" => %{"security" => true}})

    user
  end

  defp emails(acc \\ []) do
    receive do
      {:email, email} -> emails([email | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  defp inbox(user), do: Repo.all(from(n in Notification, where: n.recipient_uuid == ^user.uuid))

  # The account's first device is never an alarm; the second one is.
  defp sign_in_from_new_device(user) do
    for agent <- [
          "(Macintosh; Intel Mac OS X 10_15_7) Chrome/120.0",
          "(X11; Linux) Firefox/120.0"
        ] do
      conn =
        Phoenix.ConnTest.build_conn()
        |> Map.put(:remote_ip, {10, 0, 0, 42})
        |> Plug.Conn.put_req_header("user-agent", "Mozilla/5.0 " <> agent)

      LoginAlerts.check(user, conn)
    end

    Oban.drain_queue(queue: :notifications)
  end

  defp passkey!(user) do
    Repo.insert!(%Passkey{
      user_uuid: user.uuid,
      credential_id: :crypto.strong_rand_bytes(16),
      public_key: <<1>>,
      rp_id: "localhost",
      name: "Laptop"
    })
  end

  describe "a new sign-in" do
    test "with nothing stored and the host's defaults: by email, not in the inbox" do
      host_defaults()
      user = user!()
      sign_in_from_new_device(user)

      assert [%{subject: "New login" <> _}] = emails()
      assert inbox(user) == []
    end

    test "a stored choice wins over the host's defaults" do
      host_defaults()
      user = user!() |> switches!(true, true)
      sign_in_from_new_device(user)

      assert [_] = emails()
      assert [_] = inbox(user)
    end

    test "is one email, whatever the switches say" do
      for inbox? <- [true, false], email? <- [true, false] do
        user = user!() |> switches!(inbox?, email?)
        sign_in_from_new_device(user)

        assert [%{subject: "New login" <> _}] = emails()
        assert length(inbox(user)) == if(inbox?, do: 1, else: 0)
      end
    end

    test "reaches another channel once, with the inbox on or off" do
      for inbox? <- [true, false] do
        user = user!() |> switches!(inbox?, true) |> pager!()
        sign_in_from_new_device(user)

        assert_received {:paged, envelope}
        refute_received {:paged, _}
        assert envelope.text =~ "New sign-in to your account from Firefox, Linux"
        assert envelope.url =~ "/profile/settings/sessions"
        assert envelope.type_key == "security"
        assert is_binary(envelope.reason) and envelope.reason != ""
      end
    end

    test "stays off a channel the person did not choose" do
      user = user!() |> switches!(false, false) |> pager!()
      {:ok, user} = ChannelConfig.put(user, "pager", %{"number" => "7", "types" => %{}})
      sign_in_from_new_device(user)
      refute_received {:paged, _}
    end
  end

  test "an added passkey: one email, and the channels with the inbox off" do
    {:ok, _} = Settings.update_setting("passkey_login_enabled", "true")
    on_exit(fn -> Settings.update_setting("passkey_login_enabled", "false") end)
    user = user!() |> switches!(false, true) |> pager!()

    {challenge, options} = Passkeys.registration_options(user)
    answer = SoftAuthenticator.attest(SoftAuthenticator.new(), options)
    session = [impersonated: false, session_token: Auth.generate_user_session_token(user)]
    {:ok, _} = Passkeys.register(user, challenge, answer, session)
    Oban.drain_queue(queue: :notifications)

    assert [%{subject: "A passkey was added" <> _}] = emails()
    assert inbox(user) == []
    assert_received {:paged, %{text: "A passkey was added to your account: " <> _, url: url}}
    assert url =~ "/profile/settings/security"
  end

  describe "a removed passkey" do
    test "by its owner: one email, and the channels with the inbox off" do
      user = user!() |> switches!(false, true) |> pager!()
      {:ok, _} = Passkeys.delete(user, passkey!(user).uuid, user)
      Oban.drain_queue(queue: :notifications)

      assert [%{subject: "A passkey was removed" <> _}] = emails()
      assert_received {:paged, %{text: "A passkey was removed from your account: Laptop."}}
      refute_received {:paged, _}
    end

    test "by an administrator: one email, and no second one in the digest" do
      {admin, _token} = PhoenixKitWeb.ConnCase.create_admin_user()
      user = user!() |> switches!(true, true) |> pager!()

      {:ok, user} =
        ChannelConfig.put(user, "email", %{
          "types" => %{"security" => true},
          "cadences" => %{"security" => "daily"}
        })

      {:ok, _} = Passkeys.delete(user, passkey!(user).uuid, admin)
      Oban.drain_queue(queue: :notifications)

      tick = DateTime.add(%{DateTime.utc_now() | second: 0, microsecond: {0, 6}}, 120, :second)

      :ok =
        DigestWorker.perform(%Oban.Job{
          args: %{"cadence" => "daily"},
          inserted_at: tick,
          scheduled_at: tick
        })

      Oban.drain_queue(queue: :notifications)

      assert [%{subject: "A passkey was removed" <> _}] = emails()
      assert [_] = inbox(user)
      assert_received {:paged, %{text: "An administrator removed a passkey" <> _}}
    end
  end

  describe "a host's standalone notice by :type" do
    test "bringing a core-emailed activity never doubles the email, and the other channels still go" do
      user = user!() |> switches!(false, true) |> pager!()

      {:ok, entry} =
        PhoenixKit.Activity.log(%{
          action: "user.new_login_detected",
          module: "accounts",
          actor_uuid: user.uuid,
          target_uuid: user.uuid,
          metadata: %{"notification_text" => "New sign-in"}
        })

      # The inbox is muted, so this dispatches without a row — the path a
      # host takes when it names the type and brings the activity. The event
      # core emails itself must still never go to the email channel.
      assert {:ok, :dispatched} =
               PhoenixKit.Notifications.create(%{
                 recipient_uuid: user.uuid,
                 type: "security",
                 activity: entry,
                 text: "New sign-in to your account",
                 link: "/profile/settings/sessions"
               })

      Oban.drain_queue(queue: :notifications)

      assert emails() == []
      assert_received {:paged, %{type_key: "security"}}
      refute_received {:paged, _}
    end
  end
end
