defmodule PhoenixKit.Integration.Notifications.EmailChannelTest do
  @moduledoc """
  The email notification channel sends core's `notification` email: in the
  shared layout, overridable with files, with the same text as before.
  """

  # `template_paths` is global application env: not async.
  use PhoenixKit.DataCase, async: false

  import Swoosh.TestAssertions

  alias PhoenixKit.Notifications.Channels.Email
  alias PhoenixKit.Users.Auth

  defp reader do
    {:ok, user} =
      Auth.register_user(%{
        email: "notified_#{System.unique_integer([:positive])}@example.com",
        password: "ValidPassword123!"
      })

    # Confirmed: mail nobody asked for goes only to a proven address
    # (`Auth.unsolicited_mail_allowed?/1`).
    {:ok, user} = Auth.admin_confirm_user(user)
    user
  end

  defp envelope(user, overrides) do
    Map.merge(
      %{
        recipient_uuid: user.uuid,
        type_key: "comments",
        notification_uuid: nil,
        locale: "en",
        icon: "hero-bell",
        title: nil,
        text: "Acme Ltd commented on <your> order",
        url: "https://shop.example.test/orders/1"
      },
      overrides
    )
  end

  describe "an SMTP relay that takes the connection and then stalls" do
    setup do
      {:ok, listener} =
        :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true, ip: {127, 0, 0, 1}])

      {:ok, port} = :inet.port(listener)

      # Accepts and never greets: gen_smtp would wait 20 minutes for the banner.
      server =
        spawn(fn ->
          {:ok, _socket} = :gen_tcp.accept(listener)
          Process.sleep(:infinity)
        end)

      previous_mailer = Application.fetch_env(:phoenix_kit, PhoenixKit.Mailer)
      previous_timeout = Application.fetch_env(:phoenix_kit, :smtp_send_timeout)

      Application.put_env(:phoenix_kit, PhoenixKit.Mailer,
        adapter: Swoosh.Adapters.SMTP,
        relay: "127.0.0.1",
        port: port,
        tls: :never,
        ssl: false,
        auth: :never,
        retries: 0,
        no_mx_lookups: true
      )

      Application.put_env(:phoenix_kit, :smtp_send_timeout, 200)

      on_exit(fn ->
        Process.exit(server, :kill)
        :gen_tcp.close(listener)

        for {key, previous} <- [
              {PhoenixKit.Mailer, previous_mailer},
              {:smtp_send_timeout, previous_timeout}
            ] do
          case previous do
            {:ok, value} -> Application.put_env(:phoenix_kit, key, value)
            :error -> Application.delete_env(:phoenix_kit, key)
          end
        end
      end)
    end

    # The relay may already hold the message when the deadline ends the send,
    # so the delivery is given up, not handed back to Oban as transient: a
    # retry would send the notification again on every attempt.
    test "drops that delivery instead of retrying it" do
      user = reader()

      ExUnit.CaptureLog.capture_log(fn ->
        assert {:error, {:dropped, {:delivery_exception, :timeout}}} =
                 Email.deliver(envelope(user, %{}), %{})
      end)
    end
  end

  test "text and link in the text body, escaped paragraphs in the layout" do
    user = reader()

    assert :ok = Email.deliver(envelope(user, %{}), %{})

    assert_email_sent(fn email ->
      assert email.to == [{"", user.email}]
      assert email.subject == "Acme Ltd commented on <your> order"

      # The link is a button now; the text version names it (2026-11-20).
      assert email.text_body ==
               "Acme Ltd commented on <your> order\n\nOpen: https://shop.example.test/orders/1"

      assert email.html_body =~ "<!DOCTYPE html>"
      assert email.html_body =~ "Acme Ltd commented on &lt;your&gt; order"

      # A button in the accent colour, labelled "Open".
      assert email.html_body =~
               ~r{<a[^>]*href="https://shop.example.test/orders/1"[^>]*>\s*Open\s*</a>}
    end)
  end

  test "the title is the subject; no link leaves no trailing blank line" do
    user = reader()

    assert :ok = Email.deliver(envelope(user, %{title: "New comment", url: nil}), %{})

    assert_email_sent(fn email ->
      refute email.html_body =~ ~r/<p[^>]*>\s*<\/p>/
      assert email.text_body == "Acme Ltd commented on <your> order"
      assert email.subject == "New comment"
    end)
  end

  test "a host file overrides the body" do
    root = Path.join(System.tmp_dir!(), "pk_notif_#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(root, "notification"))
    File.write!(Path.join(root, "notification/markdown.md"), "{{text}}\n\n[Open]({{url}})")
    on_exit(fn -> File.rm_rf!(root) end)

    previous = Application.get_env(:phoenix_kit, :template_paths)
    Application.put_env(:phoenix_kit, :template_paths, [root])

    on_exit(fn ->
      if previous,
        do: Application.put_env(:phoenix_kit, :template_paths, previous),
        else: Application.delete_env(:phoenix_kit, :template_paths)
    end)

    user = reader()
    assert :ok = Email.deliver(envelope(user, %{}), %{})

    assert_email_sent(fn email ->
      assert email.html_body =~
               ~s(<a href="https://shop.example.test/orders/1" style="display:inline-block;)

      assert email.text_body =~ "Open: https://shop.example.test/orders/1"
    end)
  end

  test "a recipient with no address drops that one delivery instead of switching email off" do
    # `{:dropped, _}` gives up on the delivery and leaves the channel on: a
    # permanent error would soft-disable email for good, and nothing turned it
    # back on once an address was added.
    assert {:error, {:dropped, :no_recipient_email}} =
             Email.deliver(envelope(%{uuid: Ecto.UUID.generate()}, %{}), %{})
  end
end
