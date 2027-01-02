defmodule PhoenixKit.Test.OAuthSignInHelpers do
  @moduledoc """
  The two phases of a sign-in by provider, driven as a browser drives them, against
  `PhoenixKit.Test.FakeOAuthProvider`.

  Only what a browser and the database show is read back, so that the helpers hold for any
  implementation behind the routes. Use from an `async: false` test: the provider settings and the
  Ueberauth configuration are global.
  """

  import ExUnit.Assertions
  import Phoenix.ConnTest
  import Plug.Conn

  alias PhoenixKit.Settings
  alias PhoenixKit.Test.FakeOAuthProvider
  alias PhoenixKit.Test.RateLimitIsolation
  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Users.OAuthConfig
  alias PhoenixKit.Utils.Routes

  @endpoint PhoenixKitWeb.Endpoint

  @env_keys [
    Ueberauth,
    Ueberauth.Strategy.Google.OAuth,
    Ueberauth.Strategy.Github.OAuth,
    Ueberauth.Strategy.Facebook.OAuth
  ]

  @doc """
  All three providers on, with keys, and the fake in front of them. Everything global is put back
  when the test ends.
  """
  def setup_providers do
    previous = Map.new(@env_keys, &{&1, Application.fetch_env(:ueberauth, &1)})

    ExUnit.Callbacks.on_exit(fn ->
      Enum.each(previous, fn
        {key, {:ok, value}} -> Application.put_env(:ueberauth, key, value)
        {key, :error} -> Application.delete_env(:ueberauth, key)
      end)
    end)

    FakeOAuthProvider.install()

    for {key, value} <- [
          {"oauth_enabled", "true"},
          {"oauth_google_enabled", "true"},
          {"oauth_google_client_id", "google-client-id"},
          {"oauth_google_client_secret", "google-client-secret-0123456789"},
          {"oauth_github_enabled", "true"},
          {"oauth_github_client_id", "github-client-id"},
          {"oauth_github_client_secret", "github-client-secret-0123456789"},
          {"oauth_facebook_enabled", "true"},
          {"oauth_facebook_app_id", "facebook-app-id"},
          {"oauth_facebook_app_secret", "facebook-app-secret-0123456789"}
        ] do
      set(key, value)
    end

    :ok = OAuthConfig.configure_providers()
  end

  def set(key, value) do
    {:ok, _} = Settings.update_setting(key, to_string(value))
    :ok
  end

  @doc "A browser of its own: every account is registered under a per-address limit."
  def browser(conn), do: %{conn | remote_ip: RateLimitIsolation.unique_peer()}

  def auth_path(provider), do: Routes.path("/users/auth/#{provider}")
  def callback_path(provider), do: Routes.path("/users/auth/#{provider}/callback")
  def log_in_path, do: Routes.path("/users/log-in")

  @doc """
  The first phase. Returns the conn, which carries the state cookie, and the query the browser
  was sent to the provider with.
  """
  def start(conn, provider, params \\ %{}) do
    conn = get(conn, auth_path(provider), params)
    url = conn |> redirected_to(302) |> URI.parse()

    assert "#{url.scheme}://#{url.host}#{url.path}" == FakeOAuthProvider.authorize_url(provider)

    {conn, URI.decode_query(url.query)}
  end

  @doc "The browser returns from the provider with `params` in the address."
  def come_back(conn, provider, params), do: get(conn, callback_path(provider), params)

  @doc """
  A whole round trip of `person`. Options: `:params` of the first phase, `:between` (run while
  the person is at the provider, with the conn of the first phase), `:serve` (see
  `FakeOAuthProvider.serve/2`).
  """
  def sign_in(conn, person, opts \\ []) do
    FakeOAuthProvider.serve(person, Keyword.get(opts, :serve, []))
    {conn, query} = start(conn, person.provider, Keyword.get(opts, :params, %{}))
    conn = Keyword.get(opts, :between, & &1).(conn)
    come_back(conn, person.provider, %{"code" => "the-code", "state" => query["state"]})
  end

  @doc """
  Leaves `module`, one of PhoenixKit's handlers, with nothing in it until the test ends: a row
  of the providers' table that nothing answers for, as one is once its handler has left.
  """
  def without_handler(module) do
    {^module, code, file} = :code.get_object_code(module)
    {:ok, ^module, empty} = :compile.forms([{:attribute, 1, :module, module}])

    load = fn binary ->
      :code.purge(module)
      {:module, ^module} = :code.load_binary(module, file, binary)
    end

    load.(empty)
    ExUnit.Callbacks.on_exit(fn -> load.(code) end)
  end

  @doc "The account the browser is signed into, or `nil`."
  def signed_in_user(conn) do
    case get_session(conn, :user_token) do
      nil -> nil
      token -> Auth.get_user_by_session_token(token)
    end
  end

  def flash(conn, kind), do: Phoenix.Flash.get(conn.assigns.flash, kind)

  @doc "Every request the provider has received since the last call, oldest first."
  def provider_requests(acc \\ []) do
    receive do
      {:provider_request, env} -> provider_requests([env | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  @doc "Every mail sent since the last call, oldest first."
  def mails(acc \\ []) do
    receive do
      {:email, email} -> mails([email | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  @doc "`:confirmation` for each confirmation mail, the subject for any other."
  def mail_kinds do
    Enum.map(mails(), fn email ->
      if email.text_body =~ "/users/confirm/", do: :confirmation, else: email.subject
    end)
  end
end
