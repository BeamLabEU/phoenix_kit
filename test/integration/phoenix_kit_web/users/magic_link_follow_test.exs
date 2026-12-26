defmodule PhoenixKitWeb.Users.MagicLinkFollowTest.EchoingRejectAdapter do
  @moduledoc false
  # A relay that refuses the mail and echoes the recipient's address in its
  # answer, as a 550 reply does.
  use Swoosh.Adapter

  @impl true
  def deliver(%Swoosh.Email{to: [{_name, address} | _]}, _config),
    do: {:error, "550 5.1.1 <#{address}>: Recipient address rejected"}
end

defmodule PhoenixKitWeb.Users.MagicLinkFollowTest do
  @moduledoc """
  The magic-link page that asked for a link follows along when the link is
  opened in another tab, and every sign-in page sends a signed-in visitor
  where it was opened for:

  - the waiting page is told on its own request's topic, reloads itself and
    lands on `return_to` only with this browser's own session; a page in
    another browser gets no session and says so;
  - only the matching (latest) request is told, a reload re-subscribes, an
    expired request stops waiting, a forged handle is ignored;
  - an address with no account gets the same kind of request handle;
  - a signed-in visitor on a sign-in page goes to its `?return_to=` (or the
    session's `user_return_to`), never off-site.
  """
  use PhoenixKitWeb.ConnCase, async: false

  import Swoosh.TestAssertions

  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Users.MagicLink
  alias PhoenixKit.Utils.Routes
  alias PhoenixKitWeb.Users.Auth, as: UserAuth

  @password "ValidPassword123!"
  @request_salt "phoenix_kit magic-link request"

  setup %{conn: conn} do
    # A throwaway Owner, so the users below are plain users.
    {:ok, seed} = Auth.register_user(%{email: unique_email(), password: @password})
    {:ok, _} = Auth.admin_confirm_user(seed)
    {:ok, conn: with_peer(conn, unique_ip())}
  end

  defp unique_email, do: "mlf_#{System.unique_integer([:positive])}@example.com"

  defp unique_ip do
    n = System.unique_integer([:positive])
    {127, 2, n |> div(256) |> rem(256), rem(n, 256)}
  end

  # Rate limiting reads the peer, which the test adapter reports the same for
  # every conn; one peer per client keeps the buckets apart.
  defp with_peer(conn, ip) do
    {adapter, payload} = conn.adapter
    peer = %{address: ip, port: 111_317, ssl_cert: nil}
    %{conn | adapter: {adapter, Map.put(payload, :peer_data, peer)}, remote_ip: ip}
  end

  defp fresh_conn, do: with_peer(build_conn(), unique_ip())

  defp confirmed_user do
    {:ok, user} = Auth.register_user(%{email: unique_email(), password: @password})
    {:ok, user} = Auth.admin_confirm_user(user)
    user
  end

  defp login_conn(conn, user) do
    token = Auth.generate_user_session_token(user)

    conn
    |> init_test_session(%{})
    |> put_session(:user_token, token)
  end

  defp magic_link_page(return_to) do
    Routes.path("/users/magic-link") <> Routes.return_to_query(return_to)
  end

  # Submits the form and waits for the send; returns the patched path, which
  # carries the encrypted request handle.
  defp request_link(lv, email) do
    lv
    |> form("#magic_link_form", magic_link: %{email: email})
    |> render_submit()

    render_async(lv, 5_000)
    assert_patch(lv, 5_000)
  end

  defp emailed_link_path(email) do
    assert_email_sent(fn sent ->
      assert [{_name, ^email}] = sent.to
      send(self(), {:magic_link_body, sent.text_body || sent.html_body})
    end)

    assert_received {:magic_link_body, body}
    [url] = Regex.run(~r{https?://[^\s"<>]+/users/magic-link/[^\s"<>]+}, body)
    uri = URI.parse(String.replace(url, "&amp;", "&"))
    uri.path <> if(uri.query, do: "?" <> uri.query, else: "")
  end

  defp query(path), do: path |> URI.parse() |> Map.get(:query) |> URI.decode_query()

  defp handle(request_id, issued_at) do
    Phoenix.Token.encrypt(@endpoint, @request_salt, %{"r" => request_id, "at" => issued_at})
  end

  defp stage(path) do
    {:ok, payload} = Phoenix.Token.decrypt(@endpoint, @request_salt, query(path)["request"])
    payload["s"]
  end

  # The page's second look after the link was used (the timer it sets on the
  # first): sent by hand rather than waited for.
  defp recheck(lv, path) do
    {:ok, %{"r" => request_id}} =
      Phoenix.Token.decrypt(@endpoint, @request_salt, query(path)["request"])

    send(lv.pid, {:magic_link_recheck, request_id})
    {to, _flash} = assert_redirect(lv)
    to
  end

  describe "the waiting tab follows the link" do
    test "opened in the same browser: the tab lands on return_to with that browser's session",
         %{conn: conn} do
      user = confirmed_user()
      {:ok, lv, _html} = live(conn, magic_link_page("/checkout"))

      patched = request_link(lv, user.email)
      assert %{"return_to" => "/checkout", "request" => handle} = query(patched)
      assert render(lv) =~ "Magic link sent!"
      # The address carries the encrypted handle only, never the token row id.
      refute patched =~ ~r/[0-9a-f]{8}-[0-9a-f]{4}-/

      # Tab B (same browser) opens the emailed link and is signed in.
      tab_b = get(fresh_conn(), emailed_link_path(user.email))
      assert redirected_to(tab_b) == "/checkout"

      # Tab A is told and reloads itself, as a full page load, with a handle
      # the server marked "used" (no `redeemed` flag anyone could type).
      {to, _flash} = assert_redirect(lv)

      assert %{"return_to" => "/checkout", "request" => used} = query(to)
      refute used == handle
      refute Map.has_key?(query(to), "redeemed")
      assert stage(to) == 1

      # Same browser = the session cookie tab B received. The reload sends
      # the visitor on to return_to.
      same_browser = tab_b |> recycle() |> with_peer(unique_ip())
      assert {:error, {:redirect, %{to: "/checkout"}}} = live(same_browser, to)
    end

    test "opened on another device: the waiting tab gets no session and says so",
         %{conn: conn} do
      user = confirmed_user()
      {:ok, lv, _html} = live(conn, magic_link_page("/checkout"))
      request_link(lv, user.email)

      _other_device = get(fresh_conn(), emailed_link_path(user.email))
      {to, _flash} = assert_redirect(lv)

      # This browser never got a cookie. The first look does not conclude yet:
      # the other tab's cookie may still be on its way.
      {:ok, first_look, html} = live(conn, to)
      refute html =~ "You signed in on another device or browser."
      assert html =~ "Magic link sent!"

      # The second look, a moment later, still finds no session.
      again = recheck(first_look, to)
      assert %{"return_to" => "/checkout"} = query(again)
      assert stage(again) == 2

      tab_a = get(conn, again)
      assert html_response(tab_a, 200) =~ "You signed in on another device or browser."
      refute get_session(tab_a, :user_token)

      {:ok, _lv, html} = live(conn, again)
      assert html =~ "You signed in on another device or browser."
      refute html =~ "Magic link sent!"
    end

    test "the second look sets its own timer, and a cookie that landed by then wins",
         %{conn: conn} do
      user = confirmed_user()
      {:ok, lv, _html} = live(conn, magic_link_page("/checkout"))
      request_link(lv, user.email)

      # The other tab's response is "slow": its cookie is not in this browser
      # when the waiting tab first reloads.
      tab_b = get(fresh_conn(), emailed_link_path(user.email))
      {to, _flash} = assert_redirect(lv)
      {:ok, first_look, _html} = live(conn, to)

      # The timer fires on its own (1.5 s).
      {again, _flash} = assert_redirect(first_look, 3_000)
      assert stage(again) == 2

      # By now the cookie has landed: the reload signs the tab in and sends it on.
      same_browser = tab_b |> recycle() |> with_peer(unique_ip())
      assert {:error, {:redirect, %{to: "/checkout"}}} = live(same_browser, again)
    end

    test "a tab that was away (reconnected) reloads on its own and picks up the session",
         %{conn: conn} do
      user = confirmed_user()
      {:ok, lv, _html} = live(conn, magic_link_page("/checkout"))
      patched = request_link(lv, user.email)

      # The waiting notice carries the hook that reloads it after a reconnect.
      assert has_element?(lv, "#magic-link-waiting[phx-hook=MagicLinkWait]")

      # The link is used while the tab is disconnected (its message is lost;
      # this test does not wait for it).
      tab_b = get(fresh_conn(), emailed_link_path(user.email))

      # Back, the hook reloads the page at its own address: the browser's
      # cookie signs it in.
      same_browser = tab_b |> recycle() |> with_peer(unique_ip())
      assert {:error, {:redirect, %{to: "/checkout"}}} = live(same_browser, patched)
    end

    test "a reloaded handle with &redeemed=1 typed into it still waits", %{conn: conn} do
      path =
        magic_link_page(nil) <>
          "?request=" <>
          handle(Ecto.UUID.generate(), System.system_time(:second)) <> "&redeemed=1"

      {:ok, _lv, html} = live(conn, path)
      assert html =~ "Magic link sent!"
      refute html =~ "You signed in on another device or browser."
    end

    test "a link lifetime of 0 or less does not crash the page", %{conn: conn} do
      previous = Application.get_env(:phoenix_kit, :magic_link_for_login_expiry_minutes)
      Application.put_env(:phoenix_kit, :magic_link_for_login_expiry_minutes, -1)

      on_exit(fn ->
        if previous,
          do: Application.put_env(:phoenix_kit, :magic_link_for_login_expiry_minutes, previous),
          else: Application.delete_env(:phoenix_kit, :magic_link_for_login_expiry_minutes)
      end)

      {:ok, lv, _html} = live(conn, magic_link_page(nil))
      request_link(lv, confirmed_user().email)
      assert render(lv) =~ "The link has expired."
    end

    test "a reloaded tab waits again for its request", %{conn: conn} do
      user = confirmed_user()
      {:ok, lv, _html} = live(conn, magic_link_page("/checkout"))
      patched = request_link(lv, user.email)

      # Reload: a new LiveView on the patched address.
      {:ok, reloaded, html} = live(conn, patched)
      assert html =~ "Magic link sent!"

      _ = get(fresh_conn(), emailed_link_path(user.email))
      {to, _flash} = assert_redirect(reloaded)
      assert stage(to) == 1
    end

    test "only the matching request is told", %{conn: conn} do
      user = confirmed_user()
      {:ok, first, _} = live(conn, magic_link_page(nil))
      request_link(first, user.email)
      first_link = emailed_link_path(user.email)

      {:ok, second, _} = live(with_peer(conn, unique_ip()), magic_link_page(nil))
      request_link(second, user.email)
      second_link = emailed_link_path(user.email)

      # The second request revoked the first link.
      first_attempt = get(fresh_conn(), first_link)
      assert redirected_to(first_attempt) == Routes.path("/users/log-in")
      # A render round-trip makes the view handle its mailbox first.
      assert render(first) =~ "Magic link sent!"
      refute_redirected(first)

      _ = get(fresh_conn(), second_link)
      assert_redirect(second)
      assert render(first) =~ "Magic link sent!"
      refute_redirected(first)
    end

    test "a refused sign-in tells nobody", %{conn: conn} do
      user = confirmed_user()
      {:ok, lv, _} = live(conn, magic_link_page(nil))
      request_link(lv, user.email)
      link = emailed_link_path(user.email)

      {:ok, _} = Auth.update_user_status(user, %{"is_active" => false})
      _ = get(fresh_conn(), link)
      assert render(lv) =~ "Magic link sent!"
      refute_redirected(lv)
    end

    test "an address with no account gets the same kind of request", %{conn: conn} do
      {:ok, lv, _html} = live(conn, magic_link_page("/checkout"))
      patched = request_link(lv, "nobody-#{unique_email()}")

      assert %{"request" => handle} = query(patched)

      assert {:ok, %{"r" => id, "at" => at}} =
               Phoenix.Token.decrypt(@endpoint, @request_salt, handle)

      assert {:ok, _} = Ecto.UUID.cast(id)
      assert is_integer(at)
      assert render(lv) =~ "Magic link sent!"
    end

    test "the topic message carries no token and a local return_to only" do
      request_id = Ecto.UUID.generate()
      :ok = MagicLink.subscribe_request(request_id)

      MagicLink.broadcast_redeemed(request_id, "https://evil.example")
      assert_receive {:magic_link_redeemed, nil}

      MagicLink.broadcast_redeemed(request_id, "/\t/evil.example")
      assert_receive {:magic_link_redeemed, nil}

      MagicLink.broadcast_redeemed(request_id, "/checkout")
      assert_receive {:magic_link_redeemed, "/checkout"}
    end
  end

  describe "the answer's timing" do
    setup do
      Application.put_env(:phoenix_kit, :magic_link_response_floor_ms, 300)
      on_exit(fn -> Application.put_env(:phoenix_kit, :magic_link_response_floor_ms, 0) end)
    end

    # The unknown branch used to sleep 100 ms while a known address waited for
    # the relay: both now answer no sooner than the floor after the submit.
    for {label, known?} <- [{"an unknown", false}, {"a known", true}] do
      test "#{label} address answers no sooner than the floor", %{conn: conn} do
        email = if unquote(known?), do: confirmed_user().email, else: "nobody-#{unique_email()}"
        {:ok, lv, _html} = live(conn, magic_link_page("/checkout"))

        started = System.monotonic_time(:millisecond)
        request_link(lv, email)
        assert System.monotonic_time(:millisecond) - started >= 300
      end
    end
  end

  describe "a sign-in email the relay refuses" do
    setup do
      previous = Application.fetch_env(:phoenix_kit, PhoenixKit.Mailer)

      Application.put_env(:phoenix_kit, PhoenixKit.Mailer,
        adapter: PhoenixKitWeb.Users.MagicLinkFollowTest.EchoingRejectAdapter
      )

      on_exit(fn ->
        case previous do
          {:ok, value} -> Application.put_env(:phoenix_kit, PhoenixKit.Mailer, value)
          :error -> Application.delete_env(:phoenix_kit, PhoenixKit.Mailer)
        end
      end)
    end

    test "is logged without the recipient's address", %{conn: conn} do
      user = confirmed_user()
      [local, _domain] = String.split(user.email, "@")
      {:ok, lv, _html} = live(conn, magic_link_page(nil))

      log = ExUnit.CaptureLog.capture_log(fn -> request_link(lv, user.email) end)

      assert log =~ "[MagicLink] sign-in email not sent"
      assert log =~ "Recipient address rejected"
      refute log =~ user.email
      refute log =~ local
    end
  end

  describe "the request handle" do
    test "an expired request stops waiting", %{conn: conn} do
      old = System.system_time(:second) - (MagicLink.expiry_minutes() * 60 + 5)
      path = magic_link_page(nil) <> "?request=" <> handle(Ecto.UUID.generate(), old)

      {:ok, _lv, html} = live(conn, path)
      assert html =~ "The link has expired."
      refute html =~ "Magic link sent!"
    end

    test "the waiting state ends when the link expires", %{conn: conn} do
      request_id = Ecto.UUID.generate()

      path =
        magic_link_page(nil) <> "?request=" <> handle(request_id, System.system_time(:second))

      {:ok, lv, html} = live(conn, path)
      assert html =~ "Magic link sent!"

      send(lv.pid, {:magic_link_request_expired, request_id})
      html = render(lv)
      assert html =~ "The link has expired."
      refute html =~ "Magic link sent!"
    end

    test "a redeemed message arriving right after expiry redirects without a broken request handle",
         %{conn: conn} do
      request_id = Ecto.UUID.generate()

      path =
        magic_link_page("/checkout") <>
          "&request=" <> handle(request_id, System.system_time(:second))

      {:ok, lv, _html} = live(conn, path)
      send(lv.pid, {:magic_link_request_expired, request_id})
      _ = render(lv)

      send(lv.pid, {:magic_link_redeemed, "/checkout"})
      {to, _flash} = assert_redirect(lv)
      assert query(to) == %{"return_to" => "/checkout"}
      refute Map.has_key?(query(to), "request")
    end

    test "a forged or foreign handle is ignored", %{conn: conn} do
      {:ok, _lv, html} = live(conn, magic_link_page(nil) <> "?request=forged&redeemed=1")
      refute html =~ "Magic link sent!"
      refute html =~ "You signed in on another device or browser."

      foreign =
        Phoenix.Token.encrypt(@endpoint, "another salt", %{
          "r" => Ecto.UUID.generate(),
          "at" => System.system_time(:second)
        })

      {:ok, _lv, html} = live(conn, magic_link_page(nil) <> "?request=" <> foreign)
      refute html =~ "Magic link sent!"
    end
  end

  describe "translations" do
    test "the new notices are translated in every core locale" do
      msgids = [
        "You signed in on another device or browser.",
        "This page is still signed out. To sign in here as well, request a new link.",
        "The link has expired. Request a new one to sign in."
      ]

      for locale <- ~w(de es et fr it pl ru uk zh), msgid <- msgids do
        translated =
          Gettext.with_locale(PhoenixKitWeb.Gettext, locale, fn ->
            Gettext.dgettext(PhoenixKitWeb.Gettext, "default", msgid)
          end)

        assert translated != msgid, "#{locale}: #{msgid}"
      end
    end
  end

  describe "a signed-in visitor on a sign-in page" do
    setup %{conn: conn} do
      {:ok, conn: login_conn(conn, confirmed_user())}
    end

    for page <- ~w(/users/log-in /users/magic-link /users/register /users/qr-login
                   /users/reset-password /users/register/magic-link) do
      test "#{page} honours its return_to", %{conn: conn} do
        assert {:error, {:redirect, %{to: "/checkout"}}} =
                 live(conn, Routes.path(unquote(page)) <> "?return_to=/checkout")
      end
    end

    test "the waiting page's reload goes to return_to", %{conn: conn} do
      path =
        magic_link_page("/checkout") <>
          "&request=" <> handle(Ecto.UUID.generate(), System.system_time(:second))

      assert {:error, {:redirect, %{to: "/checkout"}}} = live(conn, path)
    end

    test "the session's user_return_to is used without a return_to", %{conn: conn} do
      conn = put_session(conn, :user_return_to, "/orders/7")

      assert {:error, {:redirect, %{to: "/orders/7"}}} =
               live(conn, Routes.path("/users/log-in"))
    end

    for evil <- ["https://evil.example", "//evil.example", "/\\evil.example", "/\t/evil.example"] do
      test "an off-site return_to #{inspect(evil)} is refused", %{conn: conn} do
        assert {:error, {:redirect, %{to: to}}} =
                 live(
                   conn,
                   Routes.path("/users/magic-link") <>
                     "?return_to=" <> URI.encode_www_form(unquote(evil))
                 )

        refute to =~ "evil.example"
        assert Routes.local_path?(to)
      end
    end

    test "a sign-in page as return_to is refused", %{conn: conn} do
      assert {:error, {:redirect, %{to: to}}} =
               live(conn, Routes.path("/users/log-in") <> "?return_to=/users/log-out")

      refute to =~ "log-out"
    end

    test "the redirect_if_user_is_authenticated plug honours a safe return_to", %{conn: conn} do
      user = confirmed_user()

      run = fn query ->
        conn
        |> Map.put(:query_string, query)
        |> Map.put(:query_params, %Plug.Conn.Unfetched{aspect: :query_params})
        |> assign(:phoenix_kit_current_user, user)
        |> UserAuth.redirect_if_user_is_authenticated([])
      end

      assert run.("return_to=%2Fcheckout") |> redirected_to() == "/checkout"

      to = run.("return_to=" <> URI.encode_www_form("//evil.example")) |> redirected_to()
      refute to =~ "evil.example"
      assert Routes.local_path?(to)
    end
  end
end
