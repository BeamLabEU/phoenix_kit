defmodule PhoenixKit.Integration.ConsoleAgentLiveTest do
  @moduledoc """
  Live view, the site's side: the lease that keeps one socket per link across nodes, what
  a socket may send, the signed wake-up call, `go_live` and the console's suggestion in a
  check-in reply, and "Always stay connected".

  The socket itself is replaced by `FakeClient` (`:console_agent_live_client`): it takes
  the lease like the real client and reports what it was asked.
  """
  use PhoenixKit.DataCase, async: false
  use Oban.Testing, repo: PhoenixKit.Test.Repo

  import Phoenix.ConnTest
  import Plug.Conn

  alias PhoenixKit.ConsoleAgent
  alias PhoenixKit.ConsoleAgent.{CheckIn, Crypto, Envelope, Items, Link, Live, LiveClient}
  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Utils.Routes

  @endpoint PhoenixKitWeb.Endpoint
  @console "https://console.example"

  defmodule FakeClient do
    @moduledoc false
    use GenServer

    def child_spec(opts),
      do: %{id: make_ref(), start: {__MODULE__, :start_link, [opts]}, restart: :temporary}

    def start_link(opts) do
      link = Keyword.fetch!(opts, :link)

      case Live.take_lease(link.uuid, "fake/#{System.unique_integer([:positive])}") do
        {:ok, fence} -> GenServer.start_link(__MODULE__, {opts, fence}, name: Live.via(link.uuid))
        :taken -> :ignore
      end
    end

    @impl true
    def init({opts, fence}) do
      send(:persistent_term.get({__MODULE__, :test}), {:started, opts[:stream_ttl], fence})
      {:ok, opts}
    end

    @impl true
    def handle_info(msg, state) do
      send(:persistent_term.get({__MODULE__, :test}), {:client_got, msg})
      if msg == :stop, do: {:stop, :normal, state}, else: {:noreply, state}
    end
  end

  setup do
    start_supervised!(
      {Oban, name: Oban, repo: PhoenixKit.Test.Repo, testing: :manual, queues: [], plugins: []}
    )

    unless Process.whereis(PhoenixKit.ConsoleAgent.LiveRegistry) do
      start_supervised!({Registry, keys: :unique, name: PhoenixKit.ConsoleAgent.LiveRegistry})
    end

    unless Process.whereis(PhoenixKit.ConsoleAgent.LiveSupervisor) do
      start_supervised!({DynamicSupervisor, name: PhoenixKit.ConsoleAgent.LiveSupervisor})
    end

    {console_pub, console_priv} = Crypto.generate_key_pair()
    {:ok, replies} = Agent.start_link(fn -> [] end)

    plug = fn
      # The probe before linking asks whether a console answers.
      %Plug.Conn{method: "GET"} = conn ->
        conn
        |> Plug.Conn.put_resp_content_type("application/json")
        |> Plug.Conn.send_resp(200, ~s({"console":"phoenix_kit_console","protocols":[1]}))

      conn ->
        {:ok, body, conn} = Plug.Conn.read_body(conn)
        {:ok, env} = Envelope.read(conn)
        decoded = Jason.decode!(body)

        reply =
          case env.type do
            "link_exchange" ->
              %{
                "status" => "ok",
                "site_id" => "site-1",
                "link_id" => "link-1",
                "console_public_key" => Crypto.encode(console_pub),
                "console_name" => "Test Console",
                "org_name" => "Acme"
              }

            "check_in" ->
              extra =
                Agent.get_and_update(replies, fn
                  [] -> {%{}, []}
                  [r | rest] -> {r, rest}
                end)

              Map.merge(%{"status" => "ok", "ack" => Crypto.hash(decoded["next"])}, extra)

            _ ->
              %{"status" => "ok"}
          end

        conn
        |> Plug.Conn.put_resp_content_type("application/json")
        |> Plug.Conn.send_resp(200, Jason.encode!(reply))
    end

    Application.put_env(:phoenix_kit, :console_agent_req_options, plug: plug)
    Application.put_env(:phoenix_kit, :console_agent_live_client, FakeClient)
    :persistent_term.put({FakeClient, :test}, self())

    on_exit(fn ->
      Application.delete_env(:phoenix_kit, :console_agent_req_options)
      Application.delete_env(:phoenix_kit, :console_agent_live_client)
    end)

    email = "live-#{System.unique_integer([:positive])}@example.com"
    {:ok, user} = Auth.register_user(%{"email" => email, "password" => "a-long-password-123"})

    {:ok, _link, url} =
      ConsoleAgent.start_linking(@console, user, site_url: "https://site.example", name: "Site")

    state = url |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query() |> Map.fetch!("state")
    {:ok, link} = ConsoleAgent.complete_linking(state, "the-code", user)
    {:ok, link} = ConsoleAgent.confirm_linking(link)

    on_exit(fn -> Live.disconnect(link.uuid) end)

    %{link: link, console_priv: console_priv, console_pub: console_pub, replies: replies}
  end

  defp stop_client(link) do
    Live.disconnect(link.uuid)
    assert_receive {:client_got, :stop}
    wait_until(fn -> not Live.running?(link.uuid) end)
  end

  defp wait_until(fun, tries \\ 50) do
    cond do
      fun.() -> :ok
      tries == 0 -> flunk("condition never became true")
      true -> Process.sleep(10) && wait_until(fun, tries - 1)
    end
  end

  describe "the live lease" do
    test "one holder at a time; each take moves the fence on", %{link: link} do
      assert {:ok, 1} = Live.take_lease(link.uuid, "node-a")
      assert :taken = Live.take_lease(link.uuid, "node-b")
      assert :ok = Live.renew_lease(link.uuid, "node-a", 1)
      assert :lost = Live.renew_lease(link.uuid, "node-b", 1)
      assert :lost = Live.renew_lease(link.uuid, "node-a", 0)

      Live.release_lease(link.uuid, "node-a", 1)
      assert {:ok, 2} = Live.take_lease(link.uuid, "node-b")
      # node-a's old holding can't renew over node-b's.
      assert :lost = Live.renew_lease(link.uuid, "node-a", 1)
    end

    test "a lease that ran out can be taken; a paused link's can't", %{link: link} do
      assert {:ok, 1} = Live.take_lease(link.uuid, "node-a")

      past = DateTime.add(ConsoleAgent.now(), -1)
      Repo.update_all(from(l in Link, where: l.uuid == ^link.uuid), set: [live_lease_until: past])
      assert {:ok, 2} = Live.take_lease(link.uuid, "node-b")

      {:ok, _} = ConsoleAgent.pause(ConsoleAgent.get_link(link.uuid))
      Repo.update_all(from(l in Link, where: l.uuid == ^link.uuid), set: [live_lease_until: past])
      assert :taken = Live.take_lease(link.uuid, "node-c")
      assert :lost = Live.renew_lease(link.uuid, "node-b", 2)
    end
  end

  describe "what a socket sends" do
    test "only items switched on and collected at every check-in", %{link: link} do
      assert Live.values(link) == %{}

      {:ok, link} = Items.set_enabled(link, "core.failed_jobs", true)
      {:ok, link} = Items.set_enabled(link, "core.versions", true)

      assert link |> Live.values() |> Map.keys() == ["core.failed_jobs"]
    end
  end

  describe "ensure_connected/2" do
    test "starts one client per link and passes later streams to it", %{link: link} do
      assert :ok = Live.ensure_connected(link, 60)
      assert_receive {:started, 60, 1}

      assert :ok = Live.ensure_connected(link, 90)
      assert_receive {:client_got, {:stream, 90}}
      refute_receive {:started, _, _}

      # Capped at 300 s.
      assert :ok = Live.ensure_connected(link, 10_000)
      assert_receive {:client_got, {:stream, 300}}

      stop_client(link)
    end

    test "no client for a link that isn't active", %{link: link} do
      {:ok, link} = ConsoleAgent.pause(link)
      assert {:error, :not_active} = Live.ensure_connected(link, 60)
      refute_receive {:started, _, _}
    end

    test "a second node's client gives way while the lease is held", %{link: link} do
      {:ok, _} = Live.take_lease(link.uuid, "other-node")
      assert :ok = Live.ensure_connected(link, 60)
      refute_receive {:started, _, _}
      refute Live.running?(link.uuid)
    end
  end

  describe "the wake-up call" do
    defp wake(link, priv, pub, opts \\ []) do
      body = Keyword.get(opts, :body, ~s({"ttl":120}))
      url = "http://www.example.com" <> Routes.path("/console/wake")

      headers =
        Envelope.sign_headers(
          type: Keyword.get(opts, :type, "wake"),
          method: "POST",
          url: url,
          link_id: Keyword.get(opts, :link_id, link.console_link_id),
          public_key: pub,
          private_key: priv,
          body: body
        )

      peer = Keyword.get(opts, :peer, {203, 0, 113, :rand.uniform(250)})

      Enum.reduce(headers, %{build_conn() | remote_ip: peer}, fn {k, v}, conn ->
        put_req_header(conn, k, v)
      end)
      |> post(url, body)
    end

    defp replay(conn, peer) do
      headers = Enum.filter(conn.req_headers, fn {k, _} -> String.starts_with?(k, "x-pkc-") end)

      Enum.reduce(headers, %{build_conn() | remote_ip: peer}, fn {k, v}, c ->
        put_req_header(c, k, v)
      end)
      |> put_req_header("content-type", "application/octet-stream")
      |> post(Routes.path("/console/wake"), ~s({"ttl":120}))
    end

    test "a captured wake played again starts nothing", %{link: link} = ctx do
      first = wake(link, ctx.console_priv, ctx.console_pub)
      assert_receive {:started, 120, _}
      stop_client(link)

      again = replay(first, {203, 0, 113, 7})
      assert again.status == 202
      refute_receive {:started, _, _}
    end

    test "more than 30 a minute from one network: the rest are ignored", %{link: link} = ctx do
      peer = {198, 51, 100, 9}

      for _ <- 1..30 do
        build_conn()
        |> Map.put(:remote_ip, peer)
        |> put_req_header("content-type", "application/octet-stream")
        |> post(Routes.path("/console/wake"), "")
      end

      conn = wake(link, ctx.console_priv, ctx.console_pub, peer: peer)
      assert conn.status == 202
      refute_receive {:started, _, _}
    end

    test "signed by the console: the site connects and streams", %{link: link} = ctx do
      conn = wake(link, ctx.console_priv, ctx.console_pub)
      assert conn.status == 202
      assert_receive {:started, 120, _fence}
      stop_client(link)
    end

    test "anything else gets the same answer and starts nothing", %{link: link} = ctx do
      {other_pub, other_priv} = Crypto.generate_key_pair()

      for conn <- [
            wake(link, other_priv, other_pub),
            wake(link, ctx.console_priv, ctx.console_pub, type: "check_in"),
            wake(link, ctx.console_priv, ctx.console_pub, link_id: "someone-else"),
            build_conn()
            |> put_req_header("content-type", "application/octet-stream")
            |> post(Routes.path("/console/wake"), "")
          ] do
        assert conn.status == 202
        assert conn.resp_body == ~s({"status":"accepted"})
      end

      refute_receive {:started, _, _}
    end
  end

  describe "check-in replies" do
    test "go_live starts a streaming client", %{link: link, replies: replies} do
      Agent.update(replies, &(&1 ++ [%{"go_live" => 120}]))
      assert {:ok, _} = CheckIn.run(link)
      assert_receive {:started, 120, _}
      stop_client(link)
    end

    test "the console's suggestion is kept for the page, and dropped when it stops",
         %{link: link, replies: replies} do
      Agent.update(replies, &(&1 ++ [%{"directives" => %{"suggest_always_connected" => true}}]))
      {:ok, _} = CheckIn.run(link)
      assert ConsoleAgent.get_link(link.uuid).settings["console_suggests_always"] == true
      refute_receive {:started, _, _}

      {:ok, _} = CheckIn.run(ConsoleAgent.get_link(link.uuid))
      assert ConsoleAgent.get_link(link.uuid).settings["console_suggests_always"] == false
    end

    test "always connected: every check-in makes sure the socket is there", %{link: link} do
      {:ok, link} = Live.set_always_connected(link, true)
      assert_receive {:started, nil, _}
      assert Live.always_connected?(link)

      {:ok, _} = CheckIn.run(link)
      refute_receive {:started, _, _}

      {:ok, link} = Live.set_always_connected(link, false)
      assert_receive {:client_got, :stop}
      refute Live.always_connected?(link)
    end
  end

  describe "the client's handling of console messages" do
    defp client_state(extra \\ %{}) do
      Map.merge(
        %{
          link_uuid: Ecto.UUID.generate(),
          owner: "o",
          fence: 1,
          stream_until: nil,
          idle_since: System.system_time(:second),
          always?: false,
          collecting?: true,
          last_collect: nil,
          last_sent: System.monotonic_time(:millisecond),
          ticking?: true,
          reconnects: 0
        },
        extra
      )
    end

    test "stream sets a deadline, idle clears it, anything else is ignored" do
      {:ok, state} =
        LiveClient.handle_frame({:text, ~s({"type":"stream","ttl":30})}, client_state())

      assert state.stream_until > System.system_time(:second)

      {:ok, state} = LiveClient.handle_frame({:text, ~s({"type":"idle"})}, state)
      assert state.stream_until == nil

      assert {:ok, ^state} = LiveClient.handle_frame({:text, "not json"}, state)
      assert {:ok, ^state} = LiveClient.handle_frame({:binary, <<1, 2>>}, state)
    end

    test "a stream frame's ttl is capped at 300 s" do
      {:ok, state} =
        LiveClient.handle_frame(
          {:text, ~s({"type":"stream","ttl":999999999})},
          client_state(%{collecting?: true})
        )

      assert state.stream_until <= System.system_time(:second) + 300
    end

    test "stream frames never collect more often than every 5 s" do
      recent =
        client_state(%{collecting?: false, last_collect: System.monotonic_time(:millisecond)})

      {:ok, state} = LiveClient.handle_frame({:text, ~s({"type":"stream","ttl":30})}, recent)
      refute state.collecting?
    end

    test "values are sent only while streaming, and never empty" do
      me = self()

      streaming =
        client_state(%{stream_until: System.system_time(:second) + 30}) |> Map.put(:collector, me)

      assert {:reply, {:text, json}, _} =
               LiveClient.handle_info({:values, me, %{"k" => %{"v" => 1}}}, streaming)

      assert %{"type" => "values", "values" => %{"k" => _}} = Jason.decode!(json)
      assert {:ok, _} = LiveClient.handle_info({:values, me, %{}}, streaming)

      assert {:ok, _} =
               LiveClient.handle_info(
                 {:values, me, %{"k" => %{}}},
                 Map.put(client_state(), :collector, me)
               )
    end

    test "a collection given up as hung is ignored when it answers late" do
      streaming =
        client_state(%{stream_until: System.system_time(:second) + 30, collecting?: true})
        |> Map.put(:collector, spawn(fn -> :ok end))

      assert {:ok, state} =
               LiveClient.handle_info({:values, self(), %{"k" => %{"v" => 1}}}, streaming)

      assert state.collecting?
    end

    test "a refusal by the console (4000-4099) is not retried, even when always connected" do
      state = client_state(%{always?: true})

      assert {:ok, _} =
               LiveClient.handle_disconnect(%{reason: {:remote, 4001, "superseded"}}, state)
    end
  end
end
