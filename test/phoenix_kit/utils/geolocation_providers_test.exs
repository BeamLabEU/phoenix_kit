defmodule PhoenixKit.Utils.GeolocationProvidersTest do
  @moduledoc """
  The address is looked up over HTTPS unless a site names the plain-HTTP
  provider itself, and the providers are tried in the configured order.
  """
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias PhoenixKit.Utils.Geolocation

  # Answers by address, as a package's or a site's own provider would.
  defmodule OurProvider do
    @behaviour PhoenixKit.Geolocation.Provider

    @latvia %{"country" => "Latvia", "country_code" => "LV", "region" => "Riga", "city" => "Riga"}

    @impl true
    def name, do: "geo.example.com"

    @impl true
    def lookup("192.0.2.1"), do: {:ok, Map.put(@latvia, "extra", "ignored")}
    def lookup("192.0.2.2"), do: {:ok, %{"country_code" => "lv", "region" => "", "city" => " "}}
    def lookup("192.0.2.3"), do: {:ok, %{@latvia | "country_code" => nil}}
    def lookup("192.0.2.4"), do: raise("GET https://geo.example.com/?key=secret-key failed")
    def lookup("192.0.2.5"), do: exit({:shutdown, "secret-key"})
    def lookup("192.0.2.6"), do: Process.exit(self(), :kill)
    def lookup("192.0.2.7"), do: :nonsense
    def lookup("192.0.2.8"), do: {:error, %{key: "secret-key"}}
    def lookup("192.0.2.9"), do: {:error, "quota reached"}

    def lookup("192.0.2.10") do
      {:ok, %{@latvia | "region" => String.duplicate("a", 101), "city" => <<"R", 255>>}}
    end

    def lookup("192.0.2.11") do
      Process.register(self(), :hanging_geolocation_provider)
      Process.sleep(:infinity)
    end
  end

  defmodule NamelessProvider do
    @behaviour PhoenixKit.Geolocation.Provider

    @impl true
    def name, do: raise("no name")

    @impl true
    def lookup(_ip), do: {:error, "nothing"}
  end

  setup do
    previous_providers = Application.fetch_env(:phoenix_kit, :geolocation_providers)
    previous_req = Application.fetch_env(:phoenix_kit, :geolocation_req_options)
    Application.put_env(:phoenix_kit, :geolocation_req_options, plug: {Req.Test, __MODULE__})

    on_exit(fn ->
      restore(:geolocation_providers, previous_providers)
      restore(:geolocation_req_options, previous_req)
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

  test "by default only HTTPS services are asked, in order" do
    Application.delete_env(:phoenix_kit, :geolocation_providers)

    assert {:ok, %{"country_code" => "EE", "city" => "Tallinn"}} =
             Geolocation.lookup_location("192.0.2.10")

    assert_received {:asked, :https, "ipapi.co"}
    assert_received {:asked, :https, "ipwho.is"}
    refute_received {:asked, _, "ip-api.com"}
  end

  describe "a module that implements PhoenixKit.Geolocation.Provider" do
    setup do
      start_supervised_task_supervisor()
      Application.put_env(:phoenix_kit, :geolocation_providers, [OurProvider, :ipwho_is])
    end

    test "answers in place of the built-in services" do
      assert Geolocation.lookup_location("192.0.2.1") ==
               {:ok,
                %{
                  "country" => "Latvia",
                  "country_code" => "LV",
                  "region" => "Riga",
                  "city" => "Riga"
                }}

      refute_received {:asked, _, _}
    end

    test "a missing or blank part is unknown, and the country code is upcased" do
      assert Geolocation.lookup_location("192.0.2.2") ==
               {:ok, %{"country" => nil, "country_code" => "LV", "region" => nil, "city" => nil}}
    end

    test "a part that would not fit the user row is dropped" do
      assert {:ok, %{"country_code" => "LV", "region" => nil, "city" => nil}} =
               Geolocation.lookup_location("192.0.2.10")
    end

    test "every way of failing goes to the next provider, and keeps the key out of the log" do
      for {last, reason} <- [
            {3, "no two-letter country_code"},
            {4, "raised RuntimeError"},
            {5, "failed (exit)"},
            {6, "crashed"},
            {7, "no two-letter country_code"},
            {8, "has no answer"},
            {9, "quota reached"}
          ] do
        log =
          capture_log(fn ->
            assert {:ok, %{"country_code" => "EE"}} =
                     Geolocation.lookup_location("192.0.2.#{last}")
          end)

        assert log =~ reason
        refute log =~ "secret-key"
        assert_received {:asked, :https, "ipwho.is"}
      end
    end

    test "one that hangs is stopped, and the next provider is asked" do
      Application.put_env(:phoenix_kit, :geolocation_module_timeout, 100)
      on_exit(fn -> Application.delete_env(:phoenix_kit, :geolocation_module_timeout) end)

      assert capture_log(fn ->
               assert {:ok, %{"country_code" => "EE"}} =
                        Geolocation.lookup_location("192.0.2.11")
             end) =~ "no answer within"

      refute Process.whereis(:hanging_geolocation_provider)
    end
  end

  test "a provider that hangs is stopped even when its caller is already gone" do
    start_supervised_task_supervisor()
    Application.put_env(:phoenix_kit, :geolocation_providers, [OurProvider])
    Application.put_env(:phoenix_kit, :geolocation_module_timeout, 100)
    on_exit(fn -> Application.delete_env(:phoenix_kit, :geolocation_module_timeout) end)

    caller = spawn(fn -> Geolocation.lookup_location("192.0.2.11") end)
    provider = wait_for(:hanging_geolocation_provider)
    ref = Process.monitor(provider)
    Process.exit(caller, :kill)

    assert_receive {:DOWN, ^ref, :process, ^provider, :killed}, 2_000
  end

  defp wait_for(name, tries \\ 200) do
    case Process.whereis(name) do
      nil when tries > 0 ->
        Process.sleep(1)
        wait_for(name, tries - 1)

      pid when is_pid(pid) ->
        pid
    end
  end

  defp start_supervised_task_supervisor do
    if is_nil(Process.whereis(PhoenixKit.TaskSupervisor)),
      do: start_supervised!({Task.Supervisor, name: PhoenixKit.TaskSupervisor})
  end

  test "provider_names/0 names the configured services in order, marking the plain-HTTP one" do
    Application.delete_env(:phoenix_kit, :geolocation_providers)
    assert Geolocation.provider_names() == ["ipapi.co", "ipwho.is"]

    Application.put_env(:phoenix_kit, :geolocation_providers, [OurProvider, :ip_api])
    assert Geolocation.provider_names() == ["geo.example.com", "http://ip-api.com"]

    Application.put_env(:phoenix_kit, :geolocation_providers, [NamelessProvider])
    assert Geolocation.provider_names() == [inspect(NamelessProvider)]
  end

  test "the plain-HTTP service is asked only when a site names it" do
    Application.put_env(:phoenix_kit, :geolocation_providers, [:ip_api])

    assert {:ok, %{"country_code" => "FI"}} = Geolocation.lookup_location("192.0.2.10")
    assert_received {:asked, :http, "ip-api.com"}
  end

  test "an unknown or empty provider list falls back to the defaults" do
    Application.put_env(:phoenix_kit, :geolocation_providers, [])
    assert Geolocation.providers() == [:ipapi_co, :ipwho_is]

    # A module that is not there, or is no provider, is skipped and named in the log.
    Application.put_env(:phoenix_kit, :geolocation_providers, [:nope, Enum, :ipwho_is])

    assert capture_log(fn -> assert Geolocation.providers() == [:ipwho_is] end) =~
             "[:nope, Enum]"

    # No known name at all (a typo, or strings from an env var): the default,
    # not every lookup turned off.
    Application.put_env(:phoenix_kit, :geolocation_providers, [:nope, "ipwho_is"])

    assert capture_log(fn ->
             assert Geolocation.providers() == [:ipapi_co, :ipwho_is]
           end) =~ "names no known provider"
  end

  test "a non-integer geolocation_module_timeout falls back to the default" do
    start_supervised_task_supervisor()
    Application.put_env(:phoenix_kit, :geolocation_providers, [OurProvider])
    Application.put_env(:phoenix_kit, :geolocation_module_timeout, :infinity)

    assert {:ok, %{"country_code" => "LV"}} = Geolocation.lookup_location("192.0.2.1")
  end
end
