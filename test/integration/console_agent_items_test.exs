defmodule PhoenixKit.Integration.ConsoleAgentItemsTest do
  @moduledoc """
  `PhoenixKit.ConsoleAgent.Items`: off by default, switched per link, collected when due,
  isolated, tombstoned when switched off, and the manifest sent until acknowledged.
  """
  use PhoenixKit.DataCase, async: false

  alias PhoenixKit.ConsoleAgent
  alias PhoenixKit.ConsoleAgent.{CheckIn, Crypto, Items, Link}

  defmodule Slow do
    def slow, do: Process.sleep(10_000)
    def boom, do: raise("no")
    def odd, do: {:not, :a, :number}

    def killed do
      spawn_link(fn -> exit(:boom) end)
      Process.sleep(1_000)
    end

    def odd_table, do: %{columns: ["Page"], rows: [["/", %{nested: 1}]]}
  end

  setup do
    {pub, priv} = Crypto.generate_key_pair()
    {:ok, state} = Agent.start_link(fn -> [] end)

    plug = fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      decoded = Jason.decode!(body)
      Agent.update(state, &(&1 ++ [decoded]))

      reply = %{
        "status" => "ok",
        "ack" => Crypto.hash(decoded["next"]),
        "next_delay" => 60,
        "manifest_ack" => decoded["manifest_hash"]
      }

      conn
      |> Plug.Conn.put_resp_content_type("application/json")
      |> Plug.Conn.send_resp(200, Jason.encode!(reply))
    end

    Application.put_env(:phoenix_kit, :console_agent_req_options, plug: plug)
    on_exit(fn -> Application.delete_env(:phoenix_kit, :console_agent_req_options) end)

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

    %{link: link, sent: state}
  end

  defp sent(state), do: Agent.get(state, & &1)
  defp reload(link), do: PhoenixKit.RepoHelper.repo().get!(Link, link.uuid)

  test "core declares its items; nothing is shared until switched on", %{link: link, sent: sent} do
    keys = Enum.map(Items.declared(), & &1.key)
    assert "core.versions" in keys
    assert "core.failed_jobs" in keys

    {:ok, _} = CheckIn.run(link)
    [body] = sent(sent)
    assert body["items"] == %{}
    assert body["manifest"] == []
  end

  test "an item switched on is collected and its manifest sent until acknowledged",
       %{link: link, sent: sent} do
    {:ok, _} = Items.set_enabled(link, "core.versions", true)
    {:ok, _} = Items.set_enabled(link, "core.users", true)

    {:ok, _} = CheckIn.run(reload(link))
    [first] = sent(sent)

    assert %{"kind" => "key_values", "data" => %{"pairs" => pairs}} =
             first["items"]["core.versions"]

    assert ["PhoenixKit", _] = hd(pairs)
    assert %{"kind" => "stat", "data" => %{"value" => n}} = first["items"]["core.users"]
    assert is_integer(n)

    assert [%{"key" => "core.users", "sensitivity" => "business"}, %{"key" => "core.versions"}] =
             first["manifest"]

    # Acknowledged: the manifest is not sent again, and the hourly versions aren't due yet
    # (users, a check-in item, is sent every time).
    {:ok, _} = CheckIn.run(reload(link))
    [_, second] = sent(sent)
    refute Map.has_key?(second, "manifest")
    assert second["manifest_hash"] == first["manifest_hash"]
    assert Map.keys(second["items"]) == ["core.users"]
  end

  test "switching off sends one tombstone, then nothing", %{link: link, sent: sent} do
    {:ok, _} = Items.set_enabled(link, "core.failed_jobs", true)
    {:ok, _} = CheckIn.run(reload(link))
    {:ok, _} = Items.set_enabled(reload(link), "core.failed_jobs", false)
    {:ok, _} = CheckIn.run(reload(link))
    {:ok, _} = CheckIn.run(reload(link))

    [_, tomb, after_tomb] = sent(sent)
    assert tomb["items"] == %{"core.failed_jobs" => %{"tombstone" => true}}
    assert after_tomb["items"] == %{}
  end

  test "an hourly item is due again after a restart, and not before an hour otherwise" do
    started = Items.started_at()
    now = System.system_time(:second)
    assert started <= now

    settings = fn sent ->
      %{"items" => %{"core.versions" => true}, "sent" => %{"core.versions" => sent}}
    end

    assert Map.has_key?(
             Items.collect_for(%Link{settings: settings.(started - 10)}),
             "core.versions"
           )

    refute Map.has_key?(Items.collect_for(%Link{settings: settings.(now)}), "core.versions")
  end

  test "the site details encode as named pairs" do
    [item] = Enum.filter(Items.declared(), &(&1.key == "core.site"))
    [{"core.site", encoded}] = Items.collect_all([item])
    assert encoded["attention"] == "ok"
    keys = Enum.map(encoded["data"]["pairs"], &hd/1)
    assert keys == ["name", "url", "logo_url", "time_zone", "registration"]
  end

  test "an unknown key can't be switched on", %{link: link} do
    assert Items.set_enabled(link, "evil.thing", true) == {:error, :unknown_item}
  end

  test "no more items are switched on than a console accepts", %{link: link} do
    full = Map.new(1..Items.max_enabled(), &{"x.item#{&1}", true})

    link =
      link
      |> Ecto.Changeset.change(settings: %{"items" => full})
      |> PhoenixKit.RepoHelper.repo().update!()

    assert Items.set_enabled(link, "core.versions", true) == {:error, :too_many_items}
    refute Items.enabled?(reload(link), "core.versions")

    # Switching off still works, and frees a place.
    {:ok, _} = Items.set_enabled(link, "x.item1", false)
    {:ok, _} = Items.set_enabled(reload(link), "core.versions", true)
    assert Items.enabled?(reload(link), "core.versions")
  end

  test "a slow, raising or odd collector is an error item, never a failed check-in" do
    items =
      [
        %{key: "x.slow", kind: :stat, title: "S", collect: {Slow, :slow}},
        %{key: "x.boom", kind: :stat, title: "B", collect: {Slow, :boom}},
        %{key: "x.odd", kind: :stat, title: "O", collect: {Slow, :odd}}
      ]
      |> Enum.flat_map(&Items.normalize(&1, "x"))

    results = items |> Items.collect_all(200) |> Map.new()

    assert results["x.slow"]["attention"] == "error"
    assert results["x.slow"]["error"] == "timeout"
    assert results["x.boom"]["attention"] == "error"
    assert results["x.boom"]["error"] =~ "RuntimeError"
    assert results["x.odd"]["error"] == "invalid value"
  end

  test "an item may take longer when it says so, up to 15 s" do
    [slow] =
      Items.normalize(
        %{key: "x.s", kind: :stat, title: "S", collect: {Slow, :odd}, timeout: 60_000},
        "x"
      )

    assert slow.timeout == 15_000
    [plain] = Items.normalize(%{key: "x.p", kind: :stat, title: "P", collect: {Slow, :odd}}, "x")
    assert plain.timeout == 3_000

    migrations = Enum.find(Items.declared(), &(&1.key == "core.migrations"))
    assert migrations.timeout == 10_000
  end

  test "values are shaped by kind" do
    [stat] = Items.normalize(%{key: "x.s", kind: :stat, title: "S", collect: {Slow, :odd}}, "x")

    assert %{"data" => %{"value" => 3}, "attention" => "warning"} =
             Items.encode(stat, {:ok, %{value: 3, attention: :warning}})

    [status] =
      Items.normalize(%{key: "x.t", kind: :status, title: "T", collect: {Slow, :odd}}, "x")

    assert %{"data" => %{"state" => "warning", "text" => "hm"}, "attention" => "warning"} =
             Items.encode(status, {:ok, {:warning, "hm"}})

    [table] = Items.normalize(%{key: "x.u", kind: :table, title: "U", collect: {Slow, :odd}}, "x")
    rows = for i <- 1..80, do: ["/p#{i}", i]
    %{"data" => data} = Items.encode(table, {:ok, %{columns: ["Page", "Views"], rows: rows}})
    assert length(data["rows"]) == 50

    [series] =
      Items.normalize(%{key: "x.v", kind: :series, title: "V", collect: {Slow, :odd}}, "x")

    %{"data" => data} =
      Items.encode(series, {:ok, %{points: [{~D[2026-12-01], 4}], window: "7d"}})

    assert data["points"] == [["2026-12-01", 4]]
  end

  test "the preview is what would be sent", %{link: link} do
    {:ok, link} = Items.set_enabled(link, "core.migrations", true)
    preview = Items.preview(link)
    assert %{"kind" => "status"} = preview["items"]["core.migrations"]
    assert [%{"key" => "core.migrations"}] = preview["manifest"]
    assert ConsoleAgent.current_link().uuid == link.uuid
  end

  test "a collector killed by a linked process, or with a value its kind can't encode, fails only itself" do
    items =
      [
        %{key: "x.killed", kind: :stat, title: "K", collect: {Slow, :killed}},
        %{key: "x.table", kind: :table, title: "T", collect: {Slow, :odd_table}},
        %{key: "x.fine", kind: :stat, title: "F", collect: {Slow, :odd}}
      ]
      |> Enum.flat_map(&Items.normalize(&1, "x"))

    results = items |> Items.collect_all(2_000) |> Map.new()
    assert results["x.killed"]["error"] == "crashed"
    assert results["x.table"]["error"] =~ "invalid value"
    assert Map.has_key?(results, "x.fine")
    assert Process.alive?(self())
  end

  test "a tombstone survives a lost reply, and an item switched on again is sent at once",
       %{link: link, sent: sent} do
    {:ok, _} = Items.set_enabled(link, "core.users", true)
    {:ok, _} = CheckIn.run(reload(link))

    # Switched off; the check-in carrying the tombstone loses its reply.
    {:ok, _} = Items.set_enabled(reload(link), "core.users", false)

    lost = fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      Agent.update(sent, &(&1 ++ [Jason.decode!(body)]))
      Plug.Conn.send_resp(conn, 502, "bad gateway")
    end

    {:error, _} = CheckIn.run(reload(link), req_options: [plug: lost])
    {:ok, _} = CheckIn.run(reload(link))

    [_, lost_one, retried] = sent(sent)
    assert lost_one["items"] == %{"core.users" => %{"tombstone" => true}}
    assert retried["items"] == %{"core.users" => %{"tombstone" => true}}
    assert reload(link).settings["off"] == []

    # On again: hourly, but sent at the next check-in.
    {:ok, _} = Items.set_enabled(reload(link), "core.users", true)
    {:ok, _} = CheckIn.run(reload(link))
    assert %{"kind" => "stat"} = List.last(sent(sent))["items"]["core.users"]
  end
end
