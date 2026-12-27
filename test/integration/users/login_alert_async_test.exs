defmodule PhoenixKit.Integration.Users.LoginAlertAsyncTest do
  @moduledoc """
  The new-login alert email is sent from a task, so a relay that stalls does
  not hold the sign-in request (the suite otherwise sends it inline).
  """
  use PhoenixKit.DataCase, async: false

  import Swoosh.TestAssertions

  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Users.LoginAlerts

  setup do
    previous = Application.get_env(:phoenix_kit, :login_alert_mail)
    Application.put_env(:phoenix_kit, :login_alert_mail, :task)

    on_exit(fn -> Application.put_env(:phoenix_kit, :login_alert_mail, previous) end)
  end

  test "the alert is sent from another process, and still arrives" do
    {:ok, user} =
      Auth.register_user(%{
        email: "login-alert-async-#{System.unique_integer([:positive])}@example.com",
        password: "ValidPassword123!"
      })

    {:ok, user} = Auth.admin_confirm_user(user)

    attrs = %{
      ip_address: "203.0.113.42",
      browser: "Firefox",
      os: "Linux",
      location: nil,
      country_code: nil,
      first_seen_at: DateTime.utc_now()
    }

    assert {:ok, pid} = LoginAlerts.deliver_alert(user, attrs)
    assert pid != self()

    ref = Process.monitor(pid)
    assert_receive {:DOWN, ^ref, :process, ^pid, _}, 10_000

    assert_email_sent(fn email -> assert email.subject =~ "New login" end)
  end
end
