defmodule PhoenixKitWeb.Live.Settings.EmailSendingMailboxTest do
  @moduledoc """
  The Local Dev Mailbox tab follows where mail goes: choosing a Default
  Integration on the page sends mail through it, so the tab must go at once,
  not on the next page load.
  """
  # Swaps the built-in mailer's adapter (global app env).
  use PhoenixKitWeb.ConnCase, async: false

  alias PhoenixKit.Integrations
  alias PhoenixKit.Utils.Routes

  @path Routes.path("/admin/settings/email-sending")

  setup %{conn: conn} do
    previous = Application.fetch_env(:phoenix_kit, PhoenixKit.Mailer)

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:phoenix_kit, PhoenixKit.Mailer, value)
        :error -> Application.delete_env(:phoenix_kit, PhoenixKit.Mailer)
      end
    end)

    Application.put_env(:phoenix_kit, PhoenixKit.Mailer, adapter: Swoosh.Adapters.Local)

    {user, _token} = create_admin_user()
    %{conn: log_in_user(conn, user)}
  end

  test "a reconnect does not send the dev mailbox switch back", %{conn: conn} do
    {:ok, view, _html} = live(conn, @path)

    assert has_element?(view, ~s(#dev-mailbox-form[phx-auto-recover="ignore"]))
  end

  test "choosing a default integration hides the Local Dev Mailbox tab", %{conn: conn} do
    {:ok, %{uuid: uuid}} = Integrations.add_connection("smtp", "relay")

    {:ok, _} =
      Integrations.save_setup(uuid, %{
        "host" => "smtp.example.com",
        "port" => "587",
        "username" => "user",
        "password" => "pw"
      })

    assert Integrations.connected?(uuid)

    {:ok, view, html} = live(conn, @path)
    assert html =~ "Local Dev Mailbox"

    render_change(view, "select_default_integration", %{"integration_uuid" => uuid})

    refute :sys.get_state(view.pid).socket.assigns.mailbox_local?
    refute render(view) =~ "Local Dev Mailbox"
  end
end
