defmodule PhoenixKit.Integration.ConsoleAgentTest do
  @moduledoc """
  `PhoenixKit.ConsoleAgent`: linking, check-ins and their scheduling, against a fake
  console (a Req plug) that verifies every signature the way a real one does.
  """
  use PhoenixKit.DataCase, async: false
  use Oban.Testing, repo: PhoenixKit.Test.Repo

  import Ecto.Query

  alias PhoenixKit.ConsoleAgent

  alias PhoenixKit.ConsoleAgent.{
    CheckIn,
    CheckInWorker,
    Crypto,
    Envelope,
    Items,
    Link,
    Live,
    WatchdogWorker
  }

  alias PhoenixKit.Integrations.Encryption
  alias PhoenixKit.Integrations.KeyRotation
  alias PhoenixKit.Users.Auth

  @console "https://console.example"

  # ---------------------------------------------------------------------------
  # A fake console: answers what the test tells it, records every request after
  # checking its signature with the key the site sent (exchange) or holds (check-in).
  # ---------------------------------------------------------------------------

  setup do
    start_supervised!(
      {Oban, name: Oban, repo: PhoenixKit.Test.Repo, testing: :manual, queues: [], plugins: []}
    )

    {console_pub, _console_priv} = Crypto.generate_key_pair()
    {:ok, state} = Agent.start_link(fn -> %{requests: [], replies: []} end)

    test_pid = self()

    plug = fn
      # The probe before linking asks whether a console answers.
      %Plug.Conn{method: "GET"} = conn ->
        conn
        |> Plug.Conn.put_resp_content_type("application/json")
        |> Plug.Conn.send_resp(200, ~s({"console":"phoenix_kit_console","protocols":[1]}))

      conn ->
        {:ok, body, conn} = Plug.Conn.read_body(conn)
        {:ok, env} = Envelope.read(conn)
        decoded = JSON.decode!(body)

        key =
          case env.type do
            "link_exchange" -> decoded["public_key"]
            _ -> Agent.get(state, & &1[:site_key])
          end

        verified =
          Envelope.verify(conn, body, ConsoleAgent.decode!(key), env.type,
            host: "console.example"
          )

        Agent.update(state, fn s ->
          %{
            s
            | requests:
                s.requests ++
                  [%{type: env.type, body: decoded, env: env, ok?: match?({:ok, _}, verified)}]
          }
        end)

        send(test_pid, {:console_request, env.type, decoded})

        {status, reply} =
          Agent.get_and_update(state, fn
            %{replies: [next | rest]} = s -> {next, %{s | replies: rest}}
            s -> {{200, default_reply(env.type, decoded, console_pub)}, s}
          end)

        reply = if is_function(reply, 1), do: reply.(decoded), else: reply

        conn
        |> Plug.Conn.put_resp_content_type("application/json")
        |> Plug.Conn.send_resp(
          status,
          if(is_binary(reply), do: reply, else: JSON.encode!(reply))
        )
    end

    Application.put_env(:phoenix_kit, :console_agent_req_options, plug: plug)
    on_exit(fn -> Application.delete_env(:phoenix_kit, :console_agent_req_options) end)

    user = user_fixture()
    %{state: state, user: user, console_pub: console_pub}
  end

  defp default_reply("link_exchange", _body, console_pub) do
    %{
      "status" => "ok",
      "site_id" => "site-1",
      "link_id" => "link-1",
      "console_public_key" => Crypto.encode(console_pub),
      "console_name" => "Test Console",
      "org_name" => "Acme"
    }
  end

  defp default_reply("check_in", body, _pub),
    do: %{"status" => "ok", "ack" => Crypto.hash(body["next"]), "next_delay" => 120}

  defp default_reply(_type, _body, _pub), do: %{"status" => "ok"}

  defp reply_next(state, status, reply),
    do: Agent.update(state, &%{&1 | replies: &1.replies ++ [{status, reply}]})

  defp requests(state), do: Agent.get(state, & &1.requests)

  defp user_fixture do
    email = "console-#{System.unique_integer([:positive])}@example.com"
    {:ok, user} = Auth.register_user(%{"email" => email, "password" => "a-long-password-123"})
    user
  end

  # Links the site all the way to `active` through the real flow.
  defp linked!(state, user) do
    {:ok, _link, url} =
      ConsoleAgent.start_linking(@console, user, site_url: "https://site.example", name: "Site")

    state_param =
      url |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query() |> Map.fetch!("state")

    {:ok, link} = ConsoleAgent.complete_linking(state_param, "the-code", user)
    Agent.update(state, &Map.put(&1, :site_key, link.public_key))
    {:ok, link} = ConsoleAgent.confirm_linking(link)
    link
  end

  describe "Crypto and Envelope" do
    test "a signature covers type, host, path and body; a changed one fails" do
      {pub, priv} = Crypto.generate_key_pair()
      body = ~s({"a":1})

      headers =
        Envelope.sign_headers(
          type: "check_in",
          method: "POST",
          url: "https://c.example/console/api/v1/check-in",
          link_id: "L",
          public_key: pub,
          private_key: priv,
          body: body
        )

      conn = fn path, host ->
        Enum.reduce(headers, Plug.Test.conn(:post, path, ""), fn {k, v}, c ->
          Plug.Conn.put_req_header(c, k, v)
        end)
        |> Map.put(:host, host)
      end

      assert {:ok, %{link: "L"}} =
               Envelope.verify(
                 conn.("/console/api/v1/check-in", "c.example"),
                 body,
                 pub,
                 "check_in"
               )

      assert {:error, :bad_signature} =
               Envelope.verify(
                 conn.("/console/api/v1/check-in", "c.example"),
                 ~s({"a":2}),
                 pub,
                 "check_in"
               )

      assert {:error, :bad_signature} =
               Envelope.verify(conn.("/console/api/v1/other", "c.example"), body, pub, "check_in")

      assert {:error, :bad_signature} =
               Envelope.verify(
                 conn.("/console/api/v1/check-in", "evil.example"),
                 body,
                 pub,
                 "check_in"
               )

      assert {:error, :wrong_type} =
               Envelope.verify(conn.("/console/api/v1/check-in", "c.example"), body, pub, "wake")

      {other_pub, _} = Crypto.generate_key_pair()

      assert {:error, :wrong_key} =
               Envelope.verify(
                 conn.("/console/api/v1/check-in", "c.example"),
                 body,
                 other_pub,
                 "check_in"
               )

      assert {:error, :stale} =
               Envelope.verify(
                 conn.("/console/api/v1/check-in", "c.example"),
                 body,
                 pub,
                 "check_in",
                 now: System.system_time(:second) + 120
               )
    end

    test "console URLs: https, or http for loopback only" do
      assert ConsoleAgent.normalize_console_url("phoenixkit.eu") == {:ok, "https://phoenixkit.eu"}

      assert ConsoleAgent.normalize_console_url("https://X.example:443/path") ==
               {:ok, "https://x.example"}

      assert ConsoleAgent.normalize_console_url("http://localhost:4000") ==
               {:ok, "http://localhost:4000"}

      assert ConsoleAgent.normalize_console_url("http://console.example") ==
               {:error, :invalid_url}

      assert ConsoleAgent.normalize_console_url("ftp://x") == {:error, :invalid_url}
      assert ConsoleAgent.normalize_console_url("not a url") == {:error, :invalid_url}

      assert ConsoleAgent.normalize_console_url("https://console.example:99999") ==
               {:error, :invalid_url}

      assert ConsoleAgent.normalize_console_url("https://console.example:0") ==
               {:error, :invalid_url}

      assert ConsoleAgent.normalize_console_url("https://user:pass@console.example") ==
               {:error, :invalid_url}

      assert ConsoleAgent.normalize_console_url("https://bad\r\nhost") == {:error, :invalid_url}
      assert ConsoleAgent.normalize_console_url("") == {:error, :invalid_url}
    end
  end

  describe "linking" do
    test "no console at the address: refused before anything is written", %{user: user} do
      Application.put_env(:phoenix_kit, :console_agent_req_options,
        plug: fn conn -> Plug.Conn.send_resp(conn, 404, "Not Found") end
      )

      assert {:error, :no_console} =
               ConsoleAgent.start_linking(@console, user, site_url: "https://site.example")

      assert repo().aggregate(Link, :count) == 0
    end

    test "start → console → callback → confirm activates with an empty presented token", %{
      state: state,
      user: user
    } do
      {:ok, link, url} =
        ConsoleAgent.start_linking(@console, user, site_url: "https://site.example", name: "Site")

      assert link.status == "enrolling"

      assert Encryption.encrypted?(link.private_key) or
               Encryption.status() not in [:dedicated, :legacy_secret_key_base]

      uri = URI.parse(url)
      assert "#{uri.scheme}://#{uri.host}" == @console
      assert uri.path == "/console/link"
      q = URI.decode_query(uri.query)
      assert q["public_key"] == link.public_key
      assert q["site_url"] == "https://site.example"
      refute q["state"] == link.state_hash
      assert Crypto.hash(q["state"]) == link.state_hash

      {:ok, link} = ConsoleAgent.complete_linking(q["state"], "the-code", user)
      assert link.status == "awaiting_confirmation"
      assert link.console_link_id == "link-1"
      assert link.org_name == "Acme"
      assert link.state_hash == nil

      [exchange] = requests(state)
      assert exchange.type == "link_exchange"
      assert exchange.ok?
      assert exchange.body["code"] == "the-code"

      Agent.update(state, &Map.put(&1, :site_key, link.public_key))
      {:ok, link} = ConsoleAgent.confirm_linking(link)
      assert link.status == "active"
      assert link.last_reply_status == "ok"

      [_, check_in] = requests(state)
      assert check_in.ok?
      assert check_in.env.link == "link-1"
      assert check_in.body["presented"] == ""
      assert link.chain_current == check_in.body["next"]
      assert link.chain_next == nil

      # The next check-in is scheduled for the console's delay.
      assert [%Oban.Job{}] = all_enqueued(worker: CheckInWorker)
    end

    test "the state is single use, bound to the admin who started, and expires", %{user: user} do
      other = user_fixture()

      {:ok, _link, url} =
        ConsoleAgent.start_linking(@console, user, site_url: "https://site.example")

      st = url |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query() |> Map.fetch!("state")

      assert ConsoleAgent.complete_linking(st, "c", other) == {:error, :other_user}
      assert ConsoleAgent.complete_linking("nope", "c", user) == {:error, :unknown_state}

      repo().update_all(Link, set: [state_expires_at: DateTime.add(DateTime.utc_now(), -1)])
      assert ConsoleAgent.complete_linking(st, "c", user) == {:error, :expired}
    end

    test "a console refusing the exchange leaves the link enrolling", %{state: state, user: user} do
      reply_next(state, 400, %{"status" => "error", "reason" => "expired_code"})

      {:ok, _link, url} =
        ConsoleAgent.start_linking(@console, user, site_url: "https://site.example")

      st = url |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query() |> Map.fetch!("state")

      assert ConsoleAgent.complete_linking(st, "c", user) ==
               {:error, {:console_refused, "expired_code"}}

      assert [%Link{status: "enrolling"}] = ConsoleAgent.list_links()
    end

    test "starting again replaces an unfinished enrolment", %{user: user} do
      {:ok, _l1, _} = ConsoleAgent.start_linking(@console, user, site_url: "https://site.example")
      {:ok, l2, _} = ConsoleAgent.start_linking(@console, user, site_url: "https://site.example")
      assert [%Link{uuid: uuid}] = ConsoleAgent.list_links()
      assert uuid == l2.uuid
    end
  end

  describe "check-ins" do
    test "an acknowledged check-in moves the token on and follows the console's delay", %{
      state: state,
      user: user
    } do
      link = linked!(state, user)
      {:ok, link2} = CheckIn.run(link)

      [_, first, second] = requests(state)
      assert second.body["presented"] == first.body["next"]
      refute second.body["next"] == first.body["next"]
      assert link2.chain_current == second.body["next"]

      due = DateTime.diff(link2.next_due_at, DateTime.utc_now())
      assert due in 115..121
    end

    test "a lost reply resends the same pair", %{state: state, user: user} do
      link = linked!(state, user)
      reply_next(state, 502, "<html>bad gateway</html>")

      assert {:error, {:http_status, 502}} = CheckIn.run(link)
      link = repo().get!(Link, link.uuid)
      assert link.failures == 1
      assert link.status == "active"

      {:ok, _} = CheckIn.run(link)
      [_, _, lost, retry] = requests(state)
      assert lost.body["presented"] == retry.body["presented"]
      assert lost.body["next"] == retry.body["next"]
    end

    test "an ack for another token is not an ack", %{state: state, user: user} do
      link = linked!(state, user)
      reply_next(state, 200, %{"status" => "ok", "ack" => Crypto.hash("something else")})
      assert {:error, :no_ack} = CheckIn.run(link)
      assert repo().get!(Link, link.uuid).chain_current == link.chain_current
    end

    test "401, 403 and error pages never unlink; only a structured revoked pauses", %{
      state: state,
      user: user
    } do
      link = linked!(state, user)

      for status <- [401, 403, 404, 500] do
        reply_next(state, status, "nope")
        assert {:error, {:http_status, ^status}} = CheckIn.run(repo().get!(Link, link.uuid))
        assert %Link{status: "active"} = repo().get!(Link, link.uuid)
      end

      reply_next(state, 410, %{"status" => "revoked", "link_id" => "link-1"})
      assert {:error, :revoked} = CheckIn.run(repo().get!(Link, link.uuid))
      link = repo().get!(Link, link.uuid)
      assert link.status == "paused"
      assert link.last_reply_status == "revoked"
      assert link.private_key
    end

    test "forked and quarantined are recorded; check-ins go on", %{state: state, user: user} do
      link = linked!(state, user)
      reply_next(state, 409, %{"status" => "forked", "next_delay" => 300})
      assert {:error, :forked} = CheckIn.run(link)
      link = repo().get!(Link, link.uuid)
      assert link.status == "active"
      assert link.last_reply_status == "forked"

      reply_next(state, 409, %{"status" => "quarantined"})
      assert {:error, :quarantined} = CheckIn.run(link)
      assert repo().get!(Link, link.uuid).last_reply_status == "quarantined"
    end

    test "back-off grows to 5 minutes; a proposed delay is clamped" do
      assert CheckIn.backoff(1) in 31..36
      assert CheckIn.backoff(20) in 301..360
      assert CheckIn.clamp(1) == 30
      assert CheckIn.clamp(99_999) == 3600
      assert CheckIn.clamp("60") == 60
    end

    test "an unreadable key stops the check-in and says so", %{state: state, user: user} do
      link = linked!(state, user)

      link
      |> Ecto.Changeset.change(private_key: "enc:v1:garbage")
      |> repo().update!()

      assert {:error, :key_unreadable} = CheckIn.run(repo().get!(Link, link.uuid))
      assert repo().get!(Link, link.uuid).last_error == "key_unreadable"
    end
  end

  describe "scheduling" do
    test "the lease lets one check-in run at a time; a duplicate job does nothing", %{
      state: state,
      user: user
    } do
      link = linked!(state, user)

      repo().update_all(from(l in Link, where: l.uuid == ^link.uuid),
        set: [next_due_at: DateTime.utc_now()]
      )

      assert %Link{} = CheckInWorker.take_lease(link.uuid)
      assert CheckInWorker.take_lease(link.uuid) == nil
    end

    test "a job runs the check-in and schedules exactly one successor", %{
      state: state,
      user: user
    } do
      link = linked!(state, user)

      repo().update_all(from(l in Link, where: l.uuid == ^link.uuid),
        set: [next_due_at: DateTime.utc_now()]
      )

      before = length(requests(state))

      assert :ok = perform_job(CheckInWorker, %{"link_uuid" => link.uuid})
      assert length(requests(state)) == before + 1
      assert [_] = all_enqueued(worker: CheckInWorker)
      assert repo().get!(Link, link.uuid).lease_until == nil
    end

    test "a job that runs early checks nothing in", %{state: state, user: user} do
      link = linked!(state, user)
      before = length(requests(state))
      assert :ok = perform_job(CheckInWorker, %{"link_uuid" => link.uuid})
      assert length(requests(state)) == before
    end

    test "the watchdog restarts an overdue link and leaves a healthy one", %{
      state: state,
      user: user
    } do
      link = linked!(state, user)
      assert :ok = perform_job(WatchdogWorker, %{})
      assert repo().get!(Link, link.uuid).next_due_at == link.next_due_at

      repo().update_all(from(l in Link, where: l.uuid == ^link.uuid),
        set: [next_due_at: DateTime.add(DateTime.utc_now(), -3 * 3600)]
      )

      assert :ok = perform_job(WatchdogWorker, %{})
      assert DateTime.diff(repo().get!(Link, link.uuid).next_due_at, DateTime.utc_now()) <= 1
    end

    test "resuming moves the link's waiting job to now, not to its old time", %{
      state: state,
      user: user
    } do
      link = linked!(state, user)

      # Linking scheduled the next check-in at the console's delay (120 s).
      assert [%Oban.Job{scheduled_at: old_at}] = all_enqueued(worker: CheckInWorker)
      assert DateTime.diff(old_at, DateTime.utc_now()) > 60

      {:ok, link} = ConsoleAgent.pause(link)
      {:ok, _link} = ConsoleAgent.resume(link)

      assert [%Oban.Job{scheduled_at: at}] = all_enqueued(worker: CheckInWorker)
      assert DateTime.diff(at, DateTime.utc_now()) <= 1
    end

    test "a paused link is not checked in", %{state: state, user: user} do
      link = linked!(state, user)
      {:ok, link} = ConsoleAgent.pause(link)
      assert {:error, :not_active} = CheckIn.run(link)
      assert CheckInWorker.take_lease(link.uuid) == nil
    end
  end

  describe "forgetting and key rotation" do
    test "forget tells the console (signed) and deletes the key", %{state: state, user: user} do
      link = linked!(state, user)
      :ok = ConsoleAgent.forget(link)
      assert List.last(requests(state)).type == "unlink"
      assert List.last(requests(state)).ok?
      assert ConsoleAgent.list_links() == []

      # The notice carries the chain tokens the deleted row held.
      unlink = List.last(requests(state)).body
      assert unlink["protocol_version"] == 1
      assert unlink["presented"] == (link.chain_current || "")
      assert Map.has_key?(unlink, "next")

      # Repeating forget on a deleted link sends no duplicate unlink notice.
      count = length(requests(state))
      :ok = ConsoleAgent.forget(link)
      assert length(requests(state)) == count
    end

    test "the unlink notice takes the tokens from the row, not a stale struct", %{
      state: state,
      user: user
    } do
      stale = linked!(state, user)
      {:ok, moved} = CheckIn.run(stale)
      refute moved.chain_current == stale.chain_current

      # A check-in in flight: its next token is committed before the send.
      repo().update_all(from(l in Link, where: l.uuid == ^moved.uuid),
        set: [chain_next: "in-flight-next"]
      )

      :ok = ConsoleAgent.forget(stale)
      unlink = List.last(requests(state))
      assert unlink.type == "unlink"
      assert unlink.body["presented"] == moved.chain_current
      assert unlink.body["next"] == "in-flight-next"
    end

    test "check-ins advertise that unlink notices carry the tokens", %{state: state, user: user} do
      link = linked!(state, user)
      {:ok, _} = CheckIn.run(link)
      check_in = Enum.find(requests(state), &(&1.type == "check_in"))
      assert check_in.body["capabilities"]["unlink_token"] == 1
    end

    test "KeyRotation re-encrypts the link's private key", %{state: state, user: user} do
      original = Application.get_env(:phoenix_kit, :integrations_encryption_key)
      original_skb = Application.get_env(:phoenix_kit, :secret_key_base)
      Application.delete_env(:phoenix_kit, :integrations_encryption_key)
      Application.put_env(:phoenix_kit, :secret_key_base, "current-secret-under-test")

      on_exit(fn ->
        if original,
          do: Application.put_env(:phoenix_kit, :integrations_encryption_key, original),
          else: Application.delete_env(:phoenix_kit, :integrations_encryption_key)

        if original_skb,
          do: Application.put_env(:phoenix_kit, :secret_key_base, original_skb),
          else: Application.delete_env(:phoenix_kit, :secret_key_base)
      end)

      link = linked!(state, user)
      {:ok, key} = ConsoleAgent.private_key(link)

      new_secret = "brand-new-secret-well-over-min-length"
      assert {:ok, %{rotated: n}} = KeyRotation.rotate(new_secret)
      assert n >= 1

      Application.put_env(:phoenix_kit, :integrations_encryption_key, new_secret)
      assert ConsoleAgent.private_key(repo().get!(Link, link.uuid)) == {:ok, key}
    end
  end

  describe "panel review fixes (2026-12-07)" do
    test "a repeated signed header is refused" do
      {pub, priv} = Crypto.generate_key_pair()

      headers =
        Envelope.sign_headers(
          type: "link_exchange",
          method: "POST",
          url: "https://console.example/x",
          link_id: "",
          public_key: pub,
          private_key: priv,
          body: "{}"
        )

      conn =
        Enum.reduce(headers, Plug.Test.conn(:post, "https://console.example/x", "{}"), fn {k, v},
                                                                                          c ->
          Plug.Conn.put_req_header(c, k, v)
        end)

      conn = %{conn | req_headers: conn.req_headers ++ [{"x-pkc-link", "other"}]}
      assert Envelope.read(conn) == {:error, :missing_headers}
    end

    test "a linking state is single use even when two callbacks race", %{user: user} do
      {:ok, _link, url} =
        ConsoleAgent.start_linking(@console, user, site_url: "https://site.example", name: "Site")

      q = url |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()

      results =
        1..2
        |> Enum.map(fn _ ->
          Task.async(fn -> ConsoleAgent.complete_linking(q["state"], "the-code", user) end)
        end)
        |> Enum.map(&Task.await/1)

      assert Enum.count(results, &match?({:ok, _}, &1)) == 1
      assert {:error, :unknown_state} in results
    end

    test "Check in now waits for a running check-in instead of racing it", %{
      state: state,
      user: user
    } do
      link = linked!(state, user)
      assert %Link{} = CheckInWorker.take_lease(link.uuid, due: false)
      assert CheckInWorker.run_now(link) == {:error, :busy}

      repo().update_all(from(l in Link, where: l.uuid == ^link.uuid), set: [lease_until: nil])
      assert {:ok, _} = CheckInWorker.run_now(link)
      assert repo().get!(Link, link.uuid).lease_until == nil
    end

    test "a stale struct can't commit a second successor of the same token", %{
      state: state,
      user: user
    } do
      link = linked!(state, user)
      stale = repo().get!(Link, link.uuid)

      repo().update_all(from(l in Link, where: l.uuid == ^link.uuid),
        set: [chain_next: "committed-token-xyz"]
      )

      reply_next(state, 502, "bad gateway")
      {:error, _} = CheckIn.run(%{stale | chain_next: nil})
      [_ | _] = reqs = requests(state)
      assert List.last(reqs).body["next"] == "committed-token-xyz"
    end

    test "the watchdog restarts a link whose lease died mid-way", %{state: state, user: user} do
      link = linked!(state, user)
      long_ago = DateTime.add(DateTime.utc_now(), -3_600) |> DateTime.truncate(:second)
      soon = DateTime.add(DateTime.utc_now(), 600) |> DateTime.truncate(:second)

      repo().update_all(from(l in Link, where: l.uuid == ^link.uuid),
        set: [lease_until: long_ago, next_due_at: soon]
      )

      :ok = WatchdogWorker.perform(%Oban.Job{})
      assert repo().get!(Link, link.uuid).lease_until == nil
    end

    test "pausing an enrolling link is refused", %{user: user} do
      {:ok, link, _url} =
        ConsoleAgent.start_linking(@console, user, site_url: "https://site.example", name: "Site")

      assert ConsoleAgent.pause(link) == {:error, :not_active}
    end
  end

  describe "panel review fixes (2026-12-13)" do
    test "a 4xx is read only for the console's own verdicts", %{state: state, user: user} do
      link = linked!(state, user)
      reply_next(state, 409, %{"status" => "ok", "ack" => true})
      assert {:error, {:http_status, 409}} = CheckIn.run(link)
      assert repo().get!(Link, link.uuid).chain_current == link.chain_current
    end

    test "a held installation sends only its heartbeat", %{user: user} = ctx do
      link = linked!(ctx.state, user)
      body = CheckIn.body(%{link | last_reply_status: "quarantined"})
      refute Map.has_key?(body, "items")
      refute Map.has_key?(body, "manifest")
      assert Map.has_key?(CheckIn.body(link), "items")

      assert {:error, :held} =
               Live.ensure_connected(%{
                 link
                 | last_reply_status: "forked"
               })
    end

    test "a failed heartbeat and pause/resume keep a hold until an acknowledgment", %{
      state: state,
      user: user
    } do
      link = linked!(state, user)
      {:ok, link} = Items.set_enabled(link, "core.failed_jobs", true)
      reply_next(state, 409, %{"status" => "quarantined"})
      assert {:error, :quarantined} = CheckIn.run(link)

      reply_next(state, 503, "unavailable")
      assert {:error, {:http_status, 503}} = CheckIn.run(link)
      held = ConsoleAgent.get_link(link.uuid)
      assert held.last_error == "http 503"
      assert held.last_reply_status == "quarantined"

      assert {:ok, paused} = ConsoleAgent.pause(held)
      assert {:ok, resumed} = ConsoleAgent.resume(paused)
      assert {:error, :held} = Live.ensure_connected(resumed)
      assert {:ok, accepted} = CheckIn.run(resumed)
      refute Map.has_key?(List.last(requests(state)).body, "items")
      assert accepted.last_reply_status == "ok"
      assert Map.has_key?(CheckIn.body(accepted)["items"], "core.failed_jobs")
    end

    test "a hold also stops the live socket on another node", %{state: state, user: user} do
      link = linked!(state, user)
      {:ok, fence} = Live.take_lease(link.uuid, "other")
      reply_next(state, 409, %{"status" => "forked"})
      assert {:error, :forked} = CheckIn.run(link)

      assert {:error, :gone} = CheckIn.record_failure(link, "late failure")
      assert is_nil(Live.available_link(link.uuid))
      assert :lost = Live.renew_lease(link.uuid, "other", fence)
      assert :lost = Live.bump_fence(link.uuid, "other", fence)
      Live.release_lease(link.uuid, "other", fence)
      assert :taken = Live.take_lease(link.uuid, "new")
    end

    test "an old confirmation cannot reactivate a paused link", %{state: state, user: user} do
      {:ok, _, url} = ConsoleAgent.start_linking(@console, user, site_url: "https://site.example")
      params = URI.decode_query(URI.parse(url).query)
      {:ok, pending} = ConsoleAgent.complete_linking(params["state"], "the-code", user)
      Agent.update(state, &Map.put(&1, :site_key, pending.public_key))
      {:ok, link} = ConsoleAgent.confirm_linking(pending)
      {:ok, _} = ConsoleAgent.pause(link)
      assert {:error, :gone} = ConsoleAgent.confirm_linking(pending)
      assert ConsoleAgent.get_link(link.uuid).status == "paused"
      assert length(requests(state)) == 2
    end

    test "a forgotten link returns an error to an open settings page", %{state: state, user: user} do
      link = linked!(state, user)
      :ok = ConsoleAgent.forget(link)
      assert {:error, :gone} = Items.set_enabled(link, "core.failed_jobs", true)
      assert {:error, :gone} = ConsoleAgent.pause(link)
    end

    test "a stale pause or resume cannot undo a revocation", %{state: state, user: user} do
      link = linked!(state, user)
      {:ok, paused} = ConsoleAgent.pause(link)
      {:ok, active} = ConsoleAgent.resume(paused)
      reply_next(state, 410, %{"status" => "revoked"})
      assert {:error, :revoked} = CheckIn.run(active)
      assert {:error, _} = ConsoleAgent.pause(active)
      assert {:error, _} = ConsoleAgent.resume(paused)

      assert %Link{status: "paused", last_reply_status: "revoked"} =
               ConsoleAgent.get_link(link.uuid)
    end

    test "a link the console revoked can't be resumed here", %{state: state, user: user} do
      link = linked!(state, user)
      reply_next(state, 410, %{"status" => "revoked", "link_id" => "link-1"})
      assert {:error, :revoked} = CheckIn.run(link)
      assert {:error, :revoked} = ConsoleAgent.resume(repo().get!(Link, link.uuid))
    end

    test "a linked site can't start a second link", %{state: state, user: user} do
      _ = linked!(state, user)

      assert {:error, :already_linked} =
               ConsoleAgent.start_linking(@console, user, site_url: "https://site.example")
    end

    test "the console's ids must be short plain tokens", %{state: state, user: user} do
      reply_next(state, 200, %{
        "status" => "ok",
        "site_id" => "site-1",
        "link_id" => "abc\r\nX-Injected: 1",
        "console_public_key" => Crypto.encode(elem(Crypto.generate_key_pair(), 0))
      })

      {:ok, _link, url} =
        ConsoleAgent.start_linking(@console, user, site_url: "https://site.example", name: "S")

      state_param =
        url |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query() |> Map.fetch!("state")

      assert {:error, :bad_reply} = ConsoleAgent.complete_linking(state_param, "the-code", user)
    end

    test "an item sent before but no longer declared is tombstoned", %{state: state, user: user} do
      link = linked!(state, user)

      Items.update_settings(link.uuid, fn settings ->
        settings
        |> Map.put("items", %{"gone_module.visitors" => true})
        |> Map.put("sent", %{"gone_module.visitors" => 1})
      end)

      body = CheckIn.body(repo().get!(Link, link.uuid))
      assert body["items"]["gone_module.visitors"] == %{"tombstone" => true}
    end

    test "an IPv6 console address keeps its brackets" do
      assert {:ok, "http://[::1]:4000"} = ConsoleAgent.normalize_console_url("http://[::1]:4000")
      assert {:ok, "http://localhost"} = ConsoleAgent.normalize_console_url("HTTP://LocalHost")
    end

    test "a failed confirmation check-in cannot revert a link that already succeeded", %{
      state: state,
      user: user
    } do
      {:ok, _, url} = ConsoleAgent.start_linking(@console, user, site_url: "https://site.example")
      params = URI.decode_query(URI.parse(url).query)
      {:ok, pending} = ConsoleAgent.complete_linking(params["state"], "the-code", user)
      Agent.update(state, &Map.put(&1, :site_key, pending.public_key))

      # Simulate another check-in succeeding while the first confirmation request is in flight.
      race_plug = fn
        # The probe before linking asks whether a console answers.
        %Plug.Conn{method: "GET"} = conn ->
          conn
          |> Plug.Conn.put_resp_content_type("application/json")
          |> Plug.Conn.send_resp(200, ~s({"console":"phoenix_kit_console","protocols":[1]}))

        conn ->
          repo().update_all(
            from(l in Link, where: l.uuid == ^pending.uuid),
            set: [
              chain_current: "advanced",
              chain_next: nil,
              last_reply_status: "ok",
              last_success_at: ConsoleAgent.now()
            ]
          )

          Plug.Conn.send_resp(conn, 503, "unavailable")
      end

      assert {:error, {:http_status, 503}} =
               ConsoleAgent.confirm_linking(pending, req_options: [plug: race_plug])

      assert %Link{status: "active", last_reply_status: "ok"} =
               ConsoleAgent.get_link(pending.uuid)
    end
  end

  describe "release review 3.13.0 (Claude)" do
    # The state checks added to every transition compare the reply status too. A first
    # check-in that fails leaves "error" there, so the second click on Confirm must still
    # find its row: the page hands over the link as it is now, not as it was shown.
    test "Confirm works again after a first check-in that failed", %{state: state, user: user} do
      {:ok, _, url} = ConsoleAgent.start_linking(@console, user, site_url: "https://site.example")
      params = URI.decode_query(URI.parse(url).query)
      {:ok, pending} = ConsoleAgent.complete_linking(params["state"], "the-code", user)
      Agent.update(state, &Map.put(&1, :site_key, pending.public_key))

      reply_next(state, 503, "unavailable")
      assert {:error, {:http_status, 503}} = ConsoleAgent.confirm_linking(pending)

      waiting = ConsoleAgent.get_link(pending.uuid)

      assert %Link{status: "awaiting_confirmation", last_reply_status: "error", failures: 1} =
               waiting

      # No job runs for a link nobody confirmed.
      refute_enqueued(worker: CheckInWorker)

      # The struct the first click used is behind now, and says so instead of raising.
      assert {:error, :gone} = ConsoleAgent.confirm_linking(pending)

      assert {:ok, %Link{status: "active", last_reply_status: "ok", failures: 0}} =
               ConsoleAgent.confirm_linking(waiting)

      # The retry presented the same pair: a console that had seen the first one is not
      # shown two successors of one token.
      [first, second] = for %{type: "check_in", body: body} <- requests(state), do: body
      assert {first["presented"], first["next"]} == {second["presented"], second["next"]}
      assert_enqueued(worker: CheckInWorker)
    end

    # A console that holds the installation apart at its very first check-in: the link goes
    # back to waiting with the verdict kept, and confirming again sends a bare heartbeat.
    test "a first check-in answered with a hold keeps the hold through the next Confirm", %{
      state: state,
      user: user
    } do
      {:ok, _, url} = ConsoleAgent.start_linking(@console, user, site_url: "https://site.example")
      params = URI.decode_query(URI.parse(url).query)
      {:ok, pending} = ConsoleAgent.complete_linking(params["state"], "the-code", user)
      Agent.update(state, &Map.put(&1, :site_key, pending.public_key))

      reply_next(state, 409, %{"status" => "forked"})
      assert {:error, :forked} = ConsoleAgent.confirm_linking(pending)

      waiting = ConsoleAgent.get_link(pending.uuid)
      assert %Link{status: "awaiting_confirmation", last_reply_status: "forked"} = waiting
      assert is_nil(Live.available_link(waiting.uuid))

      reply_next(state, 409, %{"status" => "forked"})
      assert {:error, :forked} = ConsoleAgent.confirm_linking(waiting)
      refute Map.has_key?(List.last(requests(state)).body, "items")
    end

    # A worker's failure is recorded against the row as the check-in read it. If that write
    # ever stopped matching, the due time would stay in the past and the job would run again
    # at once, for ever.
    test "a failed check-in moves the due time on, so its job does not spin", %{
      state: state,
      user: user
    } do
      link = linked!(state, user)

      repo().update_all(from(l in Link, where: l.uuid == ^link.uuid),
        set: [next_due_at: ConsoleAgent.now()]
      )

      for round <- 1..3 do
        reply_next(state, 503, "unavailable")
        assert :ok = perform_job(CheckInWorker, %{"link_uuid" => link.uuid})

        after_failure = ConsoleAgent.get_link(link.uuid)
        assert after_failure.failures == round
        assert DateTime.compare(after_failure.next_due_at, ConsoleAgent.now()) == :gt

        # The next round is due: what the successor job would find at its time.
        repo().update_all(from(l in Link, where: l.uuid == ^link.uuid),
          set: [next_due_at: ConsoleAgent.now()]
        )
      end
    end
  end

  defp repo, do: PhoenixKit.RepoHelper.repo()
end
