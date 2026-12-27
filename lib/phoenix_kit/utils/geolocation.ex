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

  Any other service is a module of the site or of a package, which implements
  `PhoenixKit.Geolocation.Provider` and is named in the same list:

      config :phoenix_kit, :geolocation_providers, [MyApp.OurGeolocation, :ipwho_is]

  Guide: [Your own geolocation provider](geolocation-providers.md).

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

  @built_in_providers [:ipapi_co, :ipwho_is, :ip_api]

  # What a provider module gets before it counts as failed: as long as a
  # built-in one can take (3 s to connect, 5 s to answer). Tests shorten it with
  # `config :phoenix_kit, :geolocation_module_timeout`.
  @module_timeout 8_000

  # The region and city columns hold 100 characters, and the user changeset refuses
  # a longer value: a long name must not stop the sign-up.
  @max_part_length 100

  @doc false
  # A list with no usable provider in it (a typo, or names given as strings)
  # would turn every lookup off without a word; it reads as the default.
  def providers do
    case Application.get_env(:phoenix_kit, :geolocation_providers, @default_providers) do
      list when is_list(list) and list != [] ->
        case Enum.split_with(list, &provider?/1) do
          {usable, []} ->
            usable

          {[], unusable} ->
            warn_unusable(unusable, "using the default #{inspect(@default_providers)}")
            @default_providers

          {usable, unusable} ->
            warn_unusable(unusable, "skipping it")
            usable
        end

      _ ->
        @default_providers
    end
  end

  defp warn_unusable(entries, consequence) do
    Logger.warning(
      "PhoenixKit: :geolocation_providers names no known provider in #{inspect(entries)} " <>
        "(built in: #{inspect(@built_in_providers)}; anything else is a module that " <>
        "implements PhoenixKit.Geolocation.Provider); #{consequence}"
    )
  end

  defp provider?(provider) when provider in @built_in_providers, do: true

  defp provider?(provider) when is_atom(provider) do
    Code.ensure_loaded?(provider) and function_exported?(provider, :name, 0) and
      function_exported?(provider, :lookup, 1)
  end

  defp provider?(_provider), do: false

  @doc false
  # The configured services as the settings page names them, in the order they are asked.
  # The one asked over plain HTTP carries its scheme.
  def provider_names, do: Enum.map(providers(), &provider_name/1)

  defp provider_name(:ipapi_co), do: "ipapi.co"
  defp provider_name(:ipwho_is), do: "ipwho.is"
  defp provider_name(:ip_api), do: "http://ip-api.com"

  # The settings page must open whatever a site's module does.
  defp provider_name(module) do
    case module.name() do
      name when is_binary(name) -> presence(name) || inspect(module)
      _ -> inspect(module)
    end
  catch
    _, _ -> inspect(module)
  end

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
        Logger.warning("Geolocation lookup with #{provider_label(provider)} failed: #{reason}")
        {:cont, error}
    end
  end

  defp provider_label(provider) when provider in @built_in_providers, do: provider
  defp provider_label(module), do: inspect(module)

  # A service may write a part it does not know as "".
  defp presence(name) when is_binary(name), do: if(String.trim(name) != "", do: name)
  defp presence(name), do: name

  defp lookup_with(:ipapi_co, ip), do: lookup_with_ipapi_co(ip)
  defp lookup_with(:ipwho_is, ip), do: lookup_with_ipwho_is(ip)
  defp lookup_with(:ip_api, ip), do: lookup_with_ip_api(ip)
  defp lookup_with(module, ip), do: lookup_with_module(module, ip)

  # A module core does not own runs during a sign-up, so it gets a process of its
  # own: neither a crash nor a hang in it reaches the caller.
  defp lookup_with_module(module, ip) do
    timeout =
      case Application.get_env(:phoenix_kit, :geolocation_module_timeout, @module_timeout) do
        ms when is_integer(ms) and ms > 0 -> ms
        _ -> @module_timeout
      end

    task =
      Task.Supervisor.async_nolink(PhoenixKit.TaskSupervisor, fn ->
        # The caller may be stopped before the yield below ends (the QR page gives a
        # lookup 1.5 s), and nobody else would then stop a provider that hangs.
        {:ok, timer} = :timer.kill_after(timeout + 500)

        try do
          call_module(module, ip)
        after
          :timer.cancel(timer)
        end
      end)

    case Task.yield(task, timeout) || Task.shutdown(task, :brutal_kill) do
      {:ok, answer} -> module_answer(answer)
      {:exit, _reason} -> {:error, "the provider crashed"}
      nil -> {:error, "no answer within #{timeout} ms"}
    end
  catch
    :exit, _ -> {:error, "no task supervisor to run the provider"}
  end

  # The exception's name only: its message may hold the request, and so the key.
  defp call_module(module, ip) do
    module.lookup(ip)
  rescue
    error -> {:error, "the provider raised #{inspect(error.__struct__)}"}
  catch
    kind, _ -> {:error, "the provider failed (#{kind})"}
  end

  # The answer is stored on the user row, so only what fits there passes.
  defp module_answer({:ok, %{"country_code" => <<a, b>>} = data})
       when (a in ?A..?Z or a in ?a..?z) and (b in ?A..?Z or b in ?a..?z) do
    {:ok,
     %{
       "country" => module_part(data["country"]),
       "country_code" => String.upcase(<<a, b>>),
       "region" => module_part(data["region"]),
       "city" => module_part(data["city"])
     }}
  end

  defp module_answer({:error, reason}) when is_binary(reason), do: {:error, reason}
  defp module_answer({:error, _reason}), do: {:error, "the provider has no answer"}
  defp module_answer(_answer), do: {:error, "the answer has no two-letter country_code"}

  defp module_part(name) when is_binary(name) do
    if String.valid?(name) and not String.contains?(name, <<0>>) and
         String.length(name) <= @max_part_length,
       do: name
  end

  defp module_part(_name), do: nil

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

  defp make_http_request(url) do
    # The connect step gets its own bound: Req's default is 30 s, and the
    # providers are tried one after another during a sign-up.
    opts = [receive_timeout: 5_000, connect_options: [timeout: 3_000], retry: false]

    case Req.get(url, opts ++ req_options()) do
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
