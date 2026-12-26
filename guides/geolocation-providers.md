# Your own geolocation provider

When a site turns on "Track registration geolocation" (Settings → Users),
PhoenixKit looks up the country, region and city a person signs up from. The
services are tried in order until one answers. The built-in ones are `:ipapi_co`
and `:ipwho_is` (the default, both over HTTPS) and `:ip_api` (plain HTTP).

Any other service is a module that implements `PhoenixKit.Geolocation.Provider`,
in your application or in a package. Name it in the same list:

```elixir
config :phoenix_kit, :geolocation_providers, [MyApp.ExampleGeolocation, :ipwho_is]
```

Keep a second provider in the list for when the first reaches its limit or is down.

## A complete provider

```elixir
defmodule MyApp.ExampleGeolocation do
  @behaviour PhoenixKit.Geolocation.Provider

  @impl true
  def name, do: "example.com"

  @impl true
  def lookup(ip_address) do
    options = [
      params: [ip: ip_address],
      receive_timeout: 4_000,
      connect_options: [timeout: 2_000],
      retry: false
    ]

    case Req.get("https://api.example.com/lookup", options ++ auth()) do
      {:ok, %{status: 200, body: %{"country_code" => <<_, _>> = code} = body}} ->
        {:ok,
         %{
           "country" => body["country_name"],
           "country_code" => code,
           "region" => body["region_name"],
           "city" => body["city_name"]
         }}

      {:ok, %{status: 200}} ->
        {:error, "no country for the address"}

      {:ok, %{status: status}} ->
        {:error, "HTTP #{status}"}

      {:error, _exception} ->
        {:error, "the request failed"}
    end
  end

  defp auth do
    case Application.get_env(:my_app, :example_geolocation_key) do
      key when is_binary(key) and key != "" -> [auth: {:bearer, key}]
      _ -> []
    end
  end
end
```

`name/0` is what Settings → Users shows the administrator.

## What core does with it

- `lookup/1` gets a valid IPv4 or IPv6 address. It may be a private one.
- It runs in a process of its own for at most 8 seconds. Set shorter timeouts
  inside, and no retries: the person is waiting for the sign-up form.
- If it raises, hangs or returns `{:error, reason}`, the next provider is asked.
  A sign-up never fails because of it.
- `"country_code"` is required, as two letters. An answer without one counts as
  failed. The other parts may be `nil` or left out; blank text is read as unknown,
  and so is a part over 100 characters.
- The country code, region and city are stored on the user, with no end date.
- The reason is written to the log. Do not put the key or the request URL in it.
  Of an exception, core logs only the name.

## Before you choose a service

The visitor's IP address goes to that company. Use HTTPS, name the service in your
privacy policy, and read its terms: some require a visible credit on your site for
free use, and some limit how long an answer may be kept.

## Publishing one as a package

PhoenixKit does not add further services to its core. If you run one, or use one,
publish the provider as your own Hex package:

- Start the package name with the service's name, as in `example_phoenix_kit`. The
  `phoenix_kit_` prefix is for packages the PhoenixKit team maintains.
- Depend on `phoenix_kit` from the release that brought
  `PhoenixKit.Geolocation.Provider` (see the CHANGELOG), and on `req` if you use it.
- Read the key from your own package's configuration.
- State the request limit without a key, and what your terms ask of the site: a
  credit, a limit on storage.

Open an issue with a link to the package to have it listed below.

## Community packages

Made by others. The PhoenixKit team has not reviewed them and does not maintain them.

None yet.
