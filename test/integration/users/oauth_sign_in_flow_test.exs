defmodule PhoenixKit.Integration.Users.OAuthSignInFlowTest do
  @moduledoc """
  What happens around the account rules of `/users/auth/:provider`: the round trip itself,
  the session keys, where the person lands, "add account", the refusals and the log. The real
  Ueberauth strategies run against a fake provider.

  "changes with the seam" pins the behaviour that is going to be changed on purpose.
  """
  use PhoenixKitWeb.ConnCase, async: false

  @moduletag :capture_log

  import ExUnit.CaptureLog
  import PhoenixKit.DataCase, only: [capture_debug_log: 1, demote_seed_owner: 1]
  import PhoenixKit.Test.OAuthSignInHelpers

  alias PhoenixKit.ModuleRegistry
  alias PhoenixKit.Test.FakeOAuthProvider
  alias PhoenixKit.Test.ManagedOrganizationFixtures, as: Orgs
  alias PhoenixKit.Test.RateLimitIsolation
  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Users.Auth.User
  alias PhoenixKit.Users.OAuthConfig
  alias PhoenixKit.Users.OAuthProvider
  alias PhoenixKit.Users.RateLimiter
  alias PhoenixKit.Users.Referrals
  alias PhoenixKit.Utils.Routes
  alias PhoenixKitWeb.Users.MultiSession

  @providers [:google, :github, :facebook]
  @password "ValidPassword123!"
  @remember_cookie "_phoenix_kit_web_user_remember_me"
  @session_keys [:oauth_return_to, :oauth_referral_code, :oauth_add_account_intent]

  defmodule StubReferrals do
    @moduledoc false
    def module_key, do: "referrals"
    def get_config, do: %{enabled: true, required: true}
    def get_code_by_string("GOODCODE"), do: %{code: "GOODCODE", status: true}
    def get_code_by_string(_), do: nil
    def expired?(_code), do: false
    def usage_limit_reached?(_code), do: false

    def use_code(code, user_uuid) do
      send(self(), {:use_code, code, user_uuid})
      {:ok, %{code: code, user_uuid: user_uuid}}
    end
  end

  setup %{conn: conn} do
    setup_providers()
    {:ok, conn: browser(conn)}
  end

  # ── The round trip ─────────────────────────────────────────────────

  describe "the round trip" do
    for provider <- @providers do
      test "#{provider}: what the browser and the server are sent with", %{conn: conn} do
        provider = unquote(provider)
        person = FakeOAuthProvider.person(provider)
        FakeOAuthProvider.serve(person)

        {conn, query} = start(conn, provider)

        assert query["client_id"] == client_id(provider)
        assert query["redirect_uri"] == "https://www.example.com" <> callback_path(provider)
        assert query["response_type"] == "code"
        assert query["scope"] == scope(provider)
        assert byte_size(query["state"]) > 0
        assert provider_requests() == []

        conn = come_back(conn, provider, %{"code" => "the-code", "state" => query["state"]})

        assert signed_in_user(conn).email == person.email
        assert [exchange | reads] = provider_requests()
        assert exchange.method == :post

        body = URI.decode_query(exchange.body)
        assert body["code"] == "the-code"
        assert body["client_id"] == client_id(provider)
        assert body["client_secret"] == secret(provider)

        assert body["redirect_uri"] == exchanged_redirect_uri(provider, query)

        assert reads != []

        for read <- reads do
          authorization = for {"authorization", value} <- read.headers, do: value
          assert [value] = authorization
          assert value =~ person.access_token
        end
      end
    end

    # The settings page reloads the providers on save; a sign-in that is on its way then
    # finishes with the keys of the reload.
    test "keys saved while the person is at the provider are the ones used", %{conn: conn} do
      new_secret = "google-client-secret-rotated-9876543210"

      conn =
        sign_in(conn, FakeOAuthProvider.person(:google),
          between: fn conn ->
            set("oauth_google_client_secret", new_secret)
            :ok = OAuthConfig.configure_providers()
            conn
          end
        )

      assert signed_in_user(conn)
      assert [exchange | _] = provider_requests()
      assert URI.decode_query(exchange.body)["client_secret"] == new_secret
    end
  end

  # ── The session keys ───────────────────────────────────────────────

  describe "what the first phase keeps for the second" do
    test "return_to, the referral code and the add-account mark", %{conn: conn} do
      {conn, _} =
        start(conn, :google, %{
          "return_to" => "/somewhere",
          "referral_code" => "GOODCODE",
          "add_account" => "1"
        })

      assert get_session(conn, :oauth_return_to) == "/somewhere"
      assert get_session(conn, :oauth_referral_code) == "GOODCODE"
      assert get_session(conn, :oauth_add_account_intent) == "add_account"
    end

    test "an attempt without them drops what an abandoned one left", %{conn: conn} do
      {conn, _} =
        conn
        |> init_test_session(%{
          oauth_return_to: "/somewhere",
          oauth_referral_code: "GOODCODE",
          oauth_add_account_intent: "add_account"
        })
        |> start(:google)

      assert_keys_cleared(conn)
    end

    test "a sign-in takes them away", %{conn: conn} do
      conn = sign_in(conn, FakeOAuthProvider.person(:google), params: full_params())

      assert_keys_cleared(conn)
    end

    test "a refusal by the account rules takes them away", %{conn: conn} do
      person = FakeOAuthProvider.person(:google, %{verified: false})
      account(person.email)

      conn = sign_in(conn, person, params: full_params())

      assert_refused(conn)
      assert_keys_cleared(conn)
    end

    test "a failure at the provider takes them away", %{conn: conn} do
      FakeOAuthProvider.serve(FakeOAuthProvider.person(:google))
      {conn, query} = start(conn, :google, full_params())

      conn =
        come_back(conn, :google, %{"error" => "access_denied", "state" => query["state"]})

      assert_refused(conn)
      assert_keys_cleared(conn)
    end

    defp full_params do
      %{"return_to" => "/somewhere", "referral_code" => "GOODCODE", "add_account" => "0"}
    end
  end

  # ── Where the person lands ─────────────────────────────────────────

  describe "return_to" do
    test "a local path is honoured", %{conn: conn} do
      return_to = Routes.path("/dashboard/settings")

      conn =
        sign_in(conn, FakeOAuthProvider.person(:google), params: %{"return_to" => return_to})

      assert redirected_to(conn) == return_to
    end

    test "an address elsewhere and the sign-out page are not", %{conn: conn} do
      plain = sign_in(conn, FakeOAuthProvider.person(:google))
      default = redirected_to(plain)

      for return_to <- [
            "https://evil.example/x",
            "//evil.example/x",
            Routes.path("/users/log-out")
          ] do
        conn =
          build_conn()
          |> browser()
          |> sign_in(FakeOAuthProvider.person(:google), params: %{"return_to" => return_to})

        assert signed_in_user(conn)
        assert redirected_to(conn) == default, "followed #{return_to}"
      end
    end
  end

  describe "remembering the sign-in" do
    test "follows the site's setting", %{conn: conn} do
      conn = sign_in(conn, FakeOAuthProvider.person(:google))
      assert conn.resp_cookies[@remember_cookie].max_age > 0

      set("remember_me_default", false)

      conn = build_conn() |> browser() |> sign_in(FakeOAuthProvider.person(:google))
      assert signed_in_user(conn)
      refute conn.resp_cookies[@remember_cookie][:value]
    end
  end

  # ── What the callback passes on ────────────────────────────────────

  describe "the address, the location setting and the referral code" do
    test "registration is limited by the browser's address", %{conn: conn} do
      spend_registrations(conn)
      person = FakeOAuthProvider.person(:google)

      conn = sign_in(conn, person)

      assert_refused(conn)
      assert "Authentication failed: email: " <> _ = flash(conn, :error)
      refute Auth.get_user_by_email(person.email)
    end

    test "the address is stored only when the site tracks location", %{conn: conn} do
      # 127.0.0.1 is answered without a lookup, so this stays off the network.
      local = %{conn | remote_ip: {127, 0, 0, 1}}

      first = FakeOAuthProvider.person(:google)
      assert signed_in_user(sign_in(local, first))
      assert Auth.get_user_by_email(first.email).registration_ip == nil

      set("track_registration_geolocation", true)

      second = FakeOAuthProvider.person(:google)
      assert signed_in_user(sign_in(local, second))
      assert Auth.get_user_by_email(second.email).registration_ip == "127.0.0.1"
    end

    test "a referral code admits the account the sign-in created, and only that one", %{
      conn: conn
    } do
      ModuleRegistry.register(StubReferrals)
      on_exit(fn -> ModuleRegistry.unregister(StubReferrals) end)
      params = %{"referral_code" => "GOODCODE"}

      person = FakeOAuthProvider.person(:google)
      conn = sign_in(conn, person, params: params)
      user = signed_in_user(conn)
      assert_received {:use_code, "GOODCODE", uuid}
      assert uuid == user.uuid
      assert Referrals.marked_satisfied?(Repo.get!(User, user.uuid))

      existing = FakeOAuthProvider.person(:google)
      account(existing.email)

      assert build_conn()
             |> browser()
             |> sign_in(existing, params: params)
             |> signed_in_user()

      refute_received {:use_code, _, _}
    end

    # The sign-in gets the request's claim to be first Owner, which a public host has not.
    test "with no Owner yet a public visitor is not made one", %{conn: conn} do
      demote_seed_owner(%{})
      person = FakeOAuthProvider.person(:google)

      {conn, _log} = with_log(fn -> sign_in(conn, person) end)

      assert_refused(conn)
      assert "Authentication failed: " <> _ = flash(conn, :error)
      refute Auth.get_user_by_email(person.email)
    end
  end

  # ── Add account ────────────────────────────────────────────────────

  describe "add account" do
    setup %{conn: conn} do
      set("multi_session_enabled", true)
      root = account("root_#{System.unique_integer([:positive])}@example.com")
      token = Auth.generate_user_session_token(root)

      {:ok,
       root: root,
       token: token,
       conn: init_test_session(conn, %{user_token: token, pk_session_accounts: [token]})}
    end

    @add %{"add_account" => "1"}

    test "puts the account on the stack and makes it the active one", %{conn: conn} = s do
      # Unlike an ordinary sign-in, this one keeps `return_to` only if the router serves it.
      return_to = "/__test/crawlers-no-index-probe"
      person = FakeOAuthProvider.person(:google)

      conn = sign_in(conn, person, params: Map.put(@add, "return_to", return_to))

      assert signed_in_user(conn).email == person.email
      assert [first, added] = get_session(conn, :pk_session_accounts)
      assert first == s.token
      assert added == get_session(conn, :user_token)
      assert Auth.get_user_by_session_token(first).uuid == s.root.uuid
      assert flash(conn, :info) == "Account added."
      assert redirected_to(conn) == return_to
    end

    test "an account already on the stack", %{conn: conn, token: token, root: root} do
      person = FakeOAuthProvider.person(:google, %{email: root.email})

      conn = sign_in(conn, person, params: @add)

      assert_kept(conn, token)
      assert flash(conn, :error) == "That account is already in your session."
    end

    test "a full stack", %{conn: conn, token: token} do
      tokens =
        for n <- 1..4 do
          user = account("stacked#{n}_#{System.unique_integer([:positive])}@example.com")
          Auth.generate_user_session_token(user)
        end

      conn = init_test_session(conn, %{pk_session_accounts: [token | tokens]})
      conn = sign_in(conn, FakeOAuthProvider.person(:google), params: @add)

      assert_kept(conn, token)
      assert flash(conn, :error) == "Maximum number of accounts reached."
    end

    test "a deactivated account", %{conn: conn, token: token} do
      person = FakeOAuthProvider.person(:google)
      set_columns(account(person.email), is_active: false)

      conn = sign_in(conn, person, params: @add)

      assert_kept(conn, token)
      assert flash(conn, :error) == "That account is inactive."
    end

    test "switched off while the person was at the provider: no ordinary sign-in instead", %{
      conn: conn,
      token: token
    } do
      person = FakeOAuthProvider.person(:google)

      conn =
        sign_in(conn, person,
          params: @add,
          between: fn conn ->
            set("multi_session_enabled", false)
            conn
          end
        )

      assert_kept(conn, token)
      assert flash(conn, :error) == "Account switching is currently disabled."
      # The account rules had already run: the account exists and is linked.
      assert Auth.get_user_by_email(person.email)
      assert Repo.get_by(OAuthProvider, provider_uid: person.uid)
    end

    test "with no session to add to: nobody is signed in", %{} do
      person = FakeOAuthProvider.person(:google)

      conn = build_conn() |> browser() |> sign_in(person, params: @add)

      assert signed_in_user(conn) == nil
      assert flash(conn, :error) == "Account switching is currently disabled."
    end

    test "is refused before it starts while acting for an organization", %{} do
      %{conn: conn} = acting_browser()

      conn = get(conn, auth_path(:google), @add)

      assert redirected_to(conn) != log_in_path()
      refute redirected_to(conn) =~ "accounts.google.com"

      assert flash(conn, :error) ==
               "Return to your own account before adding another account."

      refute get_session(conn, :oauth_add_account_intent)
    end
  end

  describe "a signed-in person whose provider has another address" do
    test "is signed into that address's account instead", %{conn: conn} do
      mine = account("mine_#{System.unique_integer([:positive])}@example.com")
      token = Auth.generate_user_session_token(mine)
      person = FakeOAuthProvider.person(:google)

      conn =
        conn
        |> init_test_session(%{user_token: token, pk_session_accounts: [token]})
        |> sign_in(person, params: %{"return_to" => Routes.path("/dashboard/settings")})

      assert signed_in_user(conn).email == person.email
      assert Repo.get_by!(OAuthProvider, provider_uid: person.uid).user_uuid != mine.uuid
    end
  end

  # ── Who may not come in ────────────────────────────────────────────

  describe "accounts that may not sign in" do
    for provider <- @providers do
      test "#{provider}: a deactivated account gets no session", %{conn: conn} do
        person = FakeOAuthProvider.person(unquote(provider))
        set_columns(account(person.email), is_active: false)

        {conn, _log} = with_log(fn -> sign_in(conn, person) end)

        assert_refused(conn)

        assert flash(conn, :error) ==
                 "This account is not active. Contact an administrator."

        # The success message is already set when `log_in_user` refuses.
        assert flash(conn, :info) =~ "Successfully signed in with"
      end
    end

    for reached_by <- [:address, :link], kind <- [:service, :managed] do
      test "a #{kind} account reached by its #{reached_by}", %{conn: conn} do
        person = FakeOAuthProvider.person(:google)
        user = refused_account(unquote(kind), person)

        if unquote(reached_by) == :link do
          link(user, person)
        end

        links = Repo.aggregate(OAuthProvider, :count)
        {conn, log} = with_log(fn -> sign_in(conn, person) end)

        assert_refused(conn)

        assert flash(conn, :error) ==
                 "Authentication failed. Please try again or use a different sign-in method."

        # The reason, not the wording around it.
        assert log =~ reason(unquote(kind))
        assert Repo.aggregate(OAuthProvider, :count) == links
        assert Repo.get!(User, user.uuid).custom_fields["oauth_avatar_url"] == nil
      end
    end

    defp reason(:service), do: "api_only_account"
    defp reason(:managed), do: "managed_organization"

    # A managed organization has an address nobody receives mail at, so only a link or a
    # provider claiming that address could reach it.
    defp refused_account(:managed, person) do
      Orgs.organization(%{email: person.email})
    end

    defp refused_account(:service, person) do
      user = account(person.email)
      set_columns(user, api_only: true)
      Repo.get!(User, user.uuid)
    end

    test "registration closed: a new person is refused, an existing account is not", %{
      conn: conn
    } do
      set("allow_registration", false)
      person = FakeOAuthProvider.person(:google)

      refused = sign_in(conn, person)

      assert_refused(refused)

      assert flash(refused, :error) ==
               "Registration is currently disabled. Contact an administrator for access."

      refute Auth.get_user_by_email(person.email)

      existing = FakeOAuthProvider.person(:google)
      account(existing.email)
      assert build_conn() |> browser() |> sign_in(existing) |> signed_in_user()
    end
  end

  # ── Refused before it starts ───────────────────────────────────────

  describe "a sign-in that does not start" do
    for provider <- @providers do
      test "#{provider}: the site's switch is off", %{conn: conn} do
        set("oauth_enabled", false)

        {conn, _log} = with_log(fn -> get(conn, auth_path(unquote(provider))) end)

        assert_refused(conn)

        assert flash(conn, :error) ==
                 "OAuth authentication is currently disabled. " <>
                   "Please contact your administrator to enable it."
      end

      test "#{provider}: its own switch is off", %{conn: conn} do
        provider = unquote(provider)
        set("oauth_#{provider}_enabled", false)

        {conn, _log} = with_log(fn -> get(conn, auth_path(provider)) end)

        assert_refused(conn)
        assert flash(conn, :error) == "OAuth provider '#{provider}' is currently disabled."
      end

      test "#{provider}: a key is missing", %{conn: conn} do
        provider = unquote(provider)
        set("oauth_#{provider}_#{secret_name(provider)}", "")

        {conn, _log} = with_log(fn -> get(conn, auth_path(provider)) end)

        assert_refused(conn)

        assert flash(conn, :error) ==
                 "OAuth provider '#{provider}' is not configured. " <>
                   "Please contact your administrator."
      end
    end

    test "an unknown provider, in both phases", %{conn: conn} do
      for path <- [auth_path("twitter"), callback_path("twitter")] do
        {conn, _log} = with_log(fn -> get(conn, path, %{"code" => "x"}) end)

        assert_refused(conn)
        assert flash(conn, :error) == "Unknown OAuth provider: twitter"
        assert provider_requests() == []
      end
    end
  end

  # ── Back without a sign-in ─────────────────────────────────────────

  describe "a return that signs nobody in" do
    for provider <- @providers do
      test "#{provider}: cancelled at the provider", %{conn: conn} do
        {conn, _log} = with_log(fn -> return_cancelled(conn, unquote(provider)) end)

        assert_failed(conn)
        assert provider_requests() == []
      end

      test "#{provider}: a wrong state", %{conn: conn} do
        {conn, log} = with_log(fn -> return_with_wrong_state(conn, unquote(provider)) end)

        assert_failed(conn)
        assert log =~ "csrf_attack"
        assert provider_requests() == []
      end

      test "#{provider}: the code exchange fails", %{conn: conn} do
        {conn, _log} = with_log(fn -> return_with_refused_code(conn, unquote(provider)) end)

        assert_failed(conn)
        assert [%{method: :post}] = provider_requests()
      end
    end

    test "a return with no first phase behind it", %{conn: conn} do
      FakeOAuthProvider.serve(FakeOAuthProvider.person(:google))

      {conn, _log} =
        with_log(fn -> come_back(conn, :google, %{"code" => "x", "state" => "y"}) end)

      assert_failed(conn)
      assert provider_requests() == []
    end

    for {provider, code} <- [google: "invalid_grant", github: "bad_verification_code"] do
      test "#{provider}: the failed exchange is logged with its code", %{conn: conn} do
        {_, log} = with_log(fn -> return_with_refused_code(conn, unquote(provider)) end)

        assert log =~ unquote(code)
      end
    end

    test "github: an HTTP error from the token endpoint", %{conn: conn} do
      {conn, _log} = with_log(fn -> return_with_github_http_error(conn) end)

      assert_failed(conn)
      assert [%{method: :post}] = provider_requests()
    end
  end

  # ── The log ────────────────────────────────────────────────────────

  describe "the log" do
    test "a sign-in is logged with the account and the provider", %{conn: conn} do
      person = FakeOAuthProvider.person(:google)

      log = capture_debug_log(fn -> send(self(), {:conn, sign_in(conn, person)}) end)

      assert_received {:conn, conn}
      user = signed_in_user(conn)
      line = phoenix_kit_line(log, "authenticated via OAuth")
      assert line =~ user.uuid
      assert line =~ "google"
    end

    test "no token and no secret of the provider in the lines of PhoenixKit", %{conn: conn} do
      person = FakeOAuthProvider.person(:google)

      log = capture_debug_log(fn -> send(self(), {:conn, sign_in(conn, person)}) end)

      assert_received {:conn, conn}
      assert signed_in_user(conn)

      lines =
        log |> String.split("\n") |> Enum.filter(&(&1 =~ "PhoenixKit" or &1 =~ "OAuth:"))

      assert lines != []

      for line <- lines, secret <- [person.access_token, person.refresh_token] do
        refute line =~ secret
      end

      refute Enum.any?(lines, &(&1 =~ secret(:google)))
    end
  end

  # ── What is going to change on purpose ─────────────────────────────

  describe "changes with the seam" do
    # Becomes: the return checks both switches and the keys again and refuses.
    for {name, key, value} <- [
          {"the site's switch", "oauth_enabled", "false"},
          {"the provider's switch", "oauth_google_enabled", "false"},
          {"the keys", "oauth_google_client_secret", ""}
        ] do
      test "#{name} taken away while the person is at the provider still signs in", %{
        conn: conn
      } do
        conn =
          sign_in(conn, FakeOAuthProvider.person(:google),
            between: fn conn ->
              set(unquote(key), unquote(value))
              :ok = OAuthConfig.configure_providers()
              conn
            end
          )

        assert signed_in_user(conn)
      end
    end

    # Becomes: one general message, whatever the provider or the strategy said.
    for provider <- @providers do
      test "#{provider}: a cancelled sign-in shows the strategy's text", %{conn: conn} do
        {conn, _log} = with_log(fn -> return_cancelled(conn, unquote(provider)) end)

        assert flash(conn, :error) == "Authentication failed: No code received"
      end

      test "#{provider}: a wrong state shows the strategy's text", %{conn: conn} do
        {conn, _log} = with_log(fn -> return_with_wrong_state(conn, unquote(provider)) end)

        assert flash(conn, :error) ==
                 "Authentication failed: Cross-Site Request Forgery attack"
      end
    end

    # Becomes: one general message.
    test "a failed exchange shows what Google said", %{conn: conn} do
      {conn, _log} = with_log(fn -> return_with_refused_code(conn, :google) end)

      assert flash(conn, :error) == "Authentication failed: Bad Request"
    end

    # Becomes: one general message.
    test "a failed exchange with GitHub shows what GitHub said", %{conn: conn} do
      {conn, _log} = with_log(fn -> return_with_refused_code(conn, :github) end)

      assert flash(conn, :error) ==
               "Authentication failed: The code passed is incorrect or expired."
    end

    # Becomes: one general message.
    test "an HTTP error from GitHub's token endpoint shows the strategy's text", %{conn: conn} do
      {conn, _log} = with_log(fn -> return_with_github_http_error(conn) end)

      assert flash(conn, :error) == "Authentication failed: Failed to obtain an access token"
    end

    # Becomes: one general message. Today the whole answer of Facebook's token endpoint,
    # headers and body, is put on the page.
    test "a failed exchange with Facebook shows its whole answer", %{conn: conn} do
      {conn, _log} = with_log(fn -> return_with_refused_code(conn, :facebook) end)

      message = flash(conn, :error)
      assert message =~ "Server responded with status: 400"
      assert message =~ "content-type: application/json"
      assert message =~ "Code was already used"
    end

    # Becomes: a refusal with a message.
    test "a return to a browser acting for an organization is a server error", %{} do
      set("multi_session_enabled", true)
      %{conn: plain, person: person} = plain_browser()
      FakeOAuthProvider.serve(FakeOAuthProvider.person(:google))
      {started, query} = start(plain, :google, %{"add_account" => "1"})

      session =
        plain |> acting_as_organization(person) |> get_session() |> Map.new()

      cookie = "ueberauth.state_param.google"

      returning =
        build_conn()
        |> browser()
        |> put_req_cookie(cookie, started.resp_cookies[cookie].value)
        |> init_test_session(Map.put(session, "oauth_add_account_intent", "add_account"))

      assert_error_sent 500, fn ->
        come_back(returning, :google, %{"code" => "the-code", "state" => query["state"]})
      end
    end

    # Becomes: uuid, provider and code only.
    test "the log names the address of a sign-in", %{conn: conn} do
      person = FakeOAuthProvider.person(:google)

      log = capture_debug_log(fn -> sign_in(conn, person) end)

      assert phoenix_kit_line(log, "authenticated via OAuth") =~ person.email
    end

    # Becomes: no address.
    test "the log names the address of a refused link", %{conn: conn} do
      person = FakeOAuthProvider.person(:google, %{verified: false})
      account(person.email)

      {_, log} = with_log(fn -> sign_in(conn, person) end)

      assert phoenix_kit_line(log, "OAuth link refused") =~ person.email
    end

    # Becomes: no address.
    test "the log names the address of a registration that failed", %{conn: conn} do
      spend_registrations(conn)
      person = FakeOAuthProvider.person(:google)

      {_, log} = with_log(fn -> sign_in(conn, person) end)

      assert phoenix_kit_line(log, "OAuth authentication failed") =~ person.email
    end

    # Becomes: no address.
    test "the log names the address of a refused registration", %{conn: conn} do
      set("allow_registration", false)
      person = FakeOAuthProvider.person(:google)

      log = capture_debug_log(fn -> sign_in(conn, person) end)

      assert phoenix_kit_line(log, "OAuth registration refused") =~ person.email
    end
  end

  # ── Returns that fail ──────────────────────────────────────────────

  defp return_cancelled(conn, provider) do
    FakeOAuthProvider.serve(FakeOAuthProvider.person(provider))
    {conn, query} = start(conn, provider)
    come_back(conn, provider, %{"error" => "access_denied", "state" => query["state"]})
  end

  defp return_with_wrong_state(conn, provider) do
    FakeOAuthProvider.serve(FakeOAuthProvider.person(provider))
    {conn, _query} = start(conn, provider)
    come_back(conn, provider, %{"code" => "the-code", "state" => "not-the-state"})
  end

  # Each provider's own way of refusing a code: GitHub answers 200 with an error in the body.
  defp return_with_refused_code(conn, provider) do
    answer =
      case provider do
        :google ->
          {400, %{"error" => "invalid_grant", "error_description" => "Bad Request"}}

        :github ->
          {200,
           %{
             "error" => "bad_verification_code",
             "error_description" => "The code passed is incorrect or expired."
           }}

        :facebook ->
          {400, %{"error" => %{"message" => "Code was already used"}}}
      end

    sign_in(conn, FakeOAuthProvider.person(provider), serve: [token: answer])
  end

  defp return_with_github_http_error(conn) do
    sign_in(conn, FakeOAuthProvider.person(:github),
      serve: [token: {400, %{"error" => "bad_verification_code"}}]
    )
  end

  # ── Helpers ────────────────────────────────────────────────────────

  defp assert_refused(conn) do
    assert redirected_to(conn) == log_in_path()
    assert signed_in_user(conn) == nil
  end

  defp assert_failed(conn) do
    assert_refused(conn)
    # Which message is pinned in "changes with the seam".
    assert is_binary(flash(conn, :error))
    assert Repo.aggregate(OAuthProvider, :count) == 0
  end

  defp assert_keys_cleared(conn) do
    for key <- @session_keys, do: assert(get_session(conn, key) == nil, "#{key} left over")
  end

  # The browser's session is what it was.
  defp assert_kept(conn, token) do
    assert get_session(conn, :user_token) == token
    assert token in get_session(conn, :pk_session_accounts)
    assert_keys_cleared(conn)
  end

  # Uses up the sign-ups allowed to the browser's address.
  defp spend_registrations(conn) do
    ip = conn.remote_ip |> :inet.ntoa() |> to_string()

    capture_log(fn ->
      for n <- 1..20,
          do: RateLimiter.check_registration_rate_limit("spent#{n}@example.com", ip)
    end)
  end

  defp phoenix_kit_line(log, fragment) do
    line = log |> String.split("\n") |> Enum.find(&(&1 =~ fragment))
    assert line, "no log line with #{inspect(fragment)}"
    line
  end

  defp account(email) do
    {:ok, user} =
      Auth.register_user(
        %{email: email, password: @password},
        RateLimitIsolation.unique_ip()
      )

    {:ok, user} = Auth.admin_confirm_user(user)
    user
  end

  defp link(user, person) do
    %OAuthProvider{}
    |> OAuthProvider.changeset(%{
      user_uuid: user.uuid,
      provider: to_string(person.provider),
      provider_uid: to_string(person.uid),
      provider_email: person.email
    })
    |> Repo.insert!()
  end

  defp set_columns(user, columns),
    do: Repo.update_all(from(u in User, where: u.uuid == ^user.uuid), set: columns)

  # A person who may act for an organization, signed in.
  defp plain_browser do
    set("enable_organization_accounts", true)
    person = Orgs.person()
    organization = Orgs.organization()
    Orgs.manager(organization, person)
    {token, _row} = Orgs.session(person)

    conn =
      build_conn()
      |> browser()
      |> init_test_session(%{user_token: token, pk_session_accounts: [token]})

    %{conn: conn, person: Map.put(person, :organization_uuid, organization.uuid)}
  end

  defp acting_as_organization(conn, person) do
    assert {:ok, conn, _} = MultiSession.act_as_organization(conn, person.organization_uuid)
    conn
  end

  defp acting_browser do
    set("multi_session_enabled", true)
    %{conn: conn, person: person} = plain_browser()
    %{conn: acting_as_organization(conn, person)}
  end

  defp client_id(:google), do: "google-client-id"
  defp client_id(:github), do: "github-client-id"
  defp client_id(:facebook), do: "facebook-app-id"

  defp secret(provider), do: "#{provider_prefix(provider)}-secret-0123456789"
  defp provider_prefix(:facebook), do: "facebook-app"
  defp provider_prefix(provider), do: "#{provider}-client"

  defp secret_name(:facebook), do: "app_secret"
  defp secret_name(_), do: "client_secret"

  # GitHub's strategy sends an empty redirect_uri with the code.
  defp exchanged_redirect_uri(:github, _query), do: ""
  defp exchanged_redirect_uri(_provider, query), do: query["redirect_uri"]

  defp scope(:google), do: "email"
  defp scope(:github), do: "user:email"
  defp scope(:facebook), do: "email,public_profile"
end
