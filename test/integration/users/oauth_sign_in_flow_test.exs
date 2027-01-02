defmodule PhoenixKit.Integration.Users.OAuthSignInFlowTest do
  @moduledoc """
  What happens around the account rules of `/users/auth/:provider`: the round trip itself,
  the session keys, where the person lands, "add account", the refusals and the log. The real
  Ueberauth strategies run against a fake provider.

  "changes with the seam" pins what the provider handlers changed on purpose.
  """
  use PhoenixKitWeb.ConnCase, async: false

  @moduletag :capture_log

  import ExUnit.CaptureLog
  import PhoenixKit.DataCase, only: [capture_debug_log: 1, demote_seed_owner: 1]
  import PhoenixKit.Test.OAuthSignInHelpers

  alias PhoenixKit.ModuleRegistry
  alias PhoenixKit.SignInProvider.Github
  alias PhoenixKit.Test.FakeOAuthProvider
  alias PhoenixKit.Test.ManagedOrganizationFixtures, as: Orgs
  alias PhoenixKit.Test.RateLimitIsolation
  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Users.Auth.User
  alias PhoenixKit.Users.Auth.UserToken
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

  # A module that serves GitHub. A test may say what a phase does; otherwise it is the
  # flow of PhoenixKit's own handler.
  defmodule ModuleHandler do
    @moduledoc false
    @behaviour PhoenixKit.SignInProvider.Handler

    @impl true
    def request(conn, context), do: answer(:request, conn, context)
    @impl true
    def callback(conn, context), do: answer(:callback, conn, context)

    defp answer(phase, conn, context) do
      send(self(), {:module_handler, phase})

      case Process.get(phase) do
        nil -> apply(Github, phase, [conn, context])
        answer -> answer.(conn)
      end
    end
  end

  defmodule GithubModule do
    @moduledoc false
    def sign_in_providers do
      credential = fn name ->
        %{name: name, label: fn -> "#{name}" end, hint: fn -> "hint" end}
      end

      [
        %{
          id: :github,
          name: "Module GitHub",
          icon: &__MODULE__.nothing/1,
          handler: ModuleHandler,
          credentials: [credential.(:client_id), credential.(:client_secret)],
          setup: &__MODULE__.nothing/1
        }
      ]
    end

    def nothing(_assigns), do: nil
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

  # ── Changed on purpose ─────────────────────────────────────────────

  describe "changes with the seam" do
    for {name, key, value, message} <- [
          {"the site's switch", "oauth_enabled", "false",
           "OAuth authentication is currently disabled. " <>
             "Please contact your administrator to enable it."},
          {"the provider's switch", "oauth_google_enabled", "false",
           "OAuth provider 'google' is currently disabled."},
          {"the keys", "oauth_google_client_secret", "",
           "OAuth provider 'google' is not configured. Please contact your administrator."}
        ] do
      test "#{name} taken away while the person is at the provider signs nobody in", %{
        conn: conn
      } do
        person = FakeOAuthProvider.person(:google)

        {conn, _log} =
          with_log(fn ->
            sign_in(conn, person,
              params: %{"return_to" => "/somewhere", "add_account" => "0"},
              between: fn conn ->
                set(unquote(key), unquote(value))
                :ok = OAuthConfig.configure_providers()
                conn
              end
            )
          end)

        assert_refused(conn)
        assert flash(conn, :error) == unquote(message)
        assert_keys_cleared(conn)
        # Not even the code is exchanged.
        assert provider_requests() == []
        refute Auth.get_user_by_email(person.email)
      end
    end

    test "an unknown provider, in both phases", %{conn: conn} do
      for path <- [auth_path("twitter"), callback_path("twitter")] do
        {conn, _log} = with_log(fn -> get(conn, path, %{"code" => "x"}) end)

        assert_refused(conn)
        assert flash(conn, :error) == "Sign-in with this provider is not available."
        assert provider_requests() == []
      end
    end

    for provider <- @providers do
      test "#{provider}: a cancelled sign-in shows a general message", %{conn: conn} do
        {conn, log} = with_log(fn -> return_cancelled(conn, unquote(provider)) end)

        assert flash(conn, :error) == "Authentication failed. Please try again."
        assert log =~ "OAuth authentication failure via #{unquote(provider)}: cancelled"
      end

      test "#{provider}: a wrong state shows a general message", %{conn: conn} do
        {conn, log} = with_log(fn -> return_with_wrong_state(conn, unquote(provider)) end)

        assert flash(conn, :error) == "Authentication failed. Please try again."
        assert log =~ "OAuth authentication failure via #{unquote(provider)}: csrf_attack"
      end
    end

    test "a failed exchange with Google does not show what Google said", %{conn: conn} do
      {conn, _log} = with_log(fn -> return_with_refused_code(conn, :google) end)

      assert flash(conn, :error) == "Authentication failed. Please try again."
    end

    test "a failed exchange with GitHub does not show what GitHub said", %{conn: conn} do
      {conn, _log} = with_log(fn -> return_with_refused_code(conn, :github) end)

      assert flash(conn, :error) == "Authentication failed. Please try again."
    end

    test "an HTTP error from GitHub's token endpoint shows a general message", %{conn: conn} do
      {conn, _log} = with_log(fn -> return_with_github_http_error(conn) end)

      assert flash(conn, :error) == "Authentication failed. Please try again."
    end

    # The token endpoint's answer used to be on the page, headers and body.
    test "a failed exchange with Facebook shows and logs none of its answer", %{conn: conn} do
      log =
        capture_debug_log(fn ->
          send(self(), {:conn, return_with_refused_code(conn, :facebook)})
        end)

      assert_received {:conn, conn}
      assert flash(conn, :error) == "Authentication failed. Please try again."
      line = phoenix_kit_line(log, "OAuth authentication failure via facebook")

      for text <- ["Server responded", "content-type", "Code was already used"] do
        refute line =~ text
        refute Enum.any?(phoenix_kit_lines(log), &(&1 =~ text))
      end
    end

    test "a return to a browser acting for an organization is refused", %{} do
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

      tokens = Repo.aggregate(UserToken, :count)

      conn = come_back(returning, :google, %{"code" => "the-code", "state" => query["state"]})

      assert conn.status == 302
      assert redirected_to(conn) != log_in_path()

      assert flash(conn, :error) ==
               "Return to your own account before adding another account."

      for key <- ["user_token", "pk_session_accounts", "pk_organization_token"] do
        assert get_session(conn, key) == session[key], "#{key} changed"
      end

      assert Repo.aggregate(UserToken, :count) == tokens
      assert_keys_cleared(conn)
    end

    test "the log of a sign-in names the account, not the address", %{conn: conn} do
      person = FakeOAuthProvider.person(:google)

      log = capture_debug_log(fn -> send(self(), {:conn, sign_in(conn, person)}) end)

      assert_received {:conn, conn}
      line = phoenix_kit_line(log, "authenticated via OAuth")
      assert line =~ signed_in_user(conn).uuid
      assert line =~ "google"
      refute_address(log, person)
    end

    test "the log of a refused link names no address", %{conn: conn} do
      person = FakeOAuthProvider.person(:google, %{verified: false})
      account(person.email)

      {_, log} = with_log(fn -> sign_in(conn, person) end)

      assert phoenix_kit_line(log, "OAuth link refused") =~ "google"
      refute_address(log, person)
    end

    test "the log of a registration that failed names the fields, not the address", %{
      conn: conn
    } do
      spend_registrations(conn)
      person = FakeOAuthProvider.person(:google)

      {_, log} = with_log(fn -> sign_in(conn, person) end)

      assert phoenix_kit_line(log, "OAuth authentication failed") =~
               "via google: refused fields [:email]"

      refute_address(log, person)
    end

    test "the log of a refused registration names no address", %{conn: conn} do
      set("allow_registration", false)
      person = FakeOAuthProvider.person(:google)

      log = capture_debug_log(fn -> sign_in(conn, person) end)

      assert phoenix_kit_line(log, "OAuth registration refused") =~ "google"
      refute_address(log, person)
    end
  end

  # ── Refused: the same in both phases ───────────────────────────────

  describe "a refusal is the same answer in both phases" do
    @general_off "OAuth authentication is currently disabled. " <>
                   "Please contact your administrator to enable it."
    @unavailable "Sign-in with this provider is not available."

    for {why, name, setting, message} <- [
          {"the site's switch is off", "github", {"oauth_enabled", false}, @general_off},
          {"the provider is unknown", "twitter", nil, @unavailable},
          {"its switch is off", "github", {"oauth_github_enabled", false},
           "OAuth provider 'github' is currently disabled."},
          {"it has no keys", "github", {"oauth_github_client_secret", ""},
           "OAuth provider 'github' is not configured. Please contact your administrator."},
          {"it has no handler", "github", :no_handler, @unavailable}
        ] do
      test why, %{conn: conn} do
        case unquote(Macro.escape(setting)) do
          nil -> :ok
          :no_handler -> without_handler(Github)
          {key, value} -> set(key, value)
        end

        kept = %{
          oauth_return_to: "/somewhere",
          oauth_referral_code: "GOODCODE",
          oauth_add_account_intent: "add_account"
        }

        {answers, _log} =
          with_log(fn ->
            [
              get(conn, auth_path(unquote(name))),
              conn
              |> init_test_session(kept)
              |> get(callback_path(unquote(name)), %{"code" => "x", "state" => "y"})
            ]
          end)

        for answer <- answers do
          assert answer.status == 302
          assert_refused(answer)
          assert flash(answer, :error) == unquote(message)
        end

        # The return takes the attempt's keys away even when it is refused.
        assert_keys_cleared(List.last(answers))
        assert provider_requests() == []
        assert Repo.aggregate(OAuthProvider, :count) == 0
      end
    end
  end

  # ── Between the two phases ─────────────────────────────────────────

  describe "between the two phases" do
    test "an abandoned attempt leaves nothing to the next one", %{conn: conn} do
      set("multi_session_enabled", true)
      ModuleRegistry.register(StubReferrals)
      on_exit(fn -> ModuleRegistry.unregister(StubReferrals) end)
      default = conn |> sign_in(FakeOAuthProvider.person(:google)) |> redirected_to()
      refute_received {:use_code, _, _}

      FakeOAuthProvider.serve(FakeOAuthProvider.person(:google))

      {abandoned, _} =
        start(browser(build_conn()), :google, %{
          "return_to" => Routes.path("/dashboard/settings"),
          "referral_code" => "GOODCODE",
          "add_account" => "1"
        })

      # The same browser starts over, plainly.
      next = browser(build_conn()) |> init_test_session(get_session(abandoned))
      conn = sign_in(next, FakeOAuthProvider.person(:google))

      assert redirected_to(conn) == default
      assert flash(conn, :info) == "Successfully signed in with Google!"
      refute_received {:use_code, _, _}
    end

    test "begun with PhoenixKit's handler, finished with a module's", %{conn: conn} do
      person = FakeOAuthProvider.person(:github)
      return_to = Routes.path("/dashboard/settings")

      conn =
        sign_in(conn, person,
          params: %{"return_to" => return_to},
          between: fn conn ->
            register_github_module()
            conn
          end
        )

      assert signed_in_user(conn).email == person.email
      assert flash(conn, :info) == "Successfully signed in with Module GitHub!"
      assert redirected_to(conn) == return_to
      assert_received {:module_handler, :callback}
      refute_received {:module_handler, :request}
    end
  end

  # ── A module's handler and the controller ──────────────────────────

  describe "what a handler leaves to the controller" do
    setup do
      register_github_module()
    end

    @elsewhere "https://provider.example/authorize"

    test "a redirect that is prepared and not sent is sent", %{conn: conn} do
      prepared = [
        fn conn ->
          conn
          |> Plug.Conn.put_resp_header("location", @elsewhere)
          |> Plug.Conn.resp(302, "")
        end,
        fn conn ->
          conn
          |> Plug.Conn.put_resp_header("location", @elsewhere)
          |> Plug.Conn.put_status(302)
        end
      ]

      for answer <- prepared do
        Process.put(:request, answer)

        conn = get(conn, auth_path(:github), %{"return_to" => "/somewhere"})

        assert conn.state == :sent
        assert redirected_to(conn) == @elsewhere
        assert get_session(conn, :oauth_return_to) == "/somewhere"
      end
    end

    test "a request that leads nowhere is a failed sign-in, and keeps no keys", %{conn: conn} do
      for answer <- [
            &Plug.Conn.put_status(&1, 302),
            &Plug.Conn.resp(&1, 200, "a page of the module's own"),
            fn _conn -> raise "the-secret-in-the-message" end
          ] do
        Process.put(:request, answer)

        {conn, log} =
          with_log(fn -> get(conn, auth_path(:github), %{"return_to" => "/somewhere"}) end)

        assert_refused(conn)
        assert flash(conn, :error) == "Authentication failed. Please try again."
        assert_keys_cleared(conn)
        refute log =~ "the-secret-in-the-message"
      end
    end

    # Nothing of the account side runs for a return that failed.
    test "a failed return creates, links, mails and signs in nothing", %{conn: conn} do
      ModuleRegistry.register(StubReferrals)
      on_exit(fn -> ModuleRegistry.unregister(StubReferrals) end)
      set("multi_session_enabled", true)
      root = account("root_#{System.unique_integer([:positive])}@example.com")
      token = Auth.generate_user_session_token(root)

      conn =
        init_test_session(conn, %{
          user_token: token,
          pk_session_accounts: [token],
          oauth_referral_code: "GOODCODE",
          oauth_add_account_intent: "add_account"
        })

      counts = fn -> Enum.map([User, UserToken, OAuthProvider], &Repo.aggregate(&1, :count)) end
      before = counts.()
      mails()

      for answer <- [
            &{:error, &1, :cancelled},
            &{:error, &1, {:failed, "nope"}},
            # An identity on a halted conn is a failure too.
            &{:ok, Plug.Conn.halt(&1), identity()},
            fn _conn -> raise "the-secret-in-the-message" end
          ] do
        Process.put(:callback, answer)

        {conn, _log} =
          with_log(fn -> get(conn, callback_path(:github), %{"code" => "x"}) end)

        assert redirected_to(conn) == log_in_path()
        assert flash(conn, :error) == "Authentication failed. Please try again."
        assert flash(conn, :info) == nil
        assert_kept(conn, token)
        assert get_session(conn, :pk_session_accounts) == [token]
        assert counts.() == before
        assert mails() == []
        refute_received {:use_code, _, _}
      end
    end

    # A handler is asked not to send; one that did keeps its response, and signs nobody in.
    test "a response the handler sent itself is left as it is", %{conn: conn} do
      Process.put(:callback, fn conn ->
        {:ok, Plug.Conn.send_resp(conn, 418, "the module's own"), identity()}
      end)

      users = Repo.aggregate(User, :count)

      {conn, _log} = with_log(fn -> get(conn, callback_path(:github), %{"code" => "x"}) end)

      assert conn.status == 418
      assert conn.resp_body == "the module's own"
      assert Repo.aggregate(User, :count) == users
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

  defp register_github_module do
    :ok = ModuleRegistry.register(GithubModule)
    on_exit(fn -> ModuleRegistry.unregister(GithubModule) end)
  end

  # PhoenixKit's GitHub as it will be once its handler has left: a row of the table that
  # nothing answers for.
  defp without_handler(module) do
    {^module, code, file} = :code.get_object_code(module)
    {:ok, ^module, empty} = :compile.forms([{:attribute, 1, :module, module}])

    load = fn binary ->
      :code.purge(module)
      {:module, ^module} = :code.load_binary(module, file, binary)
    end

    load.(empty)
    on_exit(fn -> load.(code) end)
  end

  defp identity do
    %PhoenixKit.Users.OAuth.Identity{
      provider_uid: "4711",
      email: "from_the_module@example.com",
      email_verified: true,
      vouches_for_address: true
    }
  end

  # Registration itself logs the new account's address when it gives it a role, for a
  # password sign-up too; that line is not the sign-in's.
  defp refute_address(log, person) do
    lines = Enum.reject(phoenix_kit_lines(log), &(&1 =~ "assigned user role"))
    assert lines != []
    refute Enum.any?(lines, &(&1 =~ person.email))
  end

  defp phoenix_kit_lines(log) do
    log |> String.split("\n") |> Enum.filter(&(&1 =~ "PhoenixKit" or &1 =~ "OAuth"))
  end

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
