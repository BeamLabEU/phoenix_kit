defmodule PhoenixKit.Integration.Notifications.TypeOptionsTest do
  @moduledoc """
  A host's own types, end to end: on by email with nothing stored, a text and an
  email of the type's own, each independent of the inbox.
  """

  use PhoenixKit.DataCase, async: false

  import ExUnit.CaptureLog
  import Swoosh.TestAssertions

  alias PhoenixKit.Notifications
  alias PhoenixKit.Notifications.ChannelConfig
  alias PhoenixKit.Notifications.DeliveryWorker
  alias PhoenixKit.Notifications.DigestDeliveryWorker
  alias PhoenixKit.Notifications.DigestWorker
  alias PhoenixKit.Notifications.Notification
  alias PhoenixKit.Notifications.Prefs
  alias PhoenixKit.Notifications.Render
  alias PhoenixKit.Settings
  alias PhoenixKit.Test.Repo
  alias PhoenixKit.Test.TypedModule
  alias PhoenixKit.Users.Auth

  @key "orders.confirmed"

  setup do
    start_supervised!({Oban, name: Oban, repo: Repo, testing: :manual, queues: [], plugins: []})

    Settings.update_boolean_setting("notifications_enabled", true)
    TypedModule.register()
    on_exit(&TypedModule.unregister/0)
  end

  defp user!(locale \\ nil) do
    {:ok, user} =
      Auth.register_user(%{
        email: "typed-#{System.unique_integer([:positive])}@example.com",
        password: "ValidPassword123!"
      })

    {:ok, user} = Auth.admin_confirm_user(user)
    flush_emails()
    if locale, do: fields!(user, %{"preferred_locale" => locale}), else: user
  end

  defp flush_emails do
    receive do
      {:email, _} -> flush_emails()
    after
      0 -> :ok
    end
  end

  defp fields!(user, fields) do
    {:ok, user} = Auth.merge_user_custom_fields(user, fields, ensure_definitions: false)
    user
  end

  defp entry!(action \\ "order.confirmed") do
    {:ok, entry} =
      PhoenixKit.Activity.log(%{
        action: action,
        module: "orders",
        resource_type: "order",
        resource_uuid: Ecto.UUID.generate(),
        metadata: %{"number" => "A-7", "notification_text" => "Stored for everyone"}
      })

    entry
  end

  defp send!(users, action \\ "order.confirmed") do
    results = Notifications.fan_out_from_activity(entry!(action), Enum.map(users, & &1.uuid))
    drained = Oban.drain_queue(queue: :notifications)
    {results, drained}
  end

  defp emails(acc \\ []) do
    receive do
      {:email, email} -> emails([email | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  defp inbox(user), do: Repo.all(from(n in Notification, where: n.recipient_uuid == ^user.uuid))

  describe "a type on by email" do
    test "reaches a user with nothing stored once, and not after they switch it off" do
      user = user!()
      assert ChannelConfig.all_for(user) == %{}

      send!([user])
      assert [%{subject: "Order A-7"}] = emails()

      {:ok, user} = ChannelConfig.put(user, "email", %{"types" => %{@key => false}})
      send!([user])
      assert emails() == []
    end

    test "a sub-type that says no, and a type that says nothing, stay off" do
      user = user!()
      send!([user], "order.late")
      send!([user], "stock.low")
      assert emails() == []
    end

    test "switched off between the event and the job, it is not sent" do
      user = user!()
      Notifications.fan_out_from_activity(entry!(), [user.uuid])
      {:ok, _} = ChannelConfig.put(user, "email", %{"types" => %{@key => false}})
      assert %{success: 1} = Oban.drain_queue(queue: :notifications)
      assert emails() == []
    end

    test "with the inbox off the email still goes" do
      user = user!()
      {:ok, user} = Prefs.merge(user, %{"orders" => false})

      send!([user])
      assert inbox(user) == []
      assert [_one] = emails()
    end

    test "a digest cadence works on it with no stored switch" do
      user = user!()

      {:ok, user} =
        ChannelConfig.put(user, "email", %{"cadences" => %{@key => "daily"}})

      send!([user])
      send!([user])
      assert emails() == []

      assert :ok = DigestWorker.perform(daily_job())
      assert [%{args: %{"count" => 2}}] = digest_jobs()
      Oban.drain_queue(queue: :notifications)

      # Core's own email, not the type's.
      assert [%{text_body: text}] = emails()
      assert text =~ "You have 2 new"

      # Switched off, the next digest does not go.
      {:ok, _} =
        ChannelConfig.update(user, "email", &Map.put(&1, "types", %{@key => false}))

      assert :ok = DigestWorker.perform(daily_job(60))
      Oban.drain_queue(queue: :notifications)
      assert emails() == []
    end

    test "a hidden type someone has on a digest still arrives" do
      user = user!()
      Application.put_env(:phoenix_kit, :hidden_notification_types, ["orders"])
      {:ok, user} = ChannelConfig.put(user, "email", %{"cadences" => %{@key => "daily"}})

      send!([user])
      assert :ok = DigestWorker.perform(daily_job())
      Oban.drain_queue(queue: :notifications)
      assert [_digest] = emails()

      assert ChannelConfig.for_channel(Auth.get_user(user.uuid), "email")["cadences"] == %{
               @key => "daily"
             }
    end
  end

  defp daily_job(extra \\ 0) do
    tick =
      DateTime.add(%{DateTime.utc_now() | second: 0, microsecond: {0, 6}}, 120 + extra, :second)

    %Oban.Job{args: %{"cadence" => "daily"}, inserted_at: tick, scheduled_at: tick}
  end

  defp digest_jobs do
    worker = inspect(DigestDeliveryWorker)
    Repo.all(from(j in Oban.Job, where: j.worker == ^worker and j.state == "available"))
  end

  describe "a type's own text" do
    test "each reader of one event gets their own language, in the inbox and by email" do
      Application.put_env(:phoenix_kit, :typed_module_email, :default)
      english = user!("en")
      estonian = user!("et")

      send!([english, estonian])

      assert %{subject: "Order A-7", text_body: en} = mail_to(sent = emails(), english)
      assert %{subject: "Tellimus A-7", text_body: et} = mail_to(sent, estonian)
      assert en =~ "Order A-7 is confirmed"
      assert et =~ "Tellimus A-7 on kinnitatud"

      [row] = inbox(estonian)
      row = Notifications.get_notification(estonian.uuid, row.uuid)
      assert %{text: "Tellimus A-7 on kinnitatud"} = Render.render(row, "et")
      assert %{text: "Order A-7 is confirmed"} = Render.render(row, "en-GB")
    end

    test "a failing function leaves the stored text, and its message out of the log" do
      TypedModule.types()
      |> hd()
      |> Map.put(:render, {TypedModule, :render_raises})
      |> List.wrap()
      |> TypedModule.put()

      log =
        capture_log(fn ->
          assert %{text: "Stored for everyone"} =
                   Render.render(%Notification{activity: entry!(), metadata: %{}}, "en")
        end)

      assert log =~ "RuntimeError"
      refute log =~ "held-secret"
    end

    test "a part that is no text, or a link off the site, is not used" do
      TypedModule.types()
      |> hd()
      |> Map.put(:render, {TypedModule, :render_odd})
      |> List.wrap()
      |> TypedModule.put()

      assert %{text: "Stored for everyone", title: nil, link: link, icon: "hero-truck"} =
               Render.render(%Notification{activity: entry!(), metadata: %{}}, "en")

      refute link == "https://evil.example/x"
    end
  end

  defp mail_to(sent, user),
    do: Enum.find(sent, fn %{to: [{_name, address}]} -> address == user.email end)

  describe "a type's own email" do
    test "is the one email sent, with the line that sent it and the link to its switch" do
      user = user!()
      send!([user])

      assert [%{subject: "Order A-7", text_body: text}] = emails()
      assert text =~ "To #{user.email}: A-7"
      assert text =~ "Orders › Confirmed"
      assert text =~ "http"
    end

    test ":skip sends none and finishes the job" do
      Application.put_env(:phoenix_kit, :typed_module_email, :skip)
      assert {_, %{success: 1, failure: 0}} = send!([user!()])
      assert emails() == []
    end

    test "a function that raises or answers nonsense fails the job, to be retried" do
      for answer <- [
            :raise,
            nil,
            {:template, "x", [], []},
            {:template, "x", %{}, [1]},
            {:template, "no_such_template", %{}, []}
          ] do
        Application.put_env(:phoenix_kit, :typed_module_email, answer)
        user = user!()

        log =
          capture_log(fn ->
            assert {_, %{success: 0, failure: 1}} = send!([user])
          end)

        refute log =~ "held-secret"
        assert emails() == []

        assert ChannelConfig.enabled?(
                 ChannelConfig.for_channel(Auth.get_user(user.uuid), "email")
               )

        Repo.delete_all(Oban.Job)
      end
    end

    test "an unconfirmed account gets none" do
      {:ok, user} =
        Auth.register_user(%{
          email: "typed-#{System.unique_integer([:positive])}@example.com",
          password: "ValidPassword123!"
        })

      flush_emails()
      send!([user])
      assert emails() == []
    end

    test "a reader who can no longer see the record gets core's line, not the template" do
      TypedModule.types()
      |> hd()
      |> Map.put(:visible, {TypedModule, :buyers_only})
      |> List.wrap()
      |> TypedModule.put()

      send!([user!("en")])
      assert [%{text_body: text}] = emails()
      assert text =~ "Order A-7 is confirmed"
      refute text =~ "To typed-"
    end

    test "a standalone notification of the type goes through it too" do
      Application.put_env(:phoenix_kit, :typed_module_email, :skip)
      user = user!()

      {:ok, %Notification{}} =
        Notifications.create(%{recipient_uuid: user.uuid, type: @key, text: "By hand"})

      assert %{success: 1} = Oban.drain_queue(queue: :notifications)
      assert emails() == []

      Application.put_env(:phoenix_kit, :typed_module_email, :default)

      {:ok, %Notification{}} =
        Notifications.create(%{recipient_uuid: user.uuid, type: @key, text: "By hand"})

      Oban.drain_queue(queue: :notifications)
      assert_email_sent(fn email -> email.text_body =~ "By hand" end)
    end
  end

  test "the delivery job is made for the type's key" do
    user = user!()
    Notifications.fan_out_from_activity(entry!(), [user.uuid])
    worker = inspect(DeliveryWorker)

    assert [%{args: %{"type_key" => @key, "channel" => "email"}}] =
             Repo.all(from(j in Oban.Job, where: j.worker == ^worker))
  end
end
