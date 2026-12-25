defmodule PhoenixKit.Integration.ConsoleAgentItemsTest do
  @moduledoc """
  `PhoenixKit.ConsoleAgent.Items`: off by default, switched per link, collected when due,
  isolated, tombstoned when switched off, and the manifest sent until acknowledged.
  """
  use PhoenixKit.DataCase, async: false

  alias PhoenixKit.ConsoleAgent
  alias PhoenixKit.ConsoleAgent.{CheckIn, Crypto, Items, Link}
  alias PhoenixKit.Utils.Json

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
    # What a test adds to the next replies (`deferred`, `limits`).
    {:ok, extra} = Agent.start_link(fn -> %{} end)

    plug = fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      decoded = JSON.decode!(body)
      Agent.update(state, &(&1 ++ [decoded]))

      reply = %{
        "status" => "ok",
        "ack" => Crypto.hash(decoded["next"]),
        "next_delay" => 60,
        "manifest_ack" => decoded["manifest_hash"]
      }

      reply = Map.merge(reply, Agent.get(extra, & &1))

      conn
      |> Plug.Conn.put_resp_content_type("application/json")
      |> Plug.Conn.send_resp(200, JSON.encode!(reply))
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

    %{link: link, sent: state, extra: extra}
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
      Agent.update(sent, &(&1 ++ [JSON.decode!(body)]))
      Plug.Conn.send_resp(conn, 502, "bad gateway")
    end

    {:error, _} = CheckIn.run(reload(link), req_options: [plug: lost])
    {:ok, _} = CheckIn.run(reload(link))

    [_, lost_one, retried] = sent(sent)
    assert lost_one["items"] == %{"core.users" => %{"tombstone" => true}}
    assert retried["items"] == %{"core.users" => %{"tombstone" => true}}
    assert reload(link).settings["off"] == []

    # On again: sent at the next check-in.
    {:ok, _} = Items.set_enabled(reload(link), "core.users", true)
    {:ok, _} = CheckIn.run(reload(link))
    assert %{"kind" => "stat"} = List.last(sent(sent))["items"]["core.users"]
  end

  test "an hourly item switched off and on between two check-ins is sent at the next one",
       %{link: link, sent: sent} do
    {:ok, _} = Items.set_enabled(link, "core.versions", true)
    {:ok, _} = CheckIn.run(reload(link))
    assert Map.has_key?(List.last(sent(sent))["items"], "core.versions")

    # Within the hour: not due, so not sent.
    {:ok, _} = CheckIn.run(reload(link))
    refute Map.has_key?(List.last(sent(sent))["items"] || %{}, "core.versions")

    # Off and on again with no check-in between (no tombstone delivered): due at once.
    {:ok, _} = Items.set_enabled(reload(link), "core.versions", false)
    {:ok, _} = Items.set_enabled(reload(link), "core.versions", true)
    {:ok, _} = CheckIn.run(reload(link))
    assert %{"kind" => _} = List.last(sent(sent))["items"]["core.versions"]
  end

  describe "limits and priority (open console, 2026-12-22)" do
    test "a key the console deferred is sent again next time, before its `every` is due",
         %{link: link, sent: sent, extra: extra} do
      {:ok, _} = Items.set_enabled(link, "core.versions", true)
      Agent.update(extra, fn _ -> %{"deferred" => ["core.versions"]} end)
      {:ok, _} = CheckIn.run(reload(link))
      assert reload(link).settings["deferred"] == ["core.versions"]
      refute Map.has_key?(reload(link).settings["sent"] || %{}, "core.versions")

      Agent.update(extra, fn _ -> %{} end)
      {:ok, _} = CheckIn.run(reload(link))
      [_, second] = sent(sent)
      assert Map.has_key?(second["items"], "core.versions")
      assert reload(link).settings["deferred"] == []

      # Delivered now: hourly, so not again yet.
      {:ok, _} = CheckIn.run(reload(link))
      [_, _, third] = sent(sent)
      refute Map.has_key?(third["items"], "core.versions")
    end

    test "the console's limits are kept and obeyed; what's over goes first next time",
         %{link: link, sent: sent, extra: extra} do
      for key <- ~w(core.users core.failed_jobs core.migrations),
          do: {:ok, _} = Items.set_enabled(reload(link), key, true)

      Agent.update(extra, fn _ -> %{"limits" => %{"items" => 12, "body" => 262_144, "x" => 5}} end)

      {:ok, _} = CheckIn.run(reload(link))
      assert reload(link).settings["limits"] == %{"items" => 12, "body" => 262_144}

      # Smaller than any console sends (it can't go below 10); set directly to see the cut.
      Agent.update(extra, fn _ -> %{} end)
      {:ok, _} = Items.update_settings(link.uuid, &Map.put(&1, "limits", %{"items" => 1}))

      {:ok, _} = CheckIn.run(reload(link))
      [_, second] = sent(sent)
      assert map_size(second["items"]) == 1
      [first_key] = Map.keys(second["items"])
      # Migrations (hourly) went with the first check-in; the two per-check-in items compete.
      [left] = reload(link).settings["deferred"]
      refute first_key == left

      {:ok, _} = CheckIn.run(reload(link))
      [_, _, third] = sent(sent)
      assert Map.keys(third["items"]) == [left]
    end

    test "a console can't raise the limits past the site's own ceiling", %{
      link: link,
      extra: extra
    } do
      Agent.update(extra, fn _ ->
        %{"limits" => %{"items" => 10_000_000, "body" => -1, "manifest" => 9_999}}
      end)

      {:ok, _} = CheckIn.run(link)

      assert Items.limits(reload(link)) == %{
               "items" => 1_000,
               "body" => 262_144,
               "manifest" => 1_000
             }

      # Nor starve it of everything.
      Agent.update(extra, fn _ -> %{"limits" => %{"items" => 1, "body" => 1, "manifest" => 1}} end)

      {:ok, _} = CheckIn.run(reload(link))
      assert Items.limits(reload(link)) == %{"items" => 10, "body" => 32_768, "manifest" => 50}
    end

    test "fit/3 orders deferred first, then priority, and stays in the byte budget" do
      link = %Link{settings: %{"deferred" => ["z.late"], "limits" => %{"items" => 3}}}
      value = %{"kind" => "stat", "data" => %{"value" => 1}}

      items =
        Map.new(~w(a.one core.users z.late b.two), &{&1, value})
        |> Map.put("gone", %{"tombstone" => true})

      {kept, left} = Items.fit(items, link, 100_000)
      assert Map.keys(kept) |> Enum.sort() == ~w(a.one core.users gone z.late)
      assert left == ["b.two"]

      {kept, left} = Items.fit(items, link, 120)
      assert Map.has_key?(kept, "gone")
      assert length(left) >= 2
    end

    test "fit/3 sends a value that could never fit as that item's error, not deferred for ever" do
      link = %Link{settings: %{}}
      huge = %{"kind" => "table", "data" => %{"rows" => [String.duplicate("x", 5_000)]}}
      small = %{"kind" => "stat", "data" => %{"value" => 1}}

      {kept, left} = Items.fit(%{"a.huge" => huge, "b.small" => small}, link, 1_000)

      assert left == []
      assert kept["b.small"] == small

      assert %{
               "kind" => "table",
               "attention" => "error",
               "error" => "the value is too large" <> _
             } =
               kept["a.huge"]
    end

    test "fit/3 defers, not replaces, a value that fits a check-in without this round's tombstones" do
      link = %Link{settings: %{}}
      value = %{"kind" => "stat", "data" => %{"value" => String.duplicate("x", 150)}}
      tombs = for i <- 1..5, into: %{}, do: {"gone.#{i}", %{"tombstone" => true}}

      {kept, left} = Items.fit(Map.put(tombs, "a.value", value), link, 300)

      assert left == ["a.value"]
      refute Map.has_key?(kept, "a.value")

      {kept, []} = Items.fit(%{"a.value" => value}, link, 300)
      assert kept["a.value"] == value
    end

    test "fit/4 defers a value that only misses the round carrying the manifest" do
      link = %Link{settings: %{}}
      value = %{"kind" => "table", "data" => %{"rows" => [String.duplicate("x", 500)]}}

      # 300 bytes this round (the manifest took the rest), 1,000 in an ordinary one.
      {kept, left} = Items.fit(%{"a.value" => value}, link, 300, 1_000)
      assert left == ["a.value"]
      assert kept == %{}

      # Larger than an ordinary check-in too: that item's error, as before.
      {kept, []} = Items.fit(%{"a.value" => value}, link, 300, 400)
      assert %{"attention" => "error"} = kept["a.value"]
    end

    test "a value that fits once the manifest is acknowledged waits for that check-in",
         %{link: link} do
      {:ok, _} = Items.set_enabled(link, "core.versions", true)
      link = reload(link)
      value = Items.preview(link)["items"]["core.versions"]
      value_size = byte_size(JSON.encode!(%{"core.versions" => value})) + 1
      # Larger than the error that would stand in for it, or the test shows nothing.
      assert value_size > 200

      manifest = Items.manifest(link)
      base = %{"site" => %{}}

      with_manifest =
        base
        |> Map.merge(%{
          "items" => %{},
          "manifest" => manifest,
          "manifest_hash" => Items.manifest_hash(manifest)
        })
        |> JSON.encode!()
        |> byte_size()

      # This round has 20 bytes too few for the value; a round without the manifest
      # has plenty.
      {:ok, _} =
        Items.update_settings(link.uuid, fn settings ->
          settings
          |> Map.delete("manifest_ack")
          |> Map.put("limits", %{"body" => 4 * 1024 + with_manifest + value_size - 20})
        end)

      body = Items.add_to_body(base, reload(link))
      assert Map.has_key?(body, "manifest")
      assert body["__left"] == ["core.versions"]
      assert body["items"] == %{}
    end

    test "core's items go ahead of a module's high-priority ones, whatever the keys" do
      none = MapSet.new()
      core = %{priority: :high, source: "core"}
      billing = %{priority: :high, source: "billing"}

      assert Items.order("core.users", core, none, %{}) <
               Items.order("billing.revenue", billing, none, %{})

      # A deferred key still goes before both.
      assert Items.order("z.late", nil, MapSet.new(["z.late"]), %{}) <
               Items.order("core.users", core, none, %{})
    end

    test "a declared text that JSON can't carry never reaches the manifest" do
      base = %{key: "m.x", kind: :stat, title: "X", collect: {Slow, :odd}}

      assert [%{description: nil, unit: nil}] =
               Items.normalize(Map.merge(base, %{description: {:t, "x"}, unit: 3}), "m")

      assert [%{title: title, description: description}] =
               Items.normalize(
                 Map.merge(base, %{title: "Caf" <> <<233>>, description: <<255>>}),
                 "m"
               )

      assert String.valid?(title) and String.valid?(description)
      assert {:ok, _} = Json.encode(%{"title" => title, "description" => description})

      assert Items.normalize(%{base | key: "m." <> <<255>>}, "m") == []
    end

    test "a refused manifest is forgotten as acknowledged, so the next check-in resends it",
         %{link: link, sent: sent, extra: extra} do
      {:ok, _} = Items.set_enabled(link, "core.users", true)
      {:ok, _} = CheckIn.run(reload(link))
      assert reload(link).settings["manifest_ack"]

      Agent.update(extra, fn _ -> %{"refused" => %{"manifest" => "needed"}} end)
      {:ok, _} = CheckIn.run(reload(link))
      refute Map.has_key?(reload(link).settings, "manifest_ack")

      Agent.update(extra, fn _ -> %{} end)
      {:ok, _} = CheckIn.run(reload(link))
      assert Map.has_key?(List.last(sent(sent)), "manifest")
    end

    test "a manifest over the console's body limit leaves only the heartbeat",
         %{link: link, sent: sent} do
      {:ok, _} = Items.set_enabled(link, "core.users", true)

      # Smaller than any console may set; written directly so the manifest can't fit.
      {:ok, _} =
        Items.update_settings(link.uuid, fn settings ->
          settings |> Map.delete("manifest_ack") |> Map.put("limits", %{"body" => 300})
        end)

      {:ok, _} = CheckIn.run(reload(link))
      body = List.last(sent(sent))
      refute Map.has_key?(body, "manifest")
      refute Map.has_key?(body, "items")
      assert body["site"]
    end

    test "a manifest with more entries than the console takes leaves only the heartbeat",
         %{link: link, sent: sent} do
      {:ok, _} = Items.set_enabled(link, "core.users", true)
      {:ok, _} = Items.set_enabled(link, "core.versions", true)

      # Below any floor, written directly: two entries are over it.
      {:ok, _} =
        Items.update_settings(link.uuid, fn settings ->
          settings |> Map.delete("manifest_ack") |> Map.put("limits", %{"manifest" => 1})
        end)

      {:ok, _} = CheckIn.run(reload(link))
      body = List.last(sent(sent))
      refute Map.has_key?(body, "manifest")
      refute Map.has_key?(body, "items")
    end

    test "a truncated deferred list keeps everything sent due", %{
      link: link,
      sent: sent,
      extra: extra
    } do
      {:ok, _} = Items.set_enabled(link, "core.users", true)
      Agent.update(extra, fn _ -> %{"deferred" => [], "deferred_truncated" => true} end)
      {:ok, _} = CheckIn.run(reload(link))
      assert Map.has_key?(List.last(sent(sent))["items"], "core.users")
      refute Map.has_key?(reload(link).settings["sent"] || %{}, "core.users")
      assert "core.users" in reload(link).settings["deferred"]
    end

    test "with room for one value a check-in, every due key gets its turn" do
      link = %Link{settings: %{"limits" => %{"items" => 1}}}
      value = %{"kind" => "stat", "data" => %{"value" => 1}}
      items = Map.new(~w(a.one b.two c.three), &{&1, value})

      {seen, _link} =
        Enum.reduce(1..6, {[], link}, fn round, {seen, link} ->
          {kept, left} = Items.fit(items, link, 100_000)
          [key] = Map.keys(kept)
          settings = link.settings
          sent = Map.put(settings["sent"] || %{}, key, round)

          {[key | seen],
           %{link | settings: Map.merge(settings, %{"sent" => sent, "deferred" => left})}}
        end)

      assert seen |> Enum.take(3) |> Enum.sort() == ~w(a.one b.two c.three)
      assert seen |> Enum.uniq() |> length() == 3
    end

    test "a value JSON can't carry goes as that item's error; the check-in still goes" do
      link = %Link{settings: %{}}
      bad = %{"kind" => "status", "v" => 1, "data" => %{"text" => <<255>>}}
      {kept, []} = Items.fit(%{"m.bad" => bad}, link, 100_000)
      assert %{"m.bad" => %{"attention" => "error", "error" => _}} = kept
      assert {:ok, _} = Json.encode(kept)
    end

    test "a held installation's heartbeat-only check-in keeps the deferred list",
         %{link: link} do
      {:ok, _} = Items.update_settings(link.uuid, &Map.put(&1, "deferred", ["core.versions"]))
      :ok = Items.after_ack(reload(link), %{"site" => %{}}, %{"status" => "ok"})
      assert reload(link).settings["deferred"] == ["core.versions"]
    end

    test "priority: core is high, a module's is what it says, anything else normal" do
      base = %{key: "m.x", kind: :stat, title: "X", collect: {Slow, :odd}}
      assert [%{priority: :low}] = Items.normalize(Map.put(base, :priority, :low), "m")
      assert [%{priority: :normal}] = Items.normalize(Map.put(base, :priority, :urgent), "m")
      assert [%{priority: :high}] = Items.normalize(Map.put(base, :priority, :low), "core")
    end

    test "at most 200 tombstones go in one check-in" do
      sent_keys = Map.new(1..250, &{"gone.k#{&1}", 1})
      items = Items.collect_for(%Link{settings: %{"sent" => sent_keys}})
      assert map_size(items) == 200
    end
  end
end
