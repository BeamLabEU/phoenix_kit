defmodule PhoenixKit.Integration.Users.OAuthCallbackUrlTest do
  @moduledoc """
  What the OAuth controller sends the provider when a sign-in starts.

  The `redirect_uri` is the callback URL PhoenixKit works out
  (`PhoenixKitWeb.Plugs.EnsureOAuthScheme`), handed to Ueberauth as the
  `:callback_url` option. Ueberauth 0.12 builds its own from the raw `Host`
  header and no longer reads `X-Forwarded-Host`, so behind a proxy that
  rewrites `Host` its URL names the upstream.

  The options PhoenixKit runs a provider with must also reach the dynamic
  `Ueberauth.run_request/4` call, which never reads the provider table in
  `config :ueberauth, Ueberauth`: GitHub's `user:email` scope did not.
  """
  # Writes the global Ueberauth application env.
  use PhoenixKitWeb.ConnCase, async: false

  alias PhoenixKit.Settings
  alias PhoenixKit.Users.OAuthConfig
  alias PhoenixKit.Utils.Routes

  @env_keys [
    Ueberauth,
    Ueberauth.Strategy.Google.OAuth,
    Ueberauth.Strategy.Github.OAuth,
    Ueberauth.Strategy.Facebook.OAuth
  ]

  setup do
    previous = Map.new(@env_keys, &{&1, Application.fetch_env(:ueberauth, &1)})
    previous_base_url = Application.fetch_env(:phoenix_kit, :oauth_base_url)
    Application.delete_env(:phoenix_kit, :oauth_base_url)

    on_exit(fn ->
      Enum.each(previous, fn
        {key, {:ok, value}} -> Application.put_env(:ueberauth, key, value)
        {key, :error} -> Application.delete_env(:ueberauth, key)
      end)

      case previous_base_url do
        {:ok, value} -> Application.put_env(:phoenix_kit, :oauth_base_url, value)
        :error -> Application.delete_env(:phoenix_kit, :oauth_base_url)
      end
    end)

    for {key, value} <- [
          {"oauth_enabled", "true"},
          {"oauth_google_enabled", "true"},
          {"oauth_google_client_id", "google-client-id"},
          {"oauth_google_client_secret", "google-client-secret-0123456789"},
          {"oauth_github_enabled", "true"},
          {"oauth_github_client_id", "github-client-id"},
          {"oauth_github_client_secret", "github-client-secret-0123456789"}
        ] do
      {:ok, _} = Settings.update_setting(key, value)
    end

    OAuthConfig.configure_providers()
    :ok
  end

  # The provider's authorize URL the browser is sent to, as a query map.
  defp authorize_params(conn, provider) do
    conn
    |> get(Routes.path("/users/auth/#{provider}"))
    |> redirected_to(302)
    |> URI.parse()
    |> Map.fetch!(:query)
    |> URI.decode_query()
  end

  defp with_headers(conn, headers), do: %{conn | req_headers: headers ++ conn.req_headers}

  defp callback_path(provider), do: Routes.path("/users/auth/#{provider}/callback")

  describe "redirect_uri" do
    test "names the forwarded host of a trusted proxy, not the rewritten Host", %{conn: conn} do
      params =
        %{conn | remote_ip: {10, 0, 0, 1}}
        |> with_headers([
          {"host", "localhost:4000"},
          {"x-forwarded-host", "shop.example.com"},
          {"x-forwarded-proto", "https"}
        ])
        |> authorize_params("google")

      assert params["redirect_uri"] == "https://shop.example.com" <> callback_path("google")
    end

    test "ignores a forwarded host from a peer that is no trusted proxy", %{conn: conn} do
      params =
        %{conn | remote_ip: {203, 0, 113, 7}, host: "shop.example.com"}
        |> with_headers([{"host", "shop.example.com"}, {"x-forwarded-host", "evil.example"}])
        |> authorize_params("google")

      assert params["redirect_uri"] == "https://shop.example.com" <> callback_path("google")
    end

    test "is on oauth_base_url when that is set, whatever the request says", %{conn: conn} do
      Application.put_env(:phoenix_kit, :oauth_base_url, "https://auth.example.org")

      params =
        %{conn | remote_ip: {10, 0, 0, 1}}
        |> with_headers([{"host", "localhost:4000"}, {"x-forwarded-host", "shop.example.com"}])
        |> authorize_params("github")

      assert params["redirect_uri"] == "https://auth.example.org" <> callback_path("github")
    end

    test "keeps a dev server on http and its own port", %{conn: conn} do
      params =
        %{conn | host: "localhost", port: 4000}
        |> with_headers([{"host", "localhost:4000"}])
        |> authorize_params("google")

      assert params["redirect_uri"] == "http://localhost:4000" <> callback_path("google")
    end
  end

  describe "strategy options" do
    test "GitHub is asked for the user:email scope", %{conn: conn} do
      assert authorize_params(conn, "github")["scope"] == "user:email"
    end

    test "a scope in the sign-in link does not widen what is asked for", %{conn: conn} do
      params =
        conn
        |> get(Routes.path("/users/auth/github"), %{"scope" => "repo,delete_repo"})
        |> redirected_to(302)
        |> URI.parse()
        |> Map.fetch!(:query)
        |> URI.decode_query()

      assert params["scope"] == "user:email"
    end
  end
end
