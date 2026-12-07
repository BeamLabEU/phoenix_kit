defmodule PhoenixKitWeb.Live.Settings.ConsoleTest do
  @moduledoc "Settings → Console: connect, the console's callback, confirm, forget."
  use PhoenixKitWeb.ConnCase, async: false

  alias PhoenixKit.ConsoleAgent
  alias PhoenixKit.ConsoleAgent.{Crypto, Link}
  alias PhoenixKit.Users.Auth

  @page "/phoenix_kit/admin/settings/console"

  setup %{conn: conn} do
    {console_pub, _} = Crypto.generate_key_pair()

    plug = fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      decoded = Jason.decode!(body)

      reply =
        case Plug.Conn.get_req_header(conn, "x-pkc-type") do
          ["link_exchange"] ->
            %{
              "status" => "ok",
              "site_id" => "s1",
              "link_id" => "l1",
              "console_public_key" => Crypto.encode(console_pub),
              "console_name" => "Test Console",
              "org_name" => "Acme"
            }

          ["check_in"] ->
            %{"status" => "ok", "ack" => Crypto.hash(decoded["next"]), "next_delay" => 60}

          _ ->
            %{"status" => "ok"}
        end

      conn
      |> Plug.Conn.put_resp_content_type("application/json")
      |> Plug.Conn.send_resp(200, Jason.encode!(reply))
    end

    Application.put_env(:phoenix_kit, :console_agent_req_options, plug: plug)
    on_exit(fn -> Application.delete_env(:phoenix_kit, :console_agent_req_options) end)

    start_supervised!(
      {Oban, name: Oban, repo: PhoenixKit.Test.Repo, testing: :manual, queues: [], plugins: []}
    )

    {user, _} = create_admin_user()
    {:ok, conn: log_in_user(conn, user), user: user}
  end

  test "an unlinked site offers to connect, phoenixkit.eu prefilled", %{conn: conn} do
    {:ok, _view, html} = live(conn, @page)
    assert html =~ "Connect to a console"
    assert html =~ ~s(value="https://phoenixkit.eu")
    assert html =~ "sends only a heartbeat"
  end

  test "connect sends the admin to the console's link page", %{conn: conn} do
    {:ok, view, _} = live(conn, @page)

    assert {:error, {:redirect, %{to: to}}} =
             view
             |> form("#console-connect-form", %{"console_url" => "console.example"})
             |> render_submit()

    assert String.starts_with?(to, "https://console.example/console/link?")
    assert [%Link{status: "enrolling"}] = ConsoleAgent.list_links()
  end

  test "a non-https console is refused", %{conn: conn} do
    {:ok, view, _} = live(conn, @page)

    html =
      view
      |> form("#console-connect-form", %{"console_url" => "http://console.example"})
      |> render_submit()

    assert html =~ "starting with https://"
    assert ConsoleAgent.list_links() == []
  end

  test "callback → confirm → linked; forget removes it", %{conn: conn, user: user} do
    {:ok, _link, url} = ConsoleAgent.start_linking("https://console.example", user)
    state = url |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query() |> Map.fetch!("state")

    {:ok, view, _} = live(conn, @page <> "/callback?state=#{state}&code=the-code")
    html = render(view)
    assert html =~ "Confirm the link"
    assert html =~ "Acme"

    html = view |> element("#console-confirm button", "Confirm and link") |> render_click()
    assert html =~ "Connected"
    assert [%Link{status: "active", last_reply_status: "ok"}] = ConsoleAgent.list_links()

    view |> element("#console-linked button", "Forget link") |> render_click()
    assert ConsoleAgent.list_links() == []
  end

  test "a denied callback says so and links nothing", %{conn: conn, user: user} do
    {:ok, _link, _url} = ConsoleAgent.start_linking("https://console.example", user)
    {:ok, view, _} = live(conn, @page <> "/callback?error=denied&state=x")
    assert render(view) =~ "did not approve"
    refute Enum.any?(ConsoleAgent.list_links(), &(&1.status == "awaiting_confirmation"))
  end

  test "a user without settings.security can't open it", %{conn: _conn} do
    {:ok, user} =
      Auth.register_user(%{
        email: "plain_#{System.unique_integer([:positive])}@example.com",
        password: "TestPassword123!"
      })

    {:ok, user} = Auth.admin_confirm_user(user)
    conn = log_in_user(build_conn(), user)
    assert {:error, {_kind, %{to: _}}} = live(conn, @page)
  end
end
