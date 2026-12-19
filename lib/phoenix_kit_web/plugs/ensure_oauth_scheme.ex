defmodule PhoenixKitWeb.Plugs.EnsureOAuthScheme do
  @moduledoc """
  Works out the public origin (scheme, host, port) of an OAuth request, so that
  the callback URL sent to the provider as `redirect_uri` is the address the
  browser really used, also behind a reverse proxy.

  The plug writes the origin into `conn.scheme`, `conn.host` and `conn.port`;
  `callback_url/2` builds the callback URL from them. The OAuth controller
  hands that URL to Ueberauth as the `:callback_url` provider option, so
  Ueberauth does not read the request headers itself. That matters because
  Ueberauth 0.12 no longer reads `X-Forwarded-Host` (0.11 read it from any
  client), and both versions prefer the raw `Host` header to `conn.host`.

  ## An explicit `oauth_base_url` decides everything

      config :phoenix_kit, oauth_base_url: "https://example.com"

  Scheme, host and port all come from it and no header is consulted. Use it
  when the proxy rewrites `Host` and sends no usable `X-Forwarded-Host`, or
  when the callback must always be on one host. An empty string counts as
  unset. Sign-in has to start on that host too: the state cookie is set for
  the host the browser is on.

  ## Otherwise the origin follows the request

  Host (and an explicit port):

  1. `X-Forwarded-Host` from a trusted proxy
     (`PhoenixKit.Utils.IpAddress.trusted_proxy?/1`, which follows
     `config :phoenix_kit, :trusted_proxies`). When the header lists several
     hosts the last one counts, the one the trusted proxy added. From any
     other peer the header is ignored.
  2. The `Host` header.
  3. `conn.host`.

  A value that is not a plain `host[:port]` is skipped. The host the endpoint
  `url:` names is never used as the callback host: a leftover
  `url: [host: "localhost"]` or an unset `PHX_HOST` must not send the provider
  somewhere else than the site the visitor is on.

  Scheme and port:

  1. `X-Forwarded-Proto` from a trusted proxy: `https` means `https` on 443.
  2. The endpoint's `url: [scheme:, port:]`, filled in where it says nothing:
     * scheme: the endpoint's `:scheme` if given, else `https` when its `:port`
       is 443, else the request's own scheme when BOTH the endpoint's host and
       the request's host are loopback (a local dev server stays `http`), else
       `https`. Providers accept an `http` redirect URI only for localhost, so
       `https` is the safe default for any other host.
     * port: the endpoint's `:port`; else 443 when the scheme is `https`, else
       the request's port.

  A port written in the request's own host (`Host: example.com:8443`) wins
  over the port worked out this way, as it always did; port 80 there means
  "the default port of the scheme".

  A deployment that serves plain `http` on a non-loopback host, or terminates
  TLS on a port other than 443 behind a proxy that is not trusted, must say so
  with `url: [scheme: ..., port: ...]` or `:oauth_base_url`.

  ## Usage

  Automatically included in the OAuth controller. No manual setup required.
  """

  import Plug.Conn

  alias PhoenixKit.Utils.IpAddress

  def init(opts), do: opts

  def call(conn, _opts) do
    {scheme, host, port} = origin(conn)
    %{conn | scheme: scheme, host: host, port: port}
  end

  @doc """
  The absolute URL of `path` on the origin this plug resolved, for a `conn`
  that went through it. `path` is the full request path of the callback
  (script name and URL prefix included).

      iex> conn = %Plug.Conn{scheme: :https, host: "example.com", port: 443}
      iex> PhoenixKitWeb.Plugs.EnsureOAuthScheme.callback_url(conn, "/users/auth/google/callback")
      "https://example.com/users/auth/google/callback"
  """
  @spec callback_url(Plug.Conn.t(), String.t()) :: String.t()
  def callback_url(%Plug.Conn{} = conn, path) when is_binary(path) do
    scheme = to_string(conn.scheme)
    port = if conn.port == URI.default_port(scheme), do: "", else: ":#{conn.port}"

    "#{scheme}://#{url_host(conn.host)}#{port}#{path}"
  end

  # An IPv6 address goes back into the brackets `request_authority/1` took off.
  defp url_host(host), do: if(String.contains?(host, ":"), do: "[#{host}]", else: host)

  defp origin(conn) do
    {host, explicit_port} = request_authority(conn)

    case non_empty(PhoenixKit.Config.get_string(:oauth_base_url, "")) do
      nil ->
        {scheme, port} = scheme_and_port(conn, host)
        {scheme, host, explicit_port(explicit_port) || port}

      base_url ->
        uri = URI.parse(base_url)
        {parse_scheme(uri.scheme), uri.host || host, uri.port || default_port(uri.scheme)}
    end
  end

  # The host the browser asked for, with the port only when the request names
  # one. A forwarded host is the proxy's word for it and is believed from a
  # trusted proxy alone.
  defp request_authority(conn) do
    [forwarded_host(conn), List.first(get_req_header(conn, "host"))]
    |> Enum.find_value({conn.host, nil}, &parse_authority/1)
  end

  defp forwarded_host(conn) do
    with [_ | _] = values <- get_req_header(conn, "x-forwarded-host"),
         true <- IpAddress.trusted_proxy?(conn.remote_ip) do
      values |> Enum.flat_map(&String.split(&1, ",")) |> List.last() |> String.trim()
    else
      _ -> nil
    end
  end

  # Header values are the client's to write, so anything but a plain
  # `host[:port]` falls through to the next candidate.
  defp parse_authority(authority) when is_binary(authority) and authority != "" do
    case URI.new("//" <> authority) do
      {:ok, %URI{host: host, port: port, userinfo: nil, path: nil, query: nil, fragment: nil}}
      when is_binary(host) and host != "" and (is_nil(port) or port in 1..65_535) ->
        {host, port}

      _ ->
        nil
    end
  end

  defp parse_authority(_authority), do: nil

  # `Host: example.com:80` behind a TLS proxy is the proxy's own upstream port,
  # not a port the browser used.
  defp explicit_port(80), do: nil
  defp explicit_port(port), do: port

  defp scheme_and_port(conn, host) do
    case get_forwarded_proto(conn) do
      "https" -> {:https, 443}
      "http" -> {conn.scheme, conn.port}
      nil -> endpoint_scheme_and_port(conn, endpoint_url_config(conn), host)
    end
  end

  defp get_forwarded_proto(conn) do
    case get_req_header(conn, "x-forwarded-proto") do
      [proto | _] when proto in ["https", "http"] ->
        if IpAddress.trusted_proxy?(conn.remote_ip), do: proto

      _ ->
        nil
    end
  end

  defp non_empty(""), do: nil
  defp non_empty(value), do: value

  defp endpoint_scheme_and_port(conn, url_config, host) do
    port = url_port(url_config[:port])

    cond do
      url_config[:scheme] ->
        case parse_scheme(url_config[:scheme]) do
          :https -> {:https, port || 443}
          scheme -> {scheme, port || conn.port}
        end

      port == 443 ->
        {:https, 443}

      local_dev?(url_config[:host], host) ->
        {conn.scheme, port || conn.port}

      true ->
        {:https, port || 443}
    end
  end

  # A dev server: the request is for a loopback host and the endpoint names
  # one too, or names none.
  defp local_dev?(nil, host), do: loopback?(host)
  defp local_dev?(endpoint_host, host), do: loopback?(endpoint_host) and loopback?(host)

  # Phoenix accepts the endpoint `url: [port: ...]` as an integer, a numeric string or
  # `{:system, env_var}`; `conn.port` must stay an integer and `443` must match as one.
  defp url_port(port) when is_integer(port), do: port
  defp url_port({:system, env_var}), do: url_port(System.get_env(env_var))

  defp url_port(port) when is_binary(port) do
    case Integer.parse(port) do
      {port, ""} -> port
      _ -> nil
    end
  end

  defp url_port(_), do: nil

  defp endpoint_url_config(conn) do
    case Phoenix.Controller.endpoint_module(conn) do
      nil -> []
      endpoint -> get_endpoint_url_config(endpoint)
    end
  rescue
    KeyError -> []
  end

  defp loopback?(host) when is_binary(host) do
    host in ["localhost", "127.0.0.1", "::1", "[::1]"] or String.ends_with?(host, ".localhost")
  end

  defp loopback?(_), do: false

  defp get_endpoint_url_config(endpoint_module) do
    # Get otp_app from endpoint config (correct way)
    otp_app = endpoint_module.config(:otp_app)

    case Application.get_env(otp_app, endpoint_module) do
      nil -> []
      config -> Keyword.get(config, :url, [])
    end
  end

  defp parse_scheme("https"), do: :https
  defp parse_scheme("http"), do: :http
  defp parse_scheme(_), do: :https

  defp default_port("https"), do: 443
  defp default_port("http"), do: 80
  defp default_port(_), do: 443
end
