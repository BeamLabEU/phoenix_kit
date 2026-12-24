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
    Application.put_env(:phoenix_kit, :geolocation_req_options, plug: {Req.Test, __MODULE__})

    on_exit(fn ->
      restore(:geolocation_providers, previous_providers)
      restore(:geolocation_req_options, previous_req)
      restore(:internetdata_api_key, previous_key)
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

  test "by default only HTTPS services are asked, in order" do
    Application.delete_env(:phoenix_kit, :geolocation_providers)

    assert {:ok, %{"country_code" => "EE", "city" => "Tallinn"}} =
             Geolocation.lookup_location("192.0.2.10")

    assert_received {:asked, :https, "ipapi.co"}
    assert_received {:asked, :https, "ipwho.is"}
    refute_received {:asked, _, "ip-api.com"}
    refute_received {:asked, _, "api.internetdata.io"}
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

  test "provider_names/0 names the configured services in order, marking the plain-HTTP one" do
    Application.delete_env(:phoenix_kit, :geolocation_providers)
    assert Geolocation.provider_names() == ["ipapi.co", "ipwho.is"]

    Application.put_env(:phoenix_kit, :geolocation_providers, [:internetdata, :ip_api])
    assert Geolocation.provider_names() == ["internetdata.io", "http://ip-api.com"]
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
