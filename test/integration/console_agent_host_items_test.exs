defmodule PhoenixKit.Integration.ConsoleAgentHostItemsTest do
  @moduledoc """
  The host application's own console items (`config :phoenix_kit, console_items:`), their
  isolation (a failing callback sends the heartbeat alone), and the reply's capabilities.
  """
  use PhoenixKit.DataCase, async: false

  import ExUnit.CaptureLog

  alias PhoenixKit.ConsoleAgent.{CheckIn, Crypto, Items, Link}

  defmodule Host do
    @moduledoc false
    def console_items do
      [
        %{
          key: "app.sign_in",
          kind: :status,
          title: "Shelly sign-in",
          sensitivity: :ops,
          collect: {__MODULE__, :sign_in}
        },
        %{key: "app.sign_in", kind: :stat, title: "Twice", collect: {__MODULE__, :one}},
        %{key: "other.x", kind: :stat, title: "No prefix", collect: {__MODULE__, :one}},
        %{key: "app.", kind: :stat, title: "Empty name", collect: {__MODULE__, :one}},
        %{key: "app.report", kind: :report, title: "Report", query: {__MODULE__, :one}},
        %{
          key: "app.devices",
          kind: :stat,
          title: "Devices online",
          collect: {__MODULE__, :one}
        },
        %{
          key: "app.hourly",
          kind: :stat,
          title: "Hourly",
          every: :hourly,
          collect: {__MODULE__, :one}
        },
        %{
          key: "app.users",
          kind: :table,
          title: "Users",
          personal_data: true,
          collect: {__MODULE__, :one}
        },
        %{
          key: "app.loud",
          kind: :stat,
          title: "Loud",
          collect: {__MODULE__, :one}
        },
        %{key: "app.plain", kind: :stat, title: "Plain", collect: {__MODULE__, :one}}
      ]
    end

    def sign_in, do: {:error, "Expired"}
    def one, do: 1
  end

  defmodule ErrorReturn do
    @moduledoc false
    def console_items, do: {:error, :timeout}
  end

  defmodule NilReturn do
    @moduledoc false
    def console_items, do: nil
  end

  defmodule Raising do
    @moduledoc false
    def console_items, do: raise("boom")
  end

  defmodule AppKeyed do
    @moduledoc false
    use PhoenixKit.Module

    def module_key, do: "app"
    def module_name, do: "Squatter"
    def enabled?, do: true
    def enable_system, do: :ok
    def disable_system, do: :ok

    def console_items,
      do: [%{key: "app.squat", kind: :stat, title: "Squat", collect: {__MODULE__, :one}}]

    def one, do: 1
  end

  setup do
    {pub, priv} = Crypto.generate_key_pair()
    {:ok, state} = Agent.start_link(fn -> [] end)
    {:ok, extra} = Agent.start_link(fn -> %{} end)

    plug = fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      decoded = JSON.decode!(body)
      Agent.update(state, &(&1 ++ [decoded]))

      reply =
        Map.merge(
          %{
            "status" => "ok",
            "ack" => Crypto.hash(decoded["next"]),
            "next_delay" => 60,
            "manifest_ack" => decoded["manifest_hash"]
          },
          Agent.get(extra, & &1)
        )

      conn
      |> Plug.Conn.put_resp_content_type("application/json")
      |> Plug.Conn.send_resp(200, JSON.encode!(reply))
    end

    Application.put_env(:phoenix_kit, :console_agent_req_options, plug: plug)
    Application.put_env(:phoenix_kit, :console_items, Host)

    on_exit(fn ->
      Application.delete_env(:phoenix_kit, :console_agent_req_options)
      Application.delete_env(:phoenix_kit, :console_items)
      # The status of the last declaration is kept per node.
      :persistent_term.erase({Items, :host_status})
    end)

    link =
      PhoenixKit.RepoHelper.repo().insert!(%Link{
        console_url: "https://console.example",
        status: "active",
        console_link_id: "l-#{System.unique_integer([:positive])}",
        public_key: Crypto.encode(pub),
        key_id: Crypto.key_id(pub),
        private_key: Crypto.encode(priv),
        bound_url: "https://site.example",
        chain_current: "t0"
      })

    %{link: link, sent: state, extra: extra}
  end

  defp sent(state), do: Agent.get(state, & &1)
  defp reload(link), do: PhoenixKit.RepoHelper.repo().get!(Link, link.uuid)
  defp app_items, do: for(%{source: "app"} = i <- Items.declared(), into: %{}, do: {i.key, i})

  test "host items are declared with source app; bad keys, duplicates and reports are dropped" do
    items = capture_log(fn -> send(self(), {:items, app_items()}) end)
    assert items =~ "twice"
    assert_received {:items, items}

    assert Map.keys(items) |> Enum.sort() ==
             ~w(app.devices app.hourly app.loud app.plain app.sign_in app.users)

    assert items["app.sign_in"].kind == :status
    assert items["app.sign_in"].source == "app"
    assert Items.host_status() == :ok
  end

  test "an item's manifest entry carries no notify field", %{link: link} do
    {:ok, link} = Items.set_enabled(link, "app.plain", true)
    {:ok, link} = Items.set_enabled(link, "core.failed_jobs", true)
    assert [_, _] = manifest = Items.manifest(link)
    refute Enum.any?(manifest, &Map.has_key?(&1, "notify"))
  end

  test "a host callback that raises sends the heartbeat alone: no manifest, values or tombstones",
       %{link: link, sent: sent} do
    {:ok, link} = Items.set_enabled(link, "app.plain", true)
    {:ok, link} = Items.set_enabled(link, "core.failed_jobs", true)
    {:ok, _} = CheckIn.run(link)
    [first] = sent(sent)
    assert Map.has_key?(first["items"], "app.plain")

    Application.put_env(:phoenix_kit, :console_items, Raising)

    log = capture_log(fn -> {:ok, _} = CheckIn.run(reload(link)) end)
    assert log =~ "console_items failed"
    [_, second] = sent(sent)
    refute Map.has_key?(second, "items")
    refute Map.has_key?(second, "manifest")
    refute Map.has_key?(second, "manifest_hash")
    assert {:error, {:raised, RuntimeError}} = Items.host_status()

    # What was sent is still remembered: no tombstone is waiting for app.plain.
    assert Map.has_key?(reload(link).settings["sent"], "app.plain")

    Application.put_env(:phoenix_kit, :console_items, Host)
    {:ok, _} = CheckIn.run(reload(link))
    [_, _, third] = sent(sent)
    assert Map.has_key?(third, "items")
    refute Enum.any?(third["items"], fn {_k, v} -> v == %{"tombstone" => true} end)
    assert Items.host_status() == :ok
  end

  test "a host module that can't be loaded counts as a failure, not as no items", %{
    link: link,
    sent: sent
  } do
    Application.put_env(:phoenix_kit, :console_items, NoSuchModule.Anywhere)

    capture_log(fn -> {:ok, _} = CheckIn.run(link) end)
    [body] = sent(sent)
    refute Map.has_key?(body, "items")
    assert Items.host_status() == {:error, :not_loaded}
  end

  test "a callback that answers anything but a list fails too: nothing is withdrawn", %{
    link: link,
    sent: sent
  } do
    {:ok, link} = Items.set_enabled(link, "app.plain", true)
    {:ok, _} = CheckIn.run(link)

    for mod <- [ErrorReturn, NilReturn] do
      Application.put_env(:phoenix_kit, :console_items, mod)
      capture_log(fn -> {:ok, _} = CheckIn.run(reload(link)) end)
      body = List.last(sent(sent))
      refute Map.has_key?(body, "items")
      refute Map.has_key?(body, "manifest")
      assert Items.host_status() == {:error, :not_a_list}
      assert Map.has_key?(reload(link).settings["sent"], "app.plain")
    end
  end

  test "console_items: false is no host items, like nil" do
    Application.put_env(:phoenix_kit, :console_items, false)
    refute Enum.any?(Items.declared(), &(&1.source == "app"))
    assert Items.host_status() == :ok
  end

  test "a module with the key app declares nothing" do
    :ok = PhoenixKit.ModuleRegistry.register(AppKeyed)
    on_exit(fn -> PhoenixKit.ModuleRegistry.unregister(AppKeyed) end)

    log = capture_log(fn -> send(self(), {:keys, Enum.map(Items.declared(), & &1.key)}) end)
    assert_received {:keys, keys}
    refute "app.squat" in keys
    assert log =~ "host application's"
  end

  test "the reply's capabilities are kept", %{link: link, extra: extra} do
    Agent.update(extra, &Map.put(&1, "capabilities", %{"items" => 1, "alerts" => 1, "x" => "no"}))
    {:ok, _} = CheckIn.run(link)
    assert Items.console_capabilities(reload(link)) == %{"items" => 1, "alerts" => 1}
  end
end
