defmodule PhoenixKit.Integration.Users.SignInProviderHandlersTest do
  @moduledoc """
  PhoenixKit's own three `PhoenixKit.SignInProvider.Handler`s against the real Ueberauth
  strategies, and a handler written from the behaviour's documentation, as a module would.
  """
  # async: false - provider settings and the Ueberauth configuration are global.
  use PhoenixKitWeb.ConnCase, async: false

  @moduletag :capture_log

  import PhoenixKit.Test.OAuthSignInHelpers,
    only: [setup_providers: 0, set: 2, auth_path: 1, callback_path: 1]

  alias PhoenixKit.SignInProvider
  alias PhoenixKit.SignInProvider.Context
  alias PhoenixKit.Test.FakeOAuthProvider
  alias PhoenixKit.Users.OAuth.Identity
  alias PhoenixKit.Users.OAuthConfig
  alias PhoenixKitWeb.Plugs.EnsureOAuthScheme
  alias Plug.Conn.Query, as: AddressQuery

  @providers [:google, :github, :facebook]
  @oauth_modules %{
    google: Ueberauth.Strategy.Google.OAuth,
    github: Ueberauth.Strategy.Github.OAuth,
    facebook: Ueberauth.Strategy.Facebook.OAuth
  }

  @client_ids %{
    google: "google-client-id",
    github: "github-client-id",
    facebook: "facebook-app-id"
  }
  @scopes %{google: "email", github: "user:email", facebook: "email,public_profile"}

  setup do
    setup_providers()
    :ok
  end

  defp provider(id), do: SignInProvider.core()[id]

  # A conn as the controller has it when it calls a handler.
  defp arrive(path, previous \\ nil) do
    conn = build_conn(:get, path)
    conn = if previous, do: Plug.Test.recycle_cookies(conn, previous), else: conn

    %{conn | secret_key_base: PhoenixKitWeb.Endpoint.config(:secret_key_base)}
    |> Plug.Conn.put_private(:phoenix_endpoint, PhoenixKitWeb.Endpoint)
    |> EnsureOAuthScheme.call([])
    |> Plug.Conn.fetch_query_params()
  end

  defp request(id, provider \\ nil) do
    provider = provider || provider(id)
    conn = arrive(auth_path(id))
    context = Context.new(conn, provider)
    assert {:ok, sent} = SignInProvider.request(provider, conn, context)
    {sent, URI.decode_query(URI.parse(redirected_to(sent)).query)}
  end

  # The whole way: the redirect, then the return with `params` added to a good `state`.
  defp come_back(id, params \\ %{}, provider \\ nil) do
    provider = provider || provider(id)
    {sent, query} = request(id, provider)
    params = Map.merge(%{"code" => "the-code", "state" => query["state"]}, params)
    params = Map.reject(params, fn {_key, value} -> is_nil(value) end)

    conn = arrive(callback_path(id) <> "?" <> AddressQuery.encode(params), sent)
    SignInProvider.callback(provider, conn, Context.new(conn, provider))
  end

  defp served(id, overrides \\ %{}, answers \\ []) do
    person = FakeOAuthProvider.person(id, overrides)
    FakeOAuthProvider.serve(person, answers)
    person
  end

  describe "the context" do
    test "is built from the address of the request and the stored keys" do
      conn = arrive(auth_path(:facebook))

      assert %Context{
               provider: "facebook",
               credentials: %{
                 app_id: "facebook-app-id",
                 app_secret: "facebook-app-secret-0123456789"
               }
             } = context = Context.new(conn, provider(:facebook))

      assert context.request_path == auth_path(:facebook)
      assert context.callback_path == callback_path(:facebook)
      assert context.callback_url == "https://www.example.com" <> callback_path(:facebook)

      set("oauth_facebook_app_id", "another-app")

      assert Context.new(conn, provider(:facebook)).credentials.app_id == "another-app"
    end

    # The page's cached values can lag; a sign-in takes what the database holds.
    test "takes the keys past the settings cache" do
      start_supervised!({PhoenixKit.Cache.Registry, []})
      start_supervised!({PhoenixKit.Cache, name: :settings})
      conn = arrive(auth_path(:github))
      assert PhoenixKit.Settings.get_oauth_credentials(:github).client_id == "github-client-id"

      Repo.update_all(
        from(s in PhoenixKit.Settings.Setting, where: s.key == "oauth_github_client_id"),
        set: [value: "changed-behind-the-cache"]
      )

      assert PhoenixKit.Settings.get_oauth_credentials(:github).client_id == "github-client-id"

      assert Context.new(conn, provider(:github)).credentials.client_id ==
               "changed-behind-the-cache"
    end

    test "has the router's mount point in the full address only" do
      conn = %{arrive(auth_path(:github)) | script_name: ["mounted"]}
      context = Context.new(conn, provider(:github))

      assert context.callback_path == callback_path(:github)

      assert context.callback_url ==
               "https://www.example.com/mounted" <> callback_path(:github)
    end
  end

  for id <- @providers do
    describe "#{id}" do
      @id id

      test "sends the browser to the provider with the site's address, scope and state" do
        {sent, query} = request(@id)
        url = URI.parse(redirected_to(sent))

        assert "#{url.scheme}://#{url.host}#{url.path}" ==
                 FakeOAuthProvider.authorize_url(@id)

        assert query["client_id"] == @client_ids[@id]
        assert query["redirect_uri"] == "https://www.example.com" <> callback_path(@id)
        assert query["scope"] == @scopes[@id]
        assert query["response_type"] == "code"
        assert query["state"]

        name = "ueberauth.state_param.#{@id}"
        assert [{^name, cookie}] = Map.to_list(sent.resp_cookies)
        assert cookie.path == auth_path(@id)
        assert cookie.same_site == "Lax"
        assert cookie.secure
      end

      test "sends the return address PhoenixKit resolved, not the one of the Host header" do
        previous = Application.fetch_env(:phoenix_kit, :oauth_base_url)
        Application.put_env(:phoenix_kit, :oauth_base_url, "https://public.example")

        on_exit(fn ->
          case previous do
            {:ok, value} -> Application.put_env(:phoenix_kit, :oauth_base_url, value)
            :error -> Application.delete_env(:phoenix_kit, :oauth_base_url)
          end
        end)

        # What a proxy that rewrites `Host` sends; Ueberauth on its own would believe it.
        conn = arrive(auth_path(@id))
        conn = %{conn | req_headers: [{"host", "upstream.internal"} | conn.req_headers]}
        provider = provider(@id)

        assert {:ok, sent} =
                 SignInProvider.request(provider, conn, Context.new(conn, provider))

        query = URI.decode_query(URI.parse(redirected_to(sent)).query)
        assert query["redirect_uri"] == "https://public.example" <> callback_path(@id)
      end

      test "a state that does not match, whatever else the address says" do
        served(@id)

        for params <- [%{}, %{"error" => "access_denied"}] do
          assert {:error, _, {:failed, "csrf_attack"}} =
                   come_back(@id, Map.put(params, "state", "somebody-else's"))
        end

        refute_received {:provider_request, _}
      end

      test "the person said no" do
        served(@id)

        assert {:error, _, :cancelled} =
                 come_back(@id, %{"error" => "access_denied", "code" => nil})
      end

      test "the provider names another reason" do
        served(@id)

        assert {:error, _, {:failed, "redirect_uri_mismatch"}} =
                 come_back(@id, %{"error" => "redirect_uri_mismatch", "code" => nil})
      end

      test "no code and no reason, or a reason that is no string" do
        served(@id)

        for error <- [nil, ["x"], %{"a" => "b"}] do
          assert {:error, _, {:failed, "missing_code"}} =
                   come_back(@id, %{"error" => error, "code" => nil})
        end
      end

      test "a refused code does not sign in, and no token is in the answer" do
        served(@id, %{}, token: {400, %{"error" => "invalid_grant", "leak" => "the-token"}})

        assert {:error, conn, {:failed, code}} = come_back(@id)

        assert code =~ ~r/\A[A-Za-z0-9_.-]+\z/
        refute code =~ "the-token"
        assert conn.state != :sent
      end

      # The handler is asked directly: PhoenixKit's guard would make `unknown` of anything.
      test "a token answer with neither a token nor an error still gives a code" do
        served(@id, %{}, token: {200, %{}})
        {sent, query} = request(@id)
        conn = arrive(callback_path(@id) <> "?code=the-code&state=" <> query["state"], sent)
        handler = provider(@id).handler

        assert {:error, _, {:failed, code}} =
                 handler.callback(conn, Context.new(conn, provider(@id)))

        assert is_binary(code)
      end

      test "the keys are in the strategy's configuration beside what was there" do
        key = @oauth_modules[@id]
        Application.put_env(:ueberauth, key, some_setting: :of_the_site, client_id: "stale")

        {conn, query} = request(@id)

        assert query["client_id"] =~ "#{@id}-"
        assert Application.get_env(:ueberauth, key)[:some_setting] == :of_the_site
        assert Application.get_env(:ueberauth, key)[:client_id] == query["client_id"]
        refute inspect(conn.private, limit: :infinity) =~ "secret-0123456789"
      end

      test "the return configures the strategy anew" do
        served(@id)
        key = @oauth_modules[@id]
        {sent, query} = request(@id)
        Application.put_env(:ueberauth, key, some_setting: :of_the_site)

        conn =
          arrive(callback_path(@id) <> "?code=the-code&state=" <> query["state"], sent)

        assert {:ok, _, %Identity{}} =
                 SignInProvider.callback(provider(@id), conn, Context.new(conn, provider(@id)))

        assert Application.get_env(:ueberauth, key)[:some_setting] == :of_the_site
        assert Application.get_env(:ueberauth, key)[:client_secret] =~ "secret-0123456789"
      end

      test "the loader keeps what else is there, and a changed key wins" do
        key = @oauth_modules[@id]
        Application.put_env(:ueberauth, key, some_setting: :of_the_site, client_id: "stale")

        :ok = OAuthConfig.configure_providers()

        assert Application.get_env(:ueberauth, key)[:some_setting] == :of_the_site
        assert Application.get_env(:ueberauth, key)[:client_id] =~ "#{@id}-"
      end

      test "a configuration that is no keyword list is replaced" do
        for broken <- [%{client_id: "x"}, "x", [1]] do
          Application.put_env(:ueberauth, @oauth_modules[@id], broken)

          assert {_, %{"client_id" => client_id}} = request(@id)
          assert client_id =~ "#{@id}-"
        end
      end
    end
  end

  describe "the identity" do
    test "Google" do
      person = served(:google)

      assert {:ok, _, %Identity{} = identity} = come_back(:google)

      assert identity.provider_uid == person.uid
      assert identity.email == person.email
      assert identity.first_name == "Ada"
      assert identity.last_name == "Lovelace"
      assert identity.image == person.picture
      assert identity.access_token == person.access_token
      assert identity.refresh_token == person.refresh_token
      assert %DateTime{} = identity.token_expires_at
      assert identity.raw.user["email_verified"] == true
      assert {identity.email_verified, identity.vouches_for_address} == {true, true}
      assert Identity.validate(identity) == :ok
    end

    test "GitHub: the numeric id as a string, and the verified address" do
      person = served(:github)

      assert {:ok, _, identity} = come_back(:github)

      assert identity.provider_uid == to_string(person.uid)
      assert identity.email == person.email
      assert identity.access_token == person.access_token
      assert {identity.email_verified, identity.vouches_for_address} == {true, true}
      assert Identity.validate(identity) == :ok
    end

    test "Facebook vouches for no address" do
      person = served(:facebook)

      assert {:ok, _, identity} = come_back(:facebook)

      assert identity.provider_uid == person.uid
      assert identity.email == person.email
      assert {identity.email_verified, identity.vouches_for_address} == {true, false}
      assert Identity.validate(identity) == :ok
    end

    test "an address the provider has not verified" do
      # GitHub's strategy reports none at all, Google's only with the option.
      for {id, reported?} <- [google: true, github: false, facebook: true] do
        person = served(id, %{verified: false})

        assert {:ok, _, identity} = come_back(id)

        assert identity.email == if(reported?, do: person.email)
        assert {identity.email_verified, identity.vouches_for_address} == {false, false}
      end
    end
  end

  # ── A handler as the documentation tells a module to write it ──────

  defmodule FromTheDocs do
    @behaviour PhoenixKit.SignInProvider.Handler

    alias PhoenixKit.Users.OAuth.Identity

    @impl true
    def request(conn, context) do
      put_keys(context)

      Ueberauth.run_request(
        conn,
        context.provider,
        {Ueberauth.Strategy.Github, options(context)}
      )
    end

    @impl true
    def callback(conn, context) do
      put_keys(context)

      conn =
        Ueberauth.run_callback(
          conn,
          context.provider,
          {Ueberauth.Strategy.Github, options(context)}
        )

      case conn.assigns do
        %{ueberauth_failure: failure} -> {:error, forget(conn), reason(conn, failure)}
        %{ueberauth_auth: auth} -> {:ok, forget(conn), identity(auth)}
      end
    end

    # The strategy's answer holds the access token and the address.
    defp forget(conn),
      do: %{conn | assigns: Map.drop(conn.assigns, [:ueberauth_auth, :ueberauth_failure])}

    defp options(context) do
      [
        default_scope: "user:email",
        request_path: context.request_path,
        callback_path: context.callback_path,
        callback_url: context.callback_url
      ]
    end

    defp put_keys(%{credentials: %{client_id: id, client_secret: secret}}) do
      current = Application.get_env(:ueberauth, Ueberauth.Strategy.Github.OAuth, [])
      current = if Keyword.keyword?(current), do: current, else: []

      Application.put_env(
        :ueberauth,
        Ueberauth.Strategy.Github.OAuth,
        Keyword.merge(current, client_id: id, client_secret: secret)
      )
    end

    defp reason(conn, %{errors: [first | _] = errors}) do
      error = conn.params["error"]

      cond do
        Enum.any?(errors, &(&1.message_key == "csrf_attack")) -> {:failed, "csrf_attack"}
        error == "access_denied" -> :cancelled
        is_binary(error) -> {:failed, error}
        is_binary(first.message_key) -> {:failed, first.message_key}
        true -> {:failed, "unknown"}
      end
    end

    # GitHub's rules; see "The identity" below.
    defp identity(auth) do
      verified? = verified_address?(auth)

      %Identity{
        # GitHub's id is a number, and stored links hold it as a string.
        provider_uid: to_string(auth.uid),
        email: auth.info.email,
        first_name: auth.info.first_name,
        last_name: auth.info.last_name,
        image: auth.info.image,
        access_token: auth.credentials.token,
        refresh_token: auth.credentials.refresh_token,
        token_expires_at:
          auth.credentials.expires_at && DateTime.from_unix!(auth.credentials.expires_at),
        # The strategy's `raw_info` as it is; PhoenixKit makes a map of the token in it.
        raw: auth.extra.raw_info,
        email_verified: verified?,
        vouches_for_address: verified?
      }
    end

    # The answer of `/user/emails` is in the raw user. Addresses are compared without case and
    # surrounding spaces.
    defp verified_address?(auth) do
      address = normalize(auth.info.email)
      listed = List.wrap(auth.extra.raw_info.user["emails"])

      is_binary(address) and
        Enum.any?(listed, fn entry ->
          is_map(entry) and normalize(entry["email"]) == address and
            entry["verified"] in [true, "true"]
        end)
    end

    defp normalize(email) when is_binary(email), do: email |> String.trim() |> String.downcase()
    defp normalize(_email), do: nil
  end

  defp from_the_docs do
    component = fn _assigns -> nil end
    field = &%{name: &1, label: fn -> "l" end, hint: fn -> "h" end}

    {:ok, mine} =
      SignInProvider.new(%{
        id: :github,
        name: "GitHub",
        icon: component,
        handler: FromTheDocs,
        credentials: [field.(:client_id), field.(:client_secret)],
        setup: component
      })

    mine
  end

  # The conn a handler gives back is PhoenixKit's to log, render and crash with.
  defp refute_secrets(conn, person) do
    text = inspect(conn, limit: :infinity, printable_limit: :infinity)

    for secret <- [person.access_token, person.refresh_token, person.email] do
      refute text =~ secret
    end
  end

  describe "the returned conn" do
    for {name, id} <- [
          {"google", :google},
          {"github", :github},
          {"facebook", :facebook},
          {"a handler written from the documentation", :docs}
        ] do
      test "#{name}: holds no token and no address after a success" do
        {id, handler} = handler_for(unquote(id))
        person = served(id)

        assert {:ok, conn, identity} = come_back(id, %{}, handler)
        assert identity.access_token == person.access_token
        assert identity.email == person.email
        refute_secrets(conn, person)
      end

      test "#{name}: holds no token and no address after a failure" do
        {id, handler} = handler_for(unquote(id))
        person = served(id)
        said = "#{person.access_token} of #{person.email}"

        # Both words a provider says end up in the strategy's failure.
        status = if id == :github, do: 200, else: 400

        FakeOAuthProvider.serve(person,
          token: {status, %{"error" => "invalid_grant", "error_description" => said}}
        )

        assert {:error, conn, {:failed, _code}} = come_back(id, %{}, handler)
        refute_secrets(conn, person)
      end
    end

    defp handler_for(:docs), do: {:github, from_the_docs()}
    defp handler_for(id), do: {id, provider(id)}
  end

  test "the documentation's handler takes a configuration and a list as PhoenixKit's does" do
    mine = from_the_docs()
    entry = Ueberauth.Strategy.Github.OAuth
    previous = Application.fetch_env(:ueberauth, entry)

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:ueberauth, entry, value)
        :error -> Application.delete_env(:ueberauth, entry)
      end
    end)

    # An address list with entries that are no maps.
    person = served(:github)

    FakeOAuthProvider.serve(person,
      emails: {200, ["junk", 7, nil | FakeOAuthProvider.emails(person)]}
    )

    assert {:ok, _, identity} = come_back(:github, %{}, mine)
    assert {:ok, _, ^identity} = come_back(:github)
    assert identity.email_verified

    # A configuration entry that is no keyword list is replaced, not merged into.
    for handler <- [mine, provider(:github)] do
      Application.put_env(:ueberauth, entry, %{client_id: "left-over"})
      {_, query} = request(:github, handler)
      assert query["client_id"] == "github-client-id"
    end
  end

  test "a module's handler, written from the documentation" do
    mine = from_the_docs()

    # One person, both handlers: a module's copy must say what PhoenixKit's says, or stored
    # links and the address rules would change with it.
    for overrides <- [%{}, %{verified: false}] do
      person = served(:github, overrides)

      assert {:ok, _, identity} = come_back(:github, %{}, mine)
      assert {:ok, _, ^identity} = come_back(:github)
      assert identity.provider_uid == to_string(person.uid)
      assert identity.email_verified == person.verified
    end

    assert {:error, _, :cancelled} =
             come_back(:github, %{"error" => "access_denied", "code" => nil}, mine)
  end
end
