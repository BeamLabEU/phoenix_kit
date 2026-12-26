defmodule PhoenixKitWeb.Live.Settings.ConsoleTest do
  @moduledoc "Settings → Console: connect, the console's callback, confirm, forget."
  use PhoenixKitWeb.ConnCase, async: false

  alias PhoenixKit.ConsoleAgent
  alias PhoenixKit.ConsoleAgent.{Crypto, Items, Link, Live, Notices}
  alias PhoenixKit.Users.Auth

  @page "/phoenix_kit/admin/settings/console"

  setup %{conn: conn} do
    {console_pub, _} = Crypto.generate_key_pair()

    plug = fn
      # The probe before linking asks whether a console answers.
      %Plug.Conn{method: "GET"} = conn ->
        conn
        |> Plug.Conn.put_resp_content_type("application/json")
        |> Plug.Conn.send_resp(200, ~s({"console":"phoenix_kit_console","protocols":[1]}))

      conn ->
        {:ok, body, conn} = Plug.Conn.read_body(conn)
        decoded = JSON.decode!(body)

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
        |> Plug.Conn.send_resp(200, JSON.encode!(reply))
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
    # The heartbeat carries the site's name too (`ConsoleAgent.CheckIn`)
    assert html =~ "its address, its name and its PhoenixKit version"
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

  test "the Connect button is disabled while the address is checked", %{conn: conn} do
    # The check asks the address twice and may wait on a host that does not answer;
    # without this each further click queued another check.
    {:ok, view, _} = live(conn, @page)

    assert view |> element("#console-connect-form button[type=submit]") |> render() =~
             ~s(phx-disable-with="Checking…")
  end

  test "an address where no console answers keeps the admin on the page, with why",
       %{conn: conn} do
    Application.put_env(:phoenix_kit, :console_agent_req_options,
      plug: fn conn -> Plug.Conn.send_resp(conn, 404, "not found") end
    )

    {:ok, view, _} = live(conn, @page)

    html =
      view
      |> form("#console-connect-form", %{"console_url" => "nobody.example"})
      |> render_submit()

    assert html =~ "No PhoenixKit Console answers at nobody.example"
    assert html =~ ~s(value="nobody.example")
    assert ConsoleAgent.list_links() == []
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

  test "toggling an item updates sharing and a stale page handles a forgotten link", %{
    conn: conn,
    user: user
  } do
    {:ok, _link, url} = ConsoleAgent.start_linking("https://console.example", user)
    state = url |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query() |> Map.fetch!("state")
    {:ok, link} = ConsoleAgent.complete_linking(state, "the-code", user)
    {:ok, link} = ConsoleAgent.confirm_linking(link)

    {:ok, view, _html} = live(conn, @page)

    view |> element("#console-item-core-failed_jobs input[type=checkbox]") |> render_click()
    assert Items.enabled?(ConsoleAgent.get_link(link.uuid), "core.failed_jobs")

    view |> element("#console-item-core-failed_jobs input[type=checkbox]") |> render_click()
    refute Items.enabled?(ConsoleAgent.get_link(link.uuid), "core.failed_jobs")

    :ok = ConsoleAgent.forget(link)
    html = view |> element("#console-linked button", "Pause") |> render_click()
    assert html =~ "The link changed meanwhile. Check it again."
    assert html =~ "Connect to a console"
  end

  defmodule HostItems do
    @moduledoc false
    def console_items do
      [
        %{
          key: "app.sign_in",
          kind: :status,
          title: "Shelly sign-in",
          collect: {__MODULE__, :ok}
        },
        %{key: "app.devices", kind: :stat, title: "Devices", collect: {__MODULE__, :one}},
        %{
          key: "app.users",
          kind: :table,
          title: "Signed-in users",
          personal_data: true,
          collect: {__MODULE__, :one}
        }
      ]
    end

    def ok, do: {:ok, "Signed in"}
    def one, do: 1
  end

  defmodule RaisingItems do
    @moduledoc false
    def console_items, do: raise("boom")
  end

  test "the host application's items: their group, Turn on all and the failure note",
       %{conn: conn, user: user} do
    Application.put_env(:phoenix_kit, :console_items, HostItems)

    on_exit(fn ->
      Application.delete_env(:phoenix_kit, :console_items)
      :persistent_term.erase({Items, :host_status})
    end)

    {:ok, _link, url} = ConsoleAgent.start_linking("https://console.example", user)
    state = url |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query() |> Map.fetch!("state")
    {:ok, link} = ConsoleAgent.complete_linking(state, "the-code", user)
    {:ok, link} = ConsoleAgent.confirm_linking(link)

    {:ok, view, html} = live(conn, @page)
    assert html =~ "Custom (this app)"

    view |> element("#console-enable-all-app") |> render_click()
    link = ConsoleAgent.get_link(link.uuid)
    assert Items.enabled?(link, "app.sign_in")
    assert Items.enabled?(link, "app.devices")
    refute Items.enabled?(link, "app.users")

    Application.put_env(:phoenix_kit, :console_items, RaisingItems)
    {:ok, view, _html} = live(conn, @page)
    assert has_element?(view, "#console-host-failed")
  end

  test "notices: off until switched on, waiting count, discard, and a console without them",
       %{conn: conn, user: user} do
    {:ok, _link, url} = ConsoleAgent.start_linking("https://console.example", user)
    state = url |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query() |> Map.fetch!("state")
    {:ok, link} = ConsoleAgent.complete_linking(state, "the-code", user)
    {:ok, link} = ConsoleAgent.confirm_linking(link)

    assert {:error, :not_shared} = ConsoleAgent.notify("demo.x", title: "Demo")

    {:ok, view, _html} = live(conn, @page)
    assert has_element?(view, "#console-notices")
    view |> element("#console-notices-switch input") |> render_click()
    link = ConsoleAgent.get_link(link.uuid)
    assert Notices.sharing?(link)

    # A console that answered with no notices capability gets none.
    {:ok, _} = Items.update_settings(link.uuid, &Map.put(&1, "capabilities", %{"items" => 1}))
    assert {:error, :console_unsupported} = ConsoleAgent.notify("demo.x", title: "Demo")
    {:ok, view, _html} = live(conn, @page)
    assert has_element?(view, "#console-notices-unsupported")

    {:ok, _} = Items.update_settings(link.uuid, &Map.put(&1, "capabilities", %{"notices" => 1}))
    assert :ok = ConsoleAgent.notify("demo.x", title: "Demo")
    {:ok, view, _html} = live(conn, @page)
    refute has_element?(view, "#console-notices-unsupported")
    assert view |> element("#console-notices-status") |> render() =~ "1"

    view |> element("#console-notices-discard") |> render_click()
    assert Notices.waiting(ConsoleAgent.get_link(link.uuid)) == []

    view |> element("#console-notices-switch input") |> render_click()
    refute Notices.sharing?(ConsoleAgent.get_link(link.uuid))
  end

  defmodule NoClient do
    @moduledoc false
    def child_spec(_opts), do: %{id: __MODULE__, start: {__MODULE__, :start_link, []}}
    def start_link, do: :ignore
  end

  test "live view: status, and the \"Always stay connected\" switch", %{conn: conn, user: user} do
    Application.put_env(:phoenix_kit, :console_agent_live_client, NoClient)
    on_exit(fn -> Application.delete_env(:phoenix_kit, :console_agent_live_client) end)

    {:ok, _link, url} = ConsoleAgent.start_linking("https://console.example", user)
    state = url |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query() |> Map.fetch!("state")
    {:ok, link} = ConsoleAgent.complete_linking(state, "the-code", user)
    {:ok, link} = ConsoleAgent.confirm_linking(link)

    {:ok, view, html} = live(conn, @page)
    assert html =~ "Not connected"
    refute html =~ "console-live-suggestion"

    view |> form("#console-always-form", %{"value" => "on"}) |> render_change()
    assert Live.always_connected?(ConsoleAgent.get_link(link.uuid))

    # Unchecked, a browser sends no value at all.
    render_change(view, "toggle_always", %{})
    refute Live.always_connected?(ConsoleAgent.get_link(link.uuid))

    Items.update_settings(
      link.uuid,
      &Map.put(&1, "console_suggests_always", true)
    )

    {:ok, _view, html} = live(conn, @page)
    assert html =~ "console-live-suggestion"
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
