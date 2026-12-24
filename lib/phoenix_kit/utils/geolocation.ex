defmodule PhoenixKit.Utils.Geolocation do
  @moduledoc """
  IP Geolocation utilities for PhoenixKit.

  Provides functionality to extract IP addresses from Phoenix LiveView sockets
  and look up geographical location data using free IP geolocation APIs.

  ## Features

  - Extract IP addresses from Phoenix LiveView sockets
  - Looks the address up over HTTPS: ipapi.co (1000 requests/day), then
    ipwho.is when that fails
  - Graceful error handling with fallback to IP-only tracking
  - Privacy-first design (disabled by default)

  ## Providers

  The services are tried in order until one answers. The default is
  `[:ipapi_co, :ipwho_is]`, both over HTTPS. A site can choose its own:

      config :phoenix_kit, :geolocation_providers, [:ipwho_is, :ipapi_co]

  `:ip_api` (IP-API.com, 45 requests/minute) is still available, but only
  over plain HTTP on its free tier: the visitor's address would cross the
  network unencrypted, so it is used only when a site names it here.

  `:internetdata` ([InternetData](https://internetdata.io), over HTTPS) is
  also used only when a site names it. It answers the country without a key; the
  region and city come with a key whose plan has them. Ask the service for its
  request limits, and name a second provider for when they are reached:

      config :phoenix_kit, :geolocation_providers, [:internetdata, :ipwho_is]
      config :phoenix_kit, :internetdata_api_key, System.get_env("INTERNETDATA_API_KEY")

  `:ip2location` ([IP2Location.io](https://www.ip2location.io), over HTTPS) is
  also used only when a site names it. It answers the country, region and city
  without a key; with a key it gets the higher request limit of the key's plan:

      config :phoenix_kit, :geolocation_providers, [:ip2location, :ipwho_is]
      config :phoenix_kit, :ip2location_api_key, System.get_env("IP2LOCATION_API_KEY")

  ## Usage

      # Extract IP from socket
      ip_address = PhoenixKit.Utils.Geolocation.extract_ip_from_socket(socket)

      # Lookup location data
      case PhoenixKit.Utils.Geolocation.lookup_location(ip_address) do
        {:ok, location} ->
          # Process location data
        {:error, reason} ->
          # Handle error, fall back to IP-only
      end
  """

  require Logger

  alias PhoenixKit.Utils.IpAddress

  @doc """
  Extracts IP address from a Phoenix LiveView socket.

  ## Examples

      iex> extract_ip_from_socket(socket)
      "192.168.1.1"

      iex> extract_ip_from_socket(socket_with_no_peer_data)
      "unknown"
  """
  def extract_ip_from_socket(socket) do
    IpAddress.extract_from_socket(socket)
  end

  @doc """
  Looks up geographical location data for an IP address.

  Tries the configured providers in order (see "Providers" above).

  ## Examples

      iex> lookup_location("8.8.8.8")
      {:ok, %{
        "country" => "United States",
        "country_code" => "US",
        "region" => "California",
        "city" => "Mountain View"
      }}

      iex> lookup_location("invalid-ip")
      {:error, "Invalid IP address"}
  """
  def lookup_location(ip_address) when is_binary(ip_address) do
    case String.trim(ip_address) do
      "" ->
        {:error, "Empty IP address"}

      "unknown" ->
        {:error, "Unknown IP address"}

      "127.0.0.1" ->
        {:error, "Localhost IP address"}

      "::1" ->
        {:error, "Localhost IPv6 address"}

      candidate ->
        # The example above promises this error, and a garbage address should
        # not go out to a provider as a URL path either.
        case :inet.parse_address(String.to_charlist(candidate)) do
          {:ok, _ip} -> perform_lookup(candidate)
          {:error, :einval} -> {:error, "Invalid IP address"}
        end
    end
  end

  def lookup_location(_), do: {:error, "Invalid IP address format"}

  # Private functions

  @default_providers [:ipapi_co, :ipwho_is]

  @known_providers [:ipapi_co, :ipwho_is, :ip_api, :internetdata, :ip2location]

  @doc false
  # A list with no known provider in it (a typo, or names given as strings)
  # would turn every lookup off without a word; it reads as the default.
  def providers do
    case Application.get_env(:phoenix_kit, :geolocation_providers, @default_providers) do
      list when is_list(list) and list != [] ->
        case Enum.filter(list, &(&1 in @known_providers)) do
          [] ->
            Logger.warning(
              "PhoenixKit: :geolocation_providers names no known provider " <>
                "(#{inspect(@known_providers)}); using the default #{inspect(@default_providers)}"
            )

            @default_providers

          known ->
            known
        end

      _ ->
        @default_providers
    end
  end

  @doc false
  # The configured services as the settings page names them, in the order they are asked.
  # The one asked over plain HTTP carries its scheme.
  def provider_names, do: Enum.map(providers(), &provider_name/1)

  defp provider_name(:ipapi_co), do: "ipapi.co"
  defp provider_name(:ipwho_is), do: "ipwho.is"
  defp provider_name(:ip_api), do: "http://ip-api.com"
  defp provider_name(:internetdata), do: "internetdata.io"
  defp provider_name(:ip2location), do: "ip2location.io"

  defp perform_lookup(ip_address) do
    Enum.reduce_while(
      providers(),
      {:error, "No geolocation provider configured"},
      &try_provider(&1, &2, ip_address)
    )
  end

  defp try_provider(provider, _previous, ip_address) do
    case lookup_with(provider, ip_address) do
      {:ok, location} ->
        {:halt, {:ok, Map.new(location, fn {part, name} -> {part, presence(name)} end)}}

      {:error, reason} = error ->
        Logger.warning("Geolocation lookup with #{provider} failed: #{reason}")
        {:cont, error}
    end
  end

  # A service may write a part it does not know as "".
  defp presence(name) when is_binary(name), do: if(String.trim(name) != "", do: name)
  defp presence(name), do: name

  defp lookup_with(:ipapi_co, ip), do: lookup_with_ipapi_co(ip)
  defp lookup_with(:ipwho_is, ip), do: lookup_with_ipwho_is(ip)
  defp lookup_with(:ip_api, ip), do: lookup_with_ip_api(ip)
  defp lookup_with(:internetdata, ip), do: lookup_with_internetdata(ip)
  defp lookup_with(:ip2location, ip), do: lookup_with_ip2location(ip)

  defp lookup_with_ip_api(ip_address) do
    url =
      "http://ip-api.com/json/#{ip_address}?fields=status,message,country,countryCode,regionName,city"

    case make_http_request(url) do
      {:ok, %{"status" => "success"} = data} ->
        location = %{
          "country" => data["country"],
          "country_code" => data["countryCode"],
          "region" => data["regionName"],
          "city" => data["city"]
        }

        {:ok, location}

      {:ok, %{"status" => "fail", "message" => message}} ->
        {:error, "IP-API.com error: #{message}"}

      {:ok, _} ->
        {:error, "Invalid response from IP-API.com"}

      {:error, reason} ->
        {:error, "HTTP request failed: #{reason}"}
    end
  end

  defp lookup_with_ipwho_is(ip_address) do
    url = "https://ipwho.is/#{ip_address}"

    case make_http_request(url) do
      {:ok, %{"success" => true} = data} ->
        {:ok,
         %{
           "country" => data["country"],
           "country_code" => data["country_code"],
           "region" => data["region"],
           "city" => data["city"]
         }}

      {:ok, %{"success" => false} = data} ->
        {:error, "ipwho.is error: #{data["message"]}"}

      {:ok, _} ->
        {:error, "Invalid response from ipwho.is"}

      {:error, reason} ->
        {:error, "HTTP request failed: #{reason}"}
    end
  end

  defp lookup_with_ipapi_co(ip_address) do
    url = "https://ipapi.co/#{ip_address}/json/"

    case make_http_request(url) do
      {:ok, %{"error" => true, "reason" => reason}} ->
        {:error, "ipapi.co error: #{reason}"}

      {:ok, data} when is_map(data) ->
        location = %{
          "country" => data["country_name"],
          "country_code" => data["country_code"],
          "region" => data["region"],
          "city" => data["city"]
        }

        {:ok, location}

      {:error, reason} ->
        {:error, "HTTP request failed: #{reason}"}
    end
  end

  # An address it has no country for (a reserved one, say) answers 200 with an
  # empty country, which is an error here so that the next provider is tried.
  defp lookup_with_internetdata(ip_address) do
    url = "https://api.internetdata.io/#{ip_address}"

    case make_http_request(url, internetdata_auth()) do
      {:ok, %{"location" => %{"country" => <<_, _>> = country_code} = data}} ->
        {:ok,
         %{
           "country" => data["country_name"],
           "country_code" => country_code,
           "region" => data["region"],
           "city" => data["city"]
         }}

      {:ok, _} ->
        {:error, "internetdata.io has no country for the address"}

      {:error, reason} ->
        {:error, "HTTP request failed: #{reason}"}
    end
  end

  defp internetdata_auth do
    case Application.get_env(:phoenix_kit, :internetdata_api_key) do
      key when is_binary(key) and key != "" -> [auth: {:bearer, key}]
      _ -> []
    end
  end

  # A reserved or private address answers 200 with a null country_code, which
  # is an error here so that the next provider is tried.
  defp lookup_with_ip2location(ip_address) do
    url = "https://api.ip2location.io/?" <> URI.encode_query(%{"ip" => ip_address})

    case make_http_request(url, ip2location_auth()) do
      {:ok, %{"country_code" => <<_, _>> = country_code} = data} ->
        {:ok,
         %{
           "country" => data["country_name"],
           "country_code" => country_code,
           "region" => data["region_name"],
           "city" => data["city_name"]
         }}

      {:ok, _} ->
        {:error, "ip2location.io has no country for the address"}

      {:error, reason} ->
        {:error, "HTTP request failed: #{reason}"}
    end
  end

  defp ip2location_auth do
    case Application.get_env(:phoenix_kit, :ip2location_api_key) do
      key when is_binary(key) and key != "" -> [auth: {:bearer, key}]
      _ -> []
    end
  end

  # Uses Req (which rides its own auto-started Finch pool) rather than calling
  # Finch directly against a `PhoenixKit.Finch` pool that nothing starts. All the
  # APIs return JSON, so Req decodes the body to a map for us. `retry: false`
  # keeps this single-shot — geolocation is best-effort on the registration path,
  # so Req's default transient retries would only add latency before we fall back
  # to IP-only tracking.
  # Extra `Req` options for every lookup service — tests route them through
  # `Req.Test` with `config :phoenix_kit, :geolocation_req_options, plug: ...`.
  # Unset in production.
  defp req_options do
    :phoenix_kit |> Application.get_env(:geolocation_req_options, []) |> Keyword.take([:plug])
  end

  defp make_http_request(url, extra_opts \\ []) do
    # The connect step gets its own bound: Req's default is 30 s, and the
    # providers are tried one after another during a sign-up.
    opts = [receive_timeout: 5_000, connect_options: [timeout: 3_000], retry: false]

    case Req.get(url, opts ++ extra_opts ++ req_options()) do
      {:ok, %{status: 200, body: body}} when is_map(body) ->
        {:ok, body}

      {:ok, %{status: 200}} ->
        {:error, "Invalid JSON response"}

      {:ok, %{status: status}} ->
        {:error, "HTTP #{status}"}

      {:error, reason} ->
        {:error, Exception.message(reason)}
    end
  rescue
    error ->
      {:error, "Request exception: #{Exception.message(error)}"}
  end
end
