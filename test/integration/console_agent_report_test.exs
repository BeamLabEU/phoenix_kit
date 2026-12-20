defmodule PhoenixKit.Integration.ConsoleAgentReportTest do
  @moduledoc """
  `:report` items: never collected at a check-in, answered on the console's question only
  when switched on, bounded in time and size, and asked over the live socket.
  """
  use ExUnit.Case, async: true

  alias PhoenixKit.ConsoleAgent.{Items, Link, LiveClient}

  defmodule Q do
    def ok(params), do: %{"period" => params["period"], "n" => 3}
    def tuple(_params), do: {:ok, %{"n" => 1}}
    def slow(_params), do: Process.sleep(5_000)
    def boom(_params), do: raise("no")

    def killed(_params) do
      spawn_link(fn -> exit(:boom) end)
      Process.sleep(1_000)
    end

    def odd(_params), do: :nope
    def big(_params), do: %{"x" => String.duplicate("a", 300 * 1024)}
    def bad_json(_params), do: %{"pid" => self()}
  end

  defp report(fun, extra \\ %{}) do
    [item] =
      %{
        key: "x.#{fun}",
        kind: :report,
        title: "R",
        query: {Q, fun},
        renderer: "x.view",
        timeout: 200
      }
      |> Map.merge(extra)
      |> Items.normalize("x")

    item
  end

  defp link(keys), do: %Link{settings: %{"items" => Map.new(keys, &{&1, true})}}

  test "a report declares a query and a renderer; it is never collected" do
    item = report(:ok)
    assert item.kind == :report
    assert item.renderer == "x.view"
    assert item.collect == nil
    assert Items.normalize(%{key: "x.r", kind: :report, title: "R", collect: {Q, :ok}}, "x") == []
  end

  test "answers only a report switched on" do
    item = report(:ok)

    assert {:ok, %{"period" => "7d", "n" => 3}} =
             Items.answer(link(["x.ok"]), "x.ok", %{"period" => "7d"}, [item])

    assert {:error, :not_shared} = Items.answer(link([]), "x.ok", %{}, [item])
    assert {:error, :not_shared} = Items.answer(link(["x.other"]), "x.other", %{}, [item])

    [stat] = Items.normalize(%{key: "x.s", kind: :stat, title: "S", collect: {Q, :ok}}, "x")
    assert {:error, :not_shared} = Items.answer(link(["x.s"]), "x.s", %{}, [stat])
  end

  test "slow, raising, odd, oversized and non-JSON answers are refused" do
    for {fun, reason} <- [
          slow: :timeout,
          boom: :failed,
          killed: :failed,
          odd: :failed,
          big: :too_large,
          bad_json: :invalid
        ] do
      item = report(fun)
      key = item.key
      assert {:error, ^reason} = Items.answer(link([key]), key, %{}, [item]), "#{fun}"
    end

    item = report(:tuple)
    assert {:ok, %{"n" => 1}} = Items.answer(link([item.key]), item.key, %{}, [item])
  end

  describe "the live client" do
    defp state(extra \\ %{}) do
      Map.merge(
        %{
          link_uuid: Ecto.UUID.generate(),
          stream_until: nil,
          idle_since: 0,
          always?: false,
          collecting?: false,
          last_collect: nil,
          last_sent: 0,
          ticking?: false,
          reconnects: 0,
          queries: 0,
          pending: %{}
        },
        extra
      )
    end

    defp frame(map), do: {:text, Jason.encode!(map)}

    test "a question is answered in a task, and the answer sent back" do
      query = %{"type" => "query", "id" => "q1", "key" => "x.ok", "params" => %{}}
      assert {:ok, %{queries: 1}} = LiveClient.handle_frame(frame(query), state())
      assert_receive {:answer, "q1", {:error, _}}, 2_000

      assert {:reply, {:text, json}, %{queries: 0}} =
               LiveClient.handle_info(
                 {:answer, "q1", {:ok, %{"n" => 1}}},
                 state(%{queries: 1, pending: %{make_ref() => "q1"}})
               )

      assert Jason.decode!(json) == %{"type" => "answer", "id" => "q1", "data" => %{"n" => 1}}

      assert {:reply, {:text, json}, _} =
               LiveClient.handle_info({:answer, "q2", {:error, :timeout}}, state(%{queries: 1}))

      assert Jason.decode!(json)["error"] == "timeout"
    end

    test "a question whose process dies without answering frees its place and fails" do
      ref = make_ref()
      st = state(%{queries: 2, pending: %{ref => "q9", make_ref() => "q8"}})

      assert {:reply, {:text, json}, %{queries: 1}} =
               LiveClient.handle_info({:DOWN, ref, :process, self(), :killed}, st)

      assert Jason.decode!(json) == %{"type" => "answer", "id" => "q9", "error" => "failed"}

      assert {:ok, ^st} =
               LiveClient.handle_info({:DOWN, make_ref(), :process, self(), :normal}, st)
    end

    test "at most two at a time; a bad question is refused" do
      query = %{"type" => "query", "id" => "q3", "key" => "x.ok"}

      assert {:reply, {:text, json}, %{queries: 2}} =
               LiveClient.handle_frame(frame(query), state(%{queries: 2}))

      assert Jason.decode!(json)["error"] == "busy"

      bad = %{"type" => "query", "id" => "q4", "key" => "x.ok", "params" => "nope"}
      assert {:reply, {:text, json}, _} = LiveClient.handle_frame(frame(bad), state())
      assert Jason.decode!(json)["error"] == "invalid"

      same = %{"type" => "query", "id" => "dup", "key" => "x.ok", "params" => %{}}

      assert {:reply, {:text, json}, %{queries: 1}} =
               LiveClient.handle_frame(
                 frame(same),
                 state(%{queries: 1, pending: %{make_ref() => "dup"}})
               )

      assert Jason.decode!(json)["error"] == "busy"

      long_id = %{"type" => "query", "id" => String.duplicate("i", 65), "key" => "x"}
      assert {:ok, %{queries: 0}} = LiveClient.handle_frame(frame(long_id), state())
    end
  end
end
