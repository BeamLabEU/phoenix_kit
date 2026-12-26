defmodule PhoenixKit.Integration.ConsoleAgentNoticesTest do
  @moduledoc """
  Site-sent notices (`PhoenixKit.ConsoleAgent.notify/2`): validation, the per-link switch,
  the outbox, the cheap repeat path, delivery inside check-ins and the early check-in.
  """
  use PhoenixKit.DataCase, async: false

  import ExUnit.CaptureLog

  alias PhoenixKit.ConsoleAgent
  alias PhoenixKit.ConsoleAgent.{CheckIn, Crypto, Items, Link, Notices}

  setup do
    {pub, priv} = Crypto.generate_key_pair()
    {:ok, state} = Agent.start_link(fn -> [] end)
    # What the stub console adds to its reply: a function of the decoded body.
    {:ok, extra} = Agent.start_link(fn -> fn _body -> %{} end end)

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
            "capabilities" => %{"items" => 1, "notices" => 1}
          },
          Agent.get(extra, & &1).(decoded)
        )

      conn
      |> Plug.Conn.put_resp_content_type("application/json")
      |> Plug.Conn.send_resp(200, JSON.encode!(reply))
    end

    Application.put_env(:phoenix_kit, :console_agent_req_options, plug: plug)
    on_exit(fn -> Application.delete_env(:phoenix_kit, :console_agent_req_options) end)

    link =
      repo().insert!(%Link{
        console_url: "https://console.example",
        status: "active",
        console_link_id: "l-#{System.unique_integer([:positive])}",
        public_key: Crypto.encode(pub),
        key_id: Crypto.key_id(pub),
        private_key: Crypto.encode(priv),
        bound_url: "https://site.example",
        chain_current: "t0",
        settings: %{"notices" => true, "capabilities" => %{"items" => 1, "notices" => 1}}
      })

    %{link: link, sent: state, extra: extra}
  end

  defp repo, do: PhoenixKit.RepoHelper.repo()
  defp reload(link), do: repo().get!(Link, link.uuid)
  defp sent(state), do: Agent.get(state, & &1)
  defp outbox(link), do: Notices.waiting(reload(link))
  defp reply_with(extra, fun), do: Agent.update(extra, fn _ -> fun end)

  defp shelly(opts \\ []) do
    ConsoleAgent.notify(
      "shelly.signed_out",
      Keyword.merge(
        [
          level: :critical,
          title: "Shelly signed out all accounts",
          message: "Boilers can't be controlled."
        ],
        opts
      )
    )
  end

  describe "notify/2 and resolve/2" do
    test "a bad key, level or a missing title is invalid; console.* keys are the console's" do
      capture_log(fn ->
        assert {:error, :invalid} = ConsoleAgent.notify("Bad Key", title: "x")
        assert {:error, :invalid} = ConsoleAgent.notify("console.stale", title: "x")
        assert {:error, :invalid} = ConsoleAgent.notify("ok.key", title: "x", level: :loud)
        assert {:error, :invalid} = ConsoleAgent.notify("ok.key", message: "no title")
        assert {:error, :invalid} = ConsoleAgent.notify("ok.key", title: "   ")
        assert {:error, :invalid} = ConsoleAgent.notify(:atom_key, title: "x")
      end)
    end

    test "with no active or paused link: not_linked", %{link: link} do
      repo().delete!(link)
      assert {:error, :not_linked} = shelly()
    end

    test "off until the site admin switches it on: nothing is kept", %{link: link} do
      {:ok, _} = Notices.set_sharing(link, false)
      assert {:error, :not_shared} = shelly()
      assert outbox(link) == []
    end

    test "a console that answered without the capability gets none", %{link: link} do
      {:ok, _} = Items.update_settings(link.uuid, &Map.put(&1, "capabilities", %{"items" => 1}))
      assert {:error, :console_unsupported} = shelly()

      # Before any reply the capabilities are unknown: the notice waits.
      {:ok, _} = Items.update_settings(link.uuid, &Map.delete(&1, "capabilities"))
      assert :ok = shelly()
      assert [_] = outbox(link)
    end

    test "queues an event with id, seq and cleaned text", %{link: link} do
      assert :ok =
               ConsoleAgent.notify("shelly.signed_out",
                 level: :critical,
                 title: "Shelly\u202E signed\nout",
                 message: "Line one\r\nline two\n\n\n\nend\u0000"
               )

      assert [entry] = outbox(link)
      assert %{"key" => "shelly.signed_out", "state" => "open", "level" => "critical"} = entry
      assert entry["title"] == "Shelly signed out"
      assert entry["message"] == "Line one\nline two\n\nend"
      assert is_integer(entry["seq"]) and entry["seq"] > 0
      assert is_binary(entry["id"])
    end

    test "every control-like mark goes: tags, soft hyphens, fillers", %{link: link} do
      :ok = ConsoleAgent.notify("x.marks", title: "A\u00ADB\u034FC\u{E0041}D\u3164E")
      assert [%{"title" => "ABCDE"}] = outbox(link)
    end

    test "text is cut in code points, as the console's columns count them", %{link: link} do
      # One grapheme of 121 code points.
      capture_log(fn ->
        :ok = ConsoleAgent.notify("x.marks", title: "a" <> String.duplicate("\u0301", 120))
      end)

      assert [%{"title" => title}] = outbox(link)
      assert length(String.codepoints(title)) == 120
    end

    test "a restored database, whose counter went back, still numbers above the old notices",
         %{link: link} do
      :ok = shelly()
      [%{"seq" => first}] = outbox(link)

      # The counter as an older backup holds it.
      {:ok, _} =
        Items.update_settings(
          link.uuid,
          &(&1 |> Map.put("notice_seq", 0) |> Map.put("outbox", []))
        )

      :ok = shelly(message: "After the restore")
      [%{"seq" => second}] = outbox(link)
      assert second > first
    end

    test "long text is cut with a warning" do
      log =
        capture_log(fn ->
          assert :ok =
                   ConsoleAgent.notify("x.long",
                     title: String.duplicate("t", 200),
                     message: String.duplicate("m", 2_000)
                   )
        end)

      assert log =~ "cut to 120"
      [entry] = outbox(ConsoleAgent.current_link())
      assert String.length(entry["title"]) == 120
      assert String.length(entry["message"]) == 1_000
    end

    test "a repeat of the same notice writes nothing", %{link: link} do
      assert :ok = shelly()
      before = reload(link)
      assert :ok = shelly()
      assert :ok = shelly()
      after_ = reload(link)
      assert after_.settings == before.settings
      assert after_.updated_at == before.updated_at
    end

    test "a newer open of a waiting key takes its place; an open and a resolve both wait", %{
      link: link
    } do
      :ok = shelly()
      [%{"seq" => one}] = outbox(link)
      :ok = shelly(message: "Still signed out, 3 boilers affected.")

      assert [%{"seq" => two, "message" => "Still signed out, 3 boilers affected."}] =
               outbox(link)

      assert two > one

      :ok = ConsoleAgent.resolve("shelly.signed_out", message: "Signed in again.")

      assert [%{"state" => "open"}, %{"state" => "resolved", "seq" => three}] = outbox(link)
      assert three > two
      refute Map.has_key?(List.last(outbox(link)), "title")
    end

    test "a resolve of a key never opened, or already resolved, sends nothing", %{link: link} do
      assert :ok = ConsoleAgent.resolve("never.opened")
      assert outbox(link) == []

      :ok = shelly()
      :ok = ConsoleAgent.resolve("shelly.signed_out")
      :ok = ConsoleAgent.resolve("shelly.signed_out")
      assert length(outbox(link)) == 2
    end

    test "at most 50 wait, with 10 more places for resolves", %{link: link} do
      for n <- 1..50, do: :ok = ConsoleAgent.notify("k.#{n}", title: "N #{n}")
      assert {:error, :outbox_full} = ConsoleAgent.notify("k.51", title: "One too many")
      assert :ok = ConsoleAgent.resolve("k.1")
      assert length(outbox(link)) == 51
    end

    test "a resolve has room in bytes too, past an outbox full of long notices", %{link: link} do
      long = String.duplicate("é", 1_000)

      Enum.reduce_while(1..50, nil, fn n, _ ->
        case ConsoleAgent.notify("k.#{n}", title: "N #{n}", message: long) do
          :ok -> {:cont, nil}
          {:error, :outbox_full} -> {:halt, nil}
        end
      end)

      assert {:error, :outbox_full} = ConsoleAgent.notify("k.extra", title: "x", message: long)
      assert :ok = ConsoleAgent.resolve("k.1", message: long)
      assert List.last(outbox(link))["state"] == "resolved"
    end

    test "a discarded resolve leaves its key unknown: the next resolve goes", %{
      link: link,
      extra: extra
    } do
      reply_with(extra, fn body ->
        %{"notices_ack" => Enum.map(body["notices"] || [], & &1["id"])}
      end)

      :ok = shelly()
      {:ok, _} = CheckIn.run(reload(link))
      assert outbox(link) == []

      :ok = ConsoleAgent.resolve("shelly.signed_out")
      {:ok, _} = Notices.discard(reload(link))
      assert outbox(link) == []

      :ok = ConsoleAgent.resolve("shelly.signed_out")
      assert [%{"state" => "resolved"}] = outbox(link)
    end

    test "a paused link keeps notices waiting", %{link: link} do
      link |> Ecto.Changeset.change(status: "paused") |> repo().update!()
      assert :ok = shelly()
      assert [_] = outbox(link)
    end
  end

  describe "delivery inside check-ins" do
    test "check-ins advertise notices and carry the waiting ones; acked ones leave", %{
      link: link,
      sent: sent,
      extra: extra
    } do
      :ok = shelly()
      :ok = ConsoleAgent.notify("boilers.offline", level: :warning, title: "2 boilers offline")
      [a, b] = outbox(link)

      # The console stores the first only (it defers the second).
      reply_with(extra, fn _ -> %{"notices_ack" => [a["id"], "not-sent-id"]} end)
      {:ok, _} = CheckIn.run(reload(link))

      [body] = sent(sent)
      assert body["capabilities"]["notices"] == 1
      assert Enum.map(body["notices"], & &1["id"]) == [a["id"], b["id"]]
      assert [^b] = outbox(link)
      assert Notices.delivered(reload(link)) == 1

      # Delivered and unchanged: still a no-op.
      before = reload(link).settings
      :ok = shelly()
      assert reload(link).settings == before
    end

    test "an acknowledged reply with no capabilities stops notices going", %{
      link: link,
      sent: sent,
      extra: extra
    } do
      reply_with(extra, fn _ -> %{"capabilities" => nil} end)
      {:ok, _} = CheckIn.run(reload(link))
      refute Notices.supported?(reload(link))

      # An older console: answered, and named nothing it can do. Said, not queued.
      assert Notices.unsupported?(reload(link))
      assert {:error, :console_unsupported} = shelly()
      {:ok, _} = CheckIn.run(reload(link))
      refute Map.has_key?(List.last(sent(sent)), "notices")
    end

    test "a reply without notices_ack (an old console, a failure) removes nothing", %{
      link: link
    } do
      :ok = shelly()
      {:ok, _} = CheckIn.run(reload(link))
      assert [_] = outbox(link)
    end

    test "a refused notice leaves, is logged, and its key may be sent again", %{
      link: link,
      extra: extra
    } do
      :ok = shelly()
      [a] = outbox(link)
      reply_with(extra, fn _ -> %{"notices_refused" => %{a["id"] => "blocked"}} end)
      {:ok, _} = CheckIn.run(reload(link))

      assert outbox(link) == []

      assert [%{"key" => "shelly.signed_out", "reason" => "blocked"}] =
               Notices.refused(reload(link))

      assert Notices.delivered(reload(link)) == 0

      assert :ok = shelly()
      assert [_] = outbox(link)
    end

    test "a refused resolve leaves its key unknown: the next resolve goes", %{
      link: link,
      extra: extra
    } do
      reply_with(extra, fn body ->
        %{"notices_ack" => Enum.map(body["notices"] || [], & &1["id"])}
      end)

      :ok = shelly()
      {:ok, _} = CheckIn.run(reload(link))

      :ok = ConsoleAgent.resolve("shelly.signed_out")
      [r] = outbox(link)
      reply_with(extra, fn _ -> %{"notices_refused" => %{r["id"] => "blocked"}} end)
      {:ok, _} = CheckIn.run(reload(link))
      assert outbox(link) == []

      :ok = ConsoleAgent.resolve("shelly.signed_out")
      assert [%{"state" => "resolved"}] = outbox(link)
    end

    test "a refusal of a notice replaced meanwhile counts nothing delivered", %{
      link: link,
      extra: extra
    } do
      :ok = shelly()
      [a] = outbox(link)

      reply_with(extra, fn _ ->
        :ok = shelly(message: "Newer words")
        %{"notices_refused" => %{a["id"] => "invalid"}}
      end)

      {:ok, _} = CheckIn.run(reload(link))
      assert Notices.delivered(reload(link)) == 0
    end

    test "a notice queued while a check-in carried the old one survives its ack", %{
      link: link,
      extra: extra
    } do
      :ok = shelly()
      [a] = outbox(link)

      # While the console answers, the site's code updates the notice.
      reply_with(extra, fn _ ->
        :ok = shelly(message: "Newer words")
        %{"notices_ack" => [a["id"]]}
      end)

      {:ok, _} = CheckIn.run(reload(link))
      assert [%{"message" => "Newer words"}] = outbox(link)
    end

    test "nothing goes while notices are off, the console lacks them, or the link is held", %{
      link: link,
      sent: sent
    } do
      :ok = shelly()
      {:ok, _} = Notices.set_sharing(link, false)
      {:ok, _} = CheckIn.run(reload(link))
      refute Map.has_key?(List.last(sent(sent)), "notices")

      {:ok, _} = Notices.set_sharing(link, true)
      reload(link) |> Ecto.Changeset.change(last_reply_status: "quarantined") |> repo().update!()
      _ = CheckIn.run(reload(link))
      refute Map.has_key?(List.last(sent(sent)), "notices")
    end

    test "at most 20 notices go in one check-in, oldest first", %{link: link, sent: sent} do
      for n <- 1..25, do: :ok = ConsoleAgent.notify("k.#{n}", title: "N #{n}")
      {:ok, _} = CheckIn.run(reload(link))
      [body] = sent(sent)
      assert length(body["notices"]) == 20
      assert hd(body["notices"])["key"] == "k.1"
    end

    test "notices the console keeps putting off never hold back newer ones", %{
      link: link,
      sent: sent
    } do
      for n <- 1..21, do: :ok = ConsoleAgent.notify("k.#{n}", title: "N #{n}")

      # The console takes none (over its limits): the next check-in leads with the one
      # never carried, and then no early check-in is due.
      {:ok, _} = CheckIn.run(reload(link))
      {:ok, _} = CheckIn.run(reload(link))
      [_, second] = sent(sent)
      assert hd(second["notices"])["key"] == "k.21"
      refute Notices.early?(reload(link))
    end
  end

  describe "the early check-in" do
    test "a new notice brings the next check-in forward to 15 s after the last", %{link: link} do
      now = ConsoleAgent.now()

      link
      |> Ecto.Changeset.change(
        last_check_in_at: DateTime.add(now, -5),
        next_due_at: DateTime.add(now, 55)
      )
      |> repo().update!()

      :ok = shelly()
      due = reload(link).next_due_at
      assert DateTime.diff(due, now) in 9..11
    end

    test "not on a link backing off after failures, nor once the check-in carried it", %{
      link: link
    } do
      later = DateTime.add(ConsoleAgent.now(), 120)

      link
      |> Ecto.Changeset.change(failures: 2, next_due_at: later)
      |> repo().update!()

      :ok = shelly()
      assert reload(link).next_due_at == later

      link |> reload() |> Ecto.Changeset.change(failures: 0) |> repo().update!()
      {:ok, _} = CheckIn.run(reload(link))
      refute Notices.early?(reload(link))
    end
  end
end
