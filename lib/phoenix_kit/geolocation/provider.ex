defmodule PhoenixKit.Geolocation.Provider do
  @moduledoc """
  A service that says where an IP address is, in a module core does not own.

  PhoenixKit asks such a service where a person signs up from, and only when the
  site has turned that on. A site names the module among its providers, which are
  tried in order until one answers:

      config :phoenix_kit, :geolocation_providers, [MyApp.OurGeolocation, :ipwho_is]

  Core runs `c:lookup/1` in a process of its own, for at most 8 seconds. A module
  that raises, hangs or answers something else counts as failed: the next provider
  is asked, and the sign-up goes on either way.

  Guide: [Your own geolocation provider](geolocation-providers.md).
  """

  @typedoc """
  Where the address is. `"country_code"` (ISO 3166-1 alpha-2) is required; leave
  out what the service does not know, or make it `nil`. Other keys are ignored, and
  a region or city over 100 characters is dropped.
  """
  @type location :: %{required(String.t()) => String.t() | nil}

  @doc """
  The service as the settings page names it, such as `"example.com"`. Put
  `"http://"` before it when the address crosses the network unencrypted.
  """
  @callback name() :: String.t()

  @doc """
  Looks one address up. It is a valid IPv4 or IPv6 address, but may be a private one.

  Answer `{:error, reason}` when the service has no country for it, so that the next
  provider is asked. The reason is written to the log: keep the key out of it.
  """
  @callback lookup(ip_address :: String.t()) :: {:ok, location()} | {:error, String.t()}
end
