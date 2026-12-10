defmodule PhoenixKitWeb.Users.SessionRenewalTest do
  @moduledoc """
  A session in use is renewed (`SessionValidity`, V239): an HTTP request moves its
  `last_used_at` forward (through `PhoenixKitWeb.Plugs.Integration` on a host's own pages, and
  through the fetch plugs on the kit's), at most once a day, and re-issues the remember-me
  cookie the browser already holds; a connected LiveView mount moves it too. An expired
  session is never revived, and a session-only sign-in never gets a cookie.
  """
  use PhoenixKitWeb.ConnCase, async: false

  import Ecto.Query

  alias PhoenixKit.Settings
  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Users.Auth.{SessionValidity, UserToken}
  alias PhoenixKit.Utils.Routes
  alias PhoenixKitWeb.Plugs.Integration
  alias PhoenixKitWeb.Users.Auth, as: UserAuth

  @password "ValidPassword123!"

  defp unique_email, do: "srn_#{System.unique_integer([:positive])}@example.com"

  setup do
    # The first user in a fresh sandbox becomes Owner; seed one so the user under test is an
    # ordinary account.
    {:ok, seed} = Auth.register_user(%{email: unique_email(), password: @password})
    {:ok, _} = Auth.admin_confirm_user(seed)

    {:ok, user} = Auth.register_user(%{email: unique_email(), password: @password})
    {:ok, user} = Auth.admin_confirm_user(user)
    %{user: user}
  end

  defp days_ago(days),
    do: DateTime.utc_now() |> DateTime.add(-days * 86_400, :second) |> DateTime.truncate(:second)

  defp set!(token, fields) do
    {1, _} =
      Repo.update_all(from(t in UserToken, where: t.token == ^token and t.context == "session"),
        set: fields
      )

    :ok
  end

  defp last_used(token),
    do: Repo.get_by!(UserToken, token: token, context: "session").last_used_at

  defp fresh?(token), do: DateTime.diff(DateTime.utc_now(), last_used(token)) in 0..5

  # A remembered sign-in through the form: the signed cookie and the token it holds.
  defp remembered_sign_in(user) do
    ip = {10, 78, :rand.uniform(250), :rand.uniform(250)}

    conn =
      %{build_conn() | remote_ip: ip}
      |> post(Routes.path("/users/log-in"), %{
        "user" => %{
          "email_or_username" => user.email,
          "password" => @password,
          "remember_me" => "true"
        }
      })

    %{value: cookie} = conn.resp_cookies[UserAuth.remember_me_cookie()]
    {cookie, get_session(conn, :user_token)}
  end

  # A request to a host page: only the integration plug runs.
  defp host_request(cookies, session) do
    cookies
    |> Enum.reduce(build_conn(:get, "/about"), fn {name, value}, conn ->
      put_req_cookie(conn, name, value)
    end)
    |> Map.put(:secret_key_base, @endpoint.config(:secret_key_base))
    |> init_test_session(session)
    |> Integration.call(Integration.init([]))
  end

  defp reissued_cookie(conn), do: conn.resp_cookies[UserAuth.remember_me_cookie()]

  describe "an HTTP request" do
    test "moves last_used_at forward, and the session marker spares the next one a query", %{
      user: user
    } do
      token = Auth.generate_user_session_token(user)
      set!(token, last_used_at: days_ago(2))

      conn = host_request(%{}, %{user_token: token})
      assert fresh?(token)

      # The same browser again within the day: nothing is asked of the database.
      two_days_ago = days_ago(2)
      set!(token, last_used_at: two_days_ago)
      _again = host_request(%{}, get_session(conn))
      assert last_used(token) == two_days_ago

      # Another account active in the same session is renewed at once.
      other = Auth.generate_user_session_token(user)
      set!(other, last_used_at: two_days_ago)
      _switched = host_request(%{}, Map.put(get_session(conn), "user_token", other))
      assert fresh?(other)
    end

    test "renews through the fetch plugs too", %{user: user} do
      token = Auth.generate_user_session_token(user)
      set!(token, last_used_at: days_ago(2))

      conn =
        build_conn(:get, "/")
        |> init_test_session(%{user_token: token})
        |> UserAuth.fetch_phoenix_kit_current_scope([])

      assert conn.assigns.phoenix_kit_current_user.uuid == user.uuid
      assert fresh?(token)
      assert get_session(conn, :pk_session_used)
    end

    test "never revives an expired session that it carries", %{user: user} do
      {cookie, token} = remembered_sign_in(user)
      old = days_ago(61)
      set!(token, inserted_at: old, last_used_at: old)

      conn = host_request(%{UserAuth.remember_me_cookie() => cookie}, %{user_token: token})

      assert last_used(token) == old
      refute Auth.get_user_by_session_token(token)
      refute match?(%{max_age: max} when max > 0, reissued_cookie(conn))
    end

    test "keeps the root of a stack alive while another account is used", %{user: user} do
      root = Auth.generate_user_session_token(user)
      {:ok, other_user} = Auth.register_user(%{email: unique_email(), password: @password})
      added = Auth.generate_user_session_token(other_user)
      set!(root, last_used_at: days_ago(59))
      set!(added, last_used_at: days_ago(2))

      host_request(%{}, %{user_token: added, pk_session_accounts: [root, added]})

      assert fresh?(root)
      assert fresh?(added)
    end
  end

  describe "the remember-me cookie" do
    test "is re-issued with a fresh lifetime when the browser holds it", %{user: user} do
      {cookie, token} = remembered_sign_in(user)
      set!(token, last_used_at: days_ago(2))

      conn = host_request(%{UserAuth.remember_me_cookie() => cookie}, %{user_token: token})

      assert fresh?(token)
      assert %{max_age: max_age} = reissued_cookie(conn)
      assert max_age == SessionValidity.seconds()
    end

    test "is re-issued when the session is rebuilt from it", %{user: user} do
      {cookie, token} = remembered_sign_in(user)
      set!(token, last_used_at: days_ago(2))

      conn = host_request(%{UserAuth.remember_me_cookie() => cookie}, %{})

      assert get_session(conn, :user_token) == token
      assert fresh?(token)
      assert %{max_age: max_age} = reissued_cookie(conn)
      assert max_age == SessionValidity.seconds()
    end

    test "is re-issued once a day even when a LiveView renewed the row first", %{user: user} do
      {cookie, token} = remembered_sign_in(user)
      # The row is fresh (a LiveView mount wrote it), the browser has no marker yet.
      conn = host_request(%{UserAuth.remember_me_cookie() => cookie}, %{user_token: token})
      assert %{max_age: _} = reissued_cookie(conn)
    end

    test "is never created for a session-only sign-in", %{user: user} do
      token = Auth.generate_user_session_token(user)
      set!(token, last_used_at: days_ago(2))

      conn = host_request(%{}, %{user_token: token})

      assert fresh?(token)
      refute reissued_cookie(conn)
    end

    test "is left alone while remember-me is switched off", %{user: user} do
      {cookie, token} = remembered_sign_in(user)
      set!(token, last_used_at: days_ago(2))
      Settings.update_boolean_setting("remember_me_enabled", false)
      on_exit(fn -> Settings.update_boolean_setting("remember_me_enabled", true) end)

      conn = host_request(%{UserAuth.remember_me_cookie() => cookie}, %{user_token: token})

      assert fresh?(token)
      refute reissued_cookie(conn)
    end

    test "is not re-issued for a token this session does not use", %{user: user} do
      {cookie, _remembered} = remembered_sign_in(user)
      other = Auth.generate_user_session_token(user)

      conn = host_request(%{UserAuth.remember_me_cookie() => cookie}, %{user_token: other})
      refute reissued_cookie(conn)
    end
  end

  describe "a LiveView mount" do
    defp socket(connected?) do
      %Phoenix.LiveView.Socket{
        view: PhoenixKitWeb.Live.Users.Users,
        transport_pid: if(connected?, do: self()),
        assigns: %{__changed__: %{}, flash: %{}},
        private: %{
          connect_params: %{},
          connect_info: %{uri: URI.parse("http://localhost/phoenix_kit/account")},
          lifecycle: %Phoenix.LiveView.Lifecycle{},
          live_temp: %{}
        },
        router: PhoenixKitWeb.Router
      }
    end

    defp mount(session, connected?) do
      {:cont, socket} =
        UserAuth.on_mount(:phoenix_kit_mount_current_user, %{}, session, socket(connected?))

      socket
    end

    test "refreshes last_used_at on the connected mount", %{user: user} do
      token = Auth.generate_user_session_token(user)
      set!(token, last_used_at: days_ago(2))

      socket = mount(%{"user_token" => token}, true)

      assert socket.assigns.phoenix_kit_current_user.uuid == user.uuid
      assert fresh?(token)
    end

    test "leaves it to the HTTP request on the static render", %{user: user} do
      token = Auth.generate_user_session_token(user)
      two_days_ago = days_ago(2)
      set!(token, last_used_at: two_days_ago)

      mount(%{"user_token" => token}, false)
      assert last_used(token) == two_days_ago
    end

    test "trusts a fresh marker from the last HTTP request", %{user: user} do
      token = Auth.generate_user_session_token(user)
      two_days_ago = days_ago(2)
      set!(token, last_used_at: two_days_ago)
      marker = [System.system_time(:second) - 60, :erlang.phash2(token)]

      mount(%{"user_token" => token, "pk_session_used" => marker}, true)
      assert last_used(token) == two_days_ago
    end

    test "never revives an expired session", %{user: user} do
      token = Auth.generate_user_session_token(user)
      old = days_ago(61)
      set!(token, inserted_at: old, last_used_at: old)

      socket = mount(%{"user_token" => token}, true)

      refute socket.assigns.phoenix_kit_current_user
      assert last_used(token) == old
    end
  end
end
