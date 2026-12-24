defmodule PhoenixKit.Utils.GeolocationProvidersTest do
  @moduledoc """
  The address is looked up over HTTPS unless a site names the plain-HTTP
  provider itself, and the providers are tried in the configured order.
  """
  use ExUnit.Case, async: false

  alias PhoenixKit.Utils.Geolocation

  setup do
    previous_providers = Application.fetch_env(:phoenix_kit, :geolocation_providers)
    previous_req = Application.fetch_env(:phoenix_kit, :geolocation_req_options)
    previous_key = Application.fetch_env(:phoenix_kit, :internetdata_api_key)
    previous_ip2location_key = Application.fetch_env(:phoenix_kit, :ip2location_api_key)
    Application.put_env(:phoenix_kit, :geolocation_req_options, plug: {Req.Test, __MODULE__})

    on_exit(fn ->
      restore(:geolocation_providers, previous_providers)
      restore(:geolocation_req_options, previous_req)
      restore(:internetdata_api_key, previous_key)
      restore(:ip2location_api_key, previous_ip2location_key)
    end)

    test = self()

    Req.Test.stub(__MODULE__, fn conn ->
      send(test, {:asked, conn.scheme, conn.host})
      answer(conn)
    end)

    :ok
  end

  defp restore(key, {:ok, value}), do: Application.put_env(:phoenix_kit, key, value)
  defp restore(key, :error), do: Application.delete_env(:phoenix_kit, key)

  defp answer(%Plug.Conn{host: "ipapi.co"} = conn),
    do: Req.Test.json(conn, %{"error" => true, "reason" => "RateLimited"})

  defp answer(%Plug.Conn{host: "ipwho.is"} = conn) do
    Req.Test.json(conn, %{
      "success" => true,
      "country" => "Estonia",
      "country_code" => "EE",
      "region" => "Harju",
      "city" => "Tallinn"
    })
  end

  defp answer(%Plug.Conn{host: "ip-api.com"} = conn) do
    Req.Test.json(conn, %{
      "status" => "success",
      "country" => "Finland",
      "countryCode" => "FI",
      "regionName" => "Uusimaa",
      "city" => "Helsinki"
    })
  end

  # Without a key the answer holds the country alone; a reserved address, no country.
  defp answer(%Plug.Conn{host: "api.internetdata.io"} = conn) do
    location =
      case {conn.request_path, Plug.Conn.get_req_header(conn, "authorization")} do
        {"/10.0.0.1", _} ->
          %{"country" => "", "country_name" => ""}

        {"/192.0.2.20", _} ->
          %{"country" => "LV", "country_name" => "Latvia", "region" => "", "city" => " "}

        {_, ["Bearer test-key"]} ->
          %{
            "country" => "LV",
            "country_name" => "Latvia",
            "region" => "Riga",
            "city" => "Riga"
          }

        {_, []} ->
          %{"country" => "LV", "country_name" => "Latvia"}
      end

    Req.Test.json(conn, %{"location" => location})
  end

  # The keyless answer holds the country, region and city. The key, if one is
  # configured, arrives as a Bearer token; a reserved address has no country.
  defp answer(%Plug.Conn{host: "api.ip2location.io"} = conn) do
    conn = Plug.Conn.fetch_query_params(conn)

    send(
      self(),
      {:ip2location, conn.query_params["ip"], Plug.Conn.get_req_header(conn, "authorization")}
    )

    case conn.query_params["ip"] do
      "10.0.0.1" ->
        Req.Test.json(conn, %{
          "ip" => "10.0.0.1",
          "country_code" => nil,
          "country_name" => nil,
          "region_name" => nil,
          "city_name" => nil
        })

      "192.0.2.30" ->
        Req.Test.json(conn, %{
          "ip" => "192.0.2.30",
          "country_code" => "MY",
          "country_name" => "Malaysia",
          "region_name" => "",
          "city_name" => " "
        })

      ip ->
        Req.Test.json(conn, %{
          "ip" => ip,
          "country_code" => "US",
          "country_name" => "United States of America",
          "region_name" => "California",
          "city_name" => "Mountain View",
          "time_zone" => "-08:00"
        })
    end
  end

  test "by default only HTTPS services are asked, in order" do
    Application.delete_env(:phoenix_kit, :geolocation_providers)

    assert {:ok, %{"country_code" => "EE", "city" => "Tallinn"}} =
             Geolocation.lookup_location("192.0.2.10")

    assert_received {:asked, :https, "ipapi.co"}
    assert_received {:asked, :https, "ipwho.is"}
    refute_received {:asked, _, "ip-api.com"}
    refute_received {:asked, _, "api.internetdata.io"}
    refute_received {:asked, _, "api.ip2location.io"}
  end

  test "InternetData answers the country without a key" do
    Application.put_env(:phoenix_kit, :geolocation_providers, [:internetdata])
    Application.delete_env(:phoenix_kit, :internetdata_api_key)

    assert Geolocation.lookup_location("192.0.2.10") ==
             {:ok,
              %{"country" => "Latvia", "country_code" => "LV", "region" => nil, "city" => nil}}

    assert_received {:asked, :https, "api.internetdata.io"}
  end

  test "InternetData is sent the configured key, which adds the region and city" do
    Application.put_env(:phoenix_kit, :geolocation_providers, [:internetdata])
    Application.put_env(:phoenix_kit, :internetdata_api_key, "test-key")

    assert {:ok, %{"country_code" => "LV", "region" => "Riga", "city" => "Riga"}} =
             Geolocation.lookup_location("192.0.2.10")
  end

  test "an address InternetData has no country for goes to the next provider" do
    Application.put_env(:phoenix_kit, :geolocation_providers, [:internetdata, :ipwho_is])

    assert {:ok, %{"country_code" => "EE"}} = Geolocation.lookup_location("10.0.0.1")
    assert_received {:asked, :https, "api.internetdata.io"}
    assert_received {:asked, :https, "ipwho.is"}
  end

  test "a blank part of an answer is unknown, not an empty name" do
    Application.put_env(:phoenix_kit, :geolocation_providers, [:internetdata])

    assert {:ok, %{"country_code" => "LV", "region" => nil, "city" => nil}} =
             Geolocation.lookup_location("192.0.2.20")
  end

  test "IP2Location.io answers the country, region and city without a key" do
    Application.put_env(:phoenix_kit, :geolocation_providers, [:ip2location])
    Application.delete_env(:phoenix_kit, :ip2location_api_key)

    assert Geolocation.lookup_location("8.8.8.8") ==
             {:ok,
              %{
                "country" => "United States of America",
                "country_code" => "US",
                "region" => "California",
                "city" => "Mountain View"
              }}

    assert_received {:asked, :https, "api.ip2location.io"}
    assert_received {:ip2location, "8.8.8.8", []}
  end

  test "IP2Location.io is sent the configured key as a Bearer token" do
    Application.put_env(:phoenix_kit, :geolocation_providers, [:ip2location])
    Application.put_env(:phoenix_kit, :ip2location_api_key, "test-key")

    assert {:ok, %{"country_code" => "US"}} = Geolocation.lookup_location("8.8.8.8")
    assert_received {:ip2location, "8.8.8.8", ["Bearer test-key"]}
  end

  test "an IPv6 address is passed to IP2Location.io encoded" do
    Application.put_env(:phoenix_kit, :geolocation_providers, [:ip2location])

    assert {:ok, %{"country_code" => "US"}} =
             Geolocation.lookup_location("2001:4860:4860::8888")

    assert_received {:ip2location, "2001:4860:4860::8888", _}
  end

  test "an address IP2Location.io has no country for goes to the next provider" do
    Application.put_env(:phoenix_kit, :geolocation_providers, [:ip2location, :ipwho_is])

    assert {:ok, %{"country_code" => "EE"}} = Geolocation.lookup_location("10.0.0.1")
    assert_received {:asked, :https, "api.ip2location.io"}
    assert_received {:asked, :https, "ipwho.is"}
  end

  test "a blank part of an IP2Location.io answer is unknown, not an empty name" do
    Application.put_env(:phoenix_kit, :geolocation_providers, [:ip2location])

    assert {:ok, %{"country_code" => "MY", "region" => nil, "city" => nil}} =
             Geolocation.lookup_location("192.0.2.30")
  end

  test "provider_names/0 names the configured services in order, marking the plain-HTTP one" do
    Application.delete_env(:phoenix_kit, :geolocation_providers)
    assert Geolocation.provider_names() == ["ipapi.co", "ipwho.is"]

    Application.put_env(:phoenix_kit, :geolocation_providers, [:internetdata, :ip_api])
    assert Geolocation.provider_names() == ["internetdata.io", "http://ip-api.com"]

    Application.put_env(:phoenix_kit, :geolocation_providers, [:ip2location, :ipwho_is])
    assert Geolocation.provider_names() == ["ip2location.io", "ipwho.is"]
  end

  test "the plain-HTTP service is asked only when a site names it" do
    Application.put_env(:phoenix_kit, :geolocation_providers, [:ip_api])

    assert {:ok, %{"country_code" => "FI"}} = Geolocation.lookup_location("192.0.2.10")
    assert_received {:asked, :http, "ip-api.com"}
  end

  test "an unknown or empty provider list falls back to the defaults" do
    Application.put_env(:phoenix_kit, :geolocation_providers, [])
    assert Geolocation.providers() == [:ipapi_co, :ipwho_is]

    Application.put_env(:phoenix_kit, :geolocation_providers, [:nope, :ipwho_is])
    assert Geolocation.providers() == [:ipwho_is]

    # No known name at all (a typo, or strings from an env var): the default,
    # not every lookup turned off.
    Application.put_env(:phoenix_kit, :geolocation_providers, [:nope, "ipwho_is"])

    assert ExUnit.CaptureLog.capture_log(fn ->
             assert Geolocation.providers() == [:ipapi_co, :ipwho_is]
           end) =~ "names no known provider"
  end
end
