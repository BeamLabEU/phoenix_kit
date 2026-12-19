defmodule PhoenixKitWeb.Plugs.EnsureOAuthSchemeTest do
  # Reads and writes global application env.
  use ExUnit.Case, async: false

  alias PhoenixKitWeb.Plugs.EnsureOAuthScheme

  defmodule FakeEndpoint do
    def config(:otp_app), do: :ensure_oauth_scheme_test_app
  end

  @otp_app :ensure_oauth_scheme_test_app

  setup do
    previous = Application.fetch_env(:phoenix_kit, :oauth_base_url)
    previous_proxies = Application.fetch_env(:phoenix_kit, :trusted_proxies)
    Application.delete_env(:phoenix_kit, :oauth_base_url)
    Application.delete_env(:phoenix_kit, :trusted_proxies)

    on_exit(fn ->
      Application.delete_env(@otp_app, FakeEndpoint)
      restore(:oauth_base_url, previous)
      restore(:trusted_proxies, previous_proxies)
    end)
  end

  defp restore(key, {:ok, value}), do: Application.put_env(:phoenix_kit, key, value)
  defp restore(key, :error), do: Application.delete_env(:phoenix_kit, key)

  defp endpoint_url(url), do: Application.put_env(@otp_app, FakeEndpoint, url: url)

  defp run(url, headers \\ [], remote_ip \\ {203, 0, 113, 7}) do
    conn =
      url
      |> then(&Plug.Test.conn(:get, &1))
      |> Map.put(:remote_ip, remote_ip)
      |> Plug.Conn.put_private(:phoenix_endpoint, FakeEndpoint)

    r = conn |> with_headers(headers) |> EnsureOAuthScheme.call([])
    {r.scheme, r.host, r.port}
  end

  # Written straight into the list: in tests `put_req_header/3` refuses `host`,
  # which a real adapter does deliver as a request header.
  defp with_headers(conn, headers), do: %{conn | req_headers: headers ++ conn.req_headers}

  describe "no oauth_base_url (unset or empty), step 3" do
    test "a plain-http dev server on localhost stays http on its own port" do
      assert run("http://localhost:4000/users/auth/google") == {:http, "localhost", 4000}

      Application.put_env(:phoenix_kit, :oauth_base_url, "")
      assert run("http://localhost:4000/users/auth/google") == {:http, "localhost", 4000}
    end

    test "a dev endpoint that only names localhost stays http" do
      endpoint_url(host: "localhost")
      assert run("http://localhost:4000/x") == {:http, "localhost", 4000}
    end

    test "the endpoint url gives the scheme and the port, never the host" do
      endpoint_url(host: "example.com", scheme: "https", port: 443)
      assert run("http://internal.svc:4000/x") == {:https, "internal.svc", 443}
    end

    test "endpoint url with host only is https on 443 for a real host" do
      endpoint_url(host: "example.com")
      assert run("http://internal.svc:4000/x") == {:https, "internal.svc", 443}
    end

    test "endpoint url with port 443 and no scheme is https" do
      endpoint_url(host: "example.com", port: 443)
      assert run("http://internal.svc:4000/x") == {:https, "internal.svc", 443}
    end

    test "an explicit http scheme and port are honoured" do
      endpoint_url(host: "staging.example.com", scheme: "http", port: 8080)
      assert run("http://internal.svc:4000/x") == {:http, "internal.svc", 8080}
    end

    test "a leftover localhost endpoint host changes neither the scheme nor the host" do
      endpoint_url(host: "localhost")
      assert run("http://shop.example.com/x") == {:https, "shop.example.com", 443}
    end

    test "an endpoint host left at the generator's default does not become the callback host" do
      endpoint_url(host: "example.com", scheme: "https", port: 443)
      assert run("http://shop.test/x", [{"host", "shop.test"}]) == {:https, "shop.test", 443}
    end

    test "every loopback spelling keeps a plain-http dev request http" do
      for {url_host, host} <- [
            {"127.0.0.1", "127.0.0.1"},
            {"[::1]", "::1"},
            {"app.localhost", "app.localhost"},
            {"localhost", "localhost"}
          ] do
        assert {:http, ^host, 4000} = run("http://#{url_host}:4000/x"), host
      end
    end

    test "a look-alike of localhost is not loopback" do
      for host <- ["fakelocalhost", "localhost.example.com"] do
        assert {:https, ^host, 443} = run("http://#{host}:4000/x"), host
      end
    end

    test "https with an endpoint port of 8443 keeps that port" do
      endpoint_url(host: "example.com", scheme: "https", port: 8443)
      assert run("http://example.com:4000/x") == {:https, "example.com", 8443}
    end

    test "a loopback dev endpoint with port 4001 uses that port" do
      endpoint_url(host: "localhost", port: 4001)
      assert run("http://localhost:4000/x") == {:http, "localhost", 4001}
    end

    test "endpoint host localhost with port 443 is https" do
      endpoint_url(host: "localhost", port: 443)
      assert run("http://localhost:4000/x") == {:https, "localhost", 443}
    end

    test "a real host with endpoint port 4000 and no scheme is https on 4000" do
      endpoint_url(host: "example.com", port: 4000)
      assert run("http://example.com:4000/x") == {:https, "example.com", 4000}
    end

    test "no endpoint url on a non-loopback host keeps the https:443 default of existing installs" do
      assert run("http://shop.example.com:4000/x") == {:https, "shop.example.com", 443}
    end
  end

  describe "endpoint url port forms and a missing endpoint" do
    test "a numeric-string port 443 is https and the port stays an integer" do
      endpoint_url(host: "localhost", port: "443")
      assert run("http://localhost:4000/x") == {:https, "localhost", 443}
    end

    test "a numeric-string port is used as an integer" do
      endpoint_url(host: "example.com", port: "8443")
      assert run("http://example.com:4000/x") == {:https, "example.com", 8443}
    end

    test "a {:system, var} port is read from the environment" do
      System.put_env("ENSURE_OAUTH_SCHEME_TEST_PORT", "443")
      on_exit(fn -> System.delete_env("ENSURE_OAUTH_SCHEME_TEST_PORT") end)

      endpoint_url(host: "localhost", port: {:system, "ENSURE_OAUTH_SCHEME_TEST_PORT"})
      assert run("http://localhost:4000/x") == {:https, "localhost", 443}
    end

    test "an unreadable port is treated as unset" do
      endpoint_url(host: "localhost", port: "not-a-port")
      assert run("http://localhost:4000/x") == {:http, "localhost", 4000}
    end

    test "a conn that never went through an endpoint follows the same defaults" do
      call = fn url ->
        r = EnsureOAuthScheme.call(Plug.Test.conn(:get, url), [])
        {r.scheme, r.host, r.port}
      end

      assert call.("http://localhost:4000/x") == {:http, "localhost", 4000}
      assert call.("http://shop.example.com:4000/x") == {:https, "shop.example.com", 443}
    end
  end

  describe "the host of the request" do
    @proxy {10, 0, 0, 1}
    @stranger {203, 0, 113, 7}

    test "X-Forwarded-Host from a trusted proxy replaces a rewritten Host" do
      headers = [{"host", "localhost:4000"}, {"x-forwarded-host", "shop.example.com"}]

      assert run("http://localhost:4000/x", headers, @proxy) == {:https, "shop.example.com", 443}
    end

    test "X-Forwarded-Host from any other peer is ignored" do
      headers = [{"host", "shop.example.com"}, {"x-forwarded-host", "evil.example"}]

      assert run("http://shop.example.com/x", headers, @stranger) ==
               {:https, "shop.example.com", 443}
    end

    test "a listed proxy is believed and an unlisted private peer is not" do
      Application.put_env(:phoenix_kit, :trusted_proxies, ["203.0.113.0/24"])
      headers = [{"host", "internal.svc"}, {"x-forwarded-host", "shop.example.com"}]

      assert run("http://internal.svc/x", headers, @stranger) == {:https, "shop.example.com", 443}
      assert run("http://internal.svc/x", headers, @proxy) == {:https, "internal.svc", 443}
    end

    test "of several forwarded hosts the last one, the trusted proxy's own, counts" do
      headers = [{"x-forwarded-host", "evil.example, shop.example.com"}]

      assert run("http://internal.svc/x", headers, @proxy) == {:https, "shop.example.com", 443}
    end

    test "a port in the forwarded host is kept" do
      headers = [{"x-forwarded-host", "shop.example.com:8443"}, {"x-forwarded-proto", "https"}]

      assert run("http://internal.svc:4000/x", headers, @proxy) ==
               {:https, "shop.example.com", 8443}
    end

    test "a forwarded host that is not a plain host falls back to the Host header" do
      for bad <- ["evil.example/path", "user@evil.example", "a b", "", "evil.example:99999"] do
        headers = [{"host", "shop.example.com"}, {"x-forwarded-host", bad}]

        assert run("http://shop.example.com/x", headers, @proxy) ==
                 {:https, "shop.example.com", 443},
               bad
      end
    end

    test "a port in the Host header wins over the port worked out for the scheme" do
      endpoint_url(host: "example.com", scheme: "https", port: 443)

      assert run("http://example.com:8443/x", [{"host", "example.com:8443"}]) ==
               {:https, "example.com", 8443}

      assert run("http://localhost:4000/x", [{"host", "localhost:4000"}]) ==
               {:https, "localhost", 4000}
    end

    test "port 80 in the Host header is the proxy's upstream port, not the public one" do
      headers = [{"host", "shop.example.com:80"}, {"x-forwarded-proto", "https"}]

      assert run("http://shop.example.com/x", headers, @proxy) ==
               {:https, "shop.example.com", 443}
    end

    test "an IPv6 Host is read without its brackets" do
      assert run("http://[::1]:4000/x", [{"host", "[::1]:4000"}]) == {:http, "::1", 4000}
    end
  end

  describe "oauth_base_url" do
    test "an explicit oauth_base_url wins over the endpoint url" do
      Application.put_env(:phoenix_kit, :oauth_base_url, "https://auth.example.org")
      endpoint_url(host: "example.com", scheme: "https", port: 443)
      assert run("http://localhost:4000/x") == {:https, "auth.example.org", 443}
    end

    test "it decides the host and the port whatever the headers say" do
      Application.put_env(:phoenix_kit, :oauth_base_url, "https://auth.example.org:8443")

      headers = [
        {"host", "localhost:4000"},
        {"x-forwarded-host", "shop.example.com"},
        {"x-forwarded-proto", "http"}
      ]

      assert run("http://localhost:4000/x", headers, {10, 0, 0, 1}) ==
               {:https, "auth.example.org", 8443}
    end

    test "it overrides a trusted proxy that reports the wrong scheme" do
      # TLS ends at a CDN and the origin proxy forwards its own plain-http hop.
      Application.put_env(:phoenix_kit, :oauth_base_url, "https://shop.example.com")
      headers = [{"host", "shop.example.com"}, {"x-forwarded-proto", "http"}]

      assert run("http://shop.example.com/x", headers, {10, 0, 0, 1}) ==
               {:https, "shop.example.com", 443}
    end

    test "a value without a host keeps the request's host" do
      Application.put_env(:phoenix_kit, :oauth_base_url, "not a url")
      assert run("http://shop.example.com/x") == {:https, "shop.example.com", 443}
    end
  end

  describe "callback_url/2" do
    defp callback_url(url, headers \\ [], remote_ip \\ {203, 0, 113, 7}) do
      conn =
        url
        |> then(&Plug.Test.conn(:get, &1))
        |> Map.put(:remote_ip, remote_ip)

      conn
      |> with_headers(headers)
      |> EnsureOAuthScheme.call([])
      |> EnsureOAuthScheme.callback_url("/users/auth/google/callback")
    end

    test "leaves the default port of the scheme out" do
      assert callback_url("http://shop.example.com/x") ==
               "https://shop.example.com/users/auth/google/callback"
    end

    test "keeps a dev server's port" do
      assert callback_url("http://localhost:4000/x", [{"host", "localhost:4000"}]) ==
               "http://localhost:4000/users/auth/google/callback"
    end

    test "puts an IPv6 host back in brackets" do
      assert callback_url("http://[::1]:4000/x", [{"host", "[::1]:4000"}]) ==
               "http://[::1]:4000/users/auth/google/callback"
    end

    test "behind a proxy that rewrites Host, names the public host" do
      headers = [
        {"host", "localhost:4000"},
        {"x-forwarded-host", "shop.example.com"},
        {"x-forwarded-proto", "https"}
      ]

      assert callback_url("http://localhost:4000/x", headers, {127, 0, 0, 1}) ==
               "https://shop.example.com/users/auth/google/callback"
    end
  end

  describe "the scheme from a proxy" do
    test "X-Forwarded-Proto from a trusted proxy applies as before" do
      Application.put_env(:phoenix_kit, :trusted_proxies, ["203.0.113.0/24"])
      endpoint_url(host: "localhost")

      assert run("http://localhost:4000/x", [{"x-forwarded-proto", "https"}]) ==
               {:https, "localhost", 443}
    end

    test "X-Forwarded-Proto from an untrusted peer is ignored" do
      Application.put_env(:phoenix_kit, :trusted_proxies, ["198.51.100.0/24"])
      endpoint_url(host: "localhost")

      assert run("http://localhost:4000/x", [{"x-forwarded-proto", "https"}]) ==
               {:http, "localhost", 4000}
    end
  end
end
