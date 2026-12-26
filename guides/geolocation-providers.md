# Your own geolocation provider

PhoenixKit looks an IP address up in three places, all through
`PhoenixKit.Utils.Geolocation.lookup_location/1`:

- **Sign-up**, when "Track registration geolocation" is on (Settings → Users): the
  country, region and city are stored on the user.
- **Sign-in alerts**, when the new-device or the new-country alert is on: the place
  is named in the alert, and the country is compared with the ones seen before.
- **QR sign-in**, when it is on (off by default): the page that shows the code looks up where it is opened, so that
  the phone can show it. It waits 1.5 seconds in all.

The services are tried in order until one answers. The built-in ones are `:ipapi_co`
and `:ipwho_is` (the default, both over HTTPS) and `:ip_api` (plain HTTP).

Any other service is a module that implements `PhoenixKit.Geolocation.Provider`,
in your application or in a package. Name it in the same list:

```elixir
config :phoenix_kit, :geolocation_providers, [MyApp.ExampleGeolocation, :ipwho_is]
```

The list serves all three. Your own code, and a module, can call the same function:

```elixir
case PhoenixKit.Utils.Geolocation.lookup_location("8.8.8.8") do
  {:ok, %{"country_code" => code, "city" => city}} -> {code, city}
  {:error, _reason} -> :unknown
end
```

It asks the services on every call and keeps nothing, so call it for single events,
not for every page view.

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
  A sign-up or a sign-in never fails because of it.
- `"country_code"` is required, as two letters. An answer without one counts as
  failed. The other parts may be `nil` or left out; blank text is read as unknown,
  and so is a part over 100 characters.
- At sign-up the country code, region and city are stored on the user, with no end
  date. Sign-in alerts keep the place with the device they record.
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
