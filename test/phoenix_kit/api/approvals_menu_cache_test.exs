defmodule PhoenixKit.API.Approvals.MenuCacheTest do
  @moduledoc """
  `PhoenixKit.API.Approvals.MenuCache`: the admin menu's approvals entry and
  per-viewer count are read once and kept until an approval changes.
  """
  use ExUnit.Case, async: false

  alias PhoenixKit.API.Approvals
  alias PhoenixKit.API.Approvals.MenuCache
  alias PhoenixKit.PubSub.Manager, as: PubSub
  alias PhoenixKit.Users.Auth.{Scope, User}

  setup do
    start_supervised!({PhoenixKit.Cache.Registry, []})

    start_supervised!(
      Supervisor.child_spec({PhoenixKit.Cache, name: MenuCache.cache_name()}, id: :menu_cache)
    )

    start_supervised!(MenuCache)
    :ok
  end

  # The fills and the clear are casts to the cache process; a call behind
  # them returns once they are done.
  defp settle do
    _ = :sys.get_state(MenuCache)
    _ = PhoenixKit.Cache.stats(MenuCache.cache_name())
    :ok
  end

  defp settle_cache do
    _ = PhoenixKit.Cache.stats(MenuCache.cache_name())
    :ok
  end

  defp counting_loader(value) do
    counter = :counters.new(1, [])

    loader = fn ->
      :counters.add(counter, 1, 1)
      value
    end

    {loader, fn -> :counters.get(counter, 1) end}
  end

  defp scope(uuid, permissions),
    do: %Scope{user: %User{uuid: uuid}, cached_roles: ["Admin"], cached_permissions: permissions}

  test "in_use? is loaded once and kept" do
    {loader, calls} = counting_loader(true)

    assert MenuCache.in_use?(loader)
    settle()
    assert MenuCache.in_use?(loader)
    assert MenuCache.in_use?(loader)
    assert calls.() == 1
  end

  test "an approval change, announced on the approvals topic, empties the cache" do
    {loader, calls} = counting_loader(false)

    refute MenuCache.in_use?(loader)
    settle()

    PubSub.broadcast(
      Approvals.topic(),
      {:api_approval_changed, "0190a8a0-0000-7000-8000-000000000000"}
    )

    settle()

    refute MenuCache.in_use?(loader)
    assert calls.() == 2
  end

  test "Approvals.broadcast/1 empties this node's cache before its caller reads again" do
    # Without the listener: what is checked is the clear `broadcast/1` makes
    # itself, from the process that changed the approval, ordered before that
    # process's next read.
    stop_supervised!(MenuCache)
    {loader, calls} = counting_loader(true)

    assert MenuCache.in_use?(loader)
    settle_cache()

    assert :ok = Approvals.broadcast("0190a8a0-0000-7000-8000-000000000000")
    assert MenuCache.in_use?(loader)
    assert calls.() == 2
  end

  test "clear/0 does nothing, quietly, when the cache is not running" do
    stop_supervised!(:menu_cache)

    log = ExUnit.CaptureLog.capture_log(fn -> assert MenuCache.clear() == :ok end)
    refute log =~ "api_approvals_menu"
  end

  test "a count is kept per viewer and per set of permissions" do
    {loader, calls} = counting_loader(3)
    a = scope("0190a8a0-0000-7000-8000-00000000000a", MapSet.new(["api"]))
    b = scope("0190a8a0-0000-7000-8000-00000000000b", MapSet.new(["api"]))

    assert MenuCache.pending_count(a, loader) == 3
    settle()
    assert MenuCache.pending_count(a, loader) == 3
    assert calls.() == 1

    assert MenuCache.pending_count(b, loader) == 3
    assert calls.() == 2

    # The same person after a scope refresh that changed their permissions.
    narrowed = %{a | cached_permissions: MapSet.new(["api", "users"])}
    assert MenuCache.pending_count(narrowed, loader) == 3
    assert calls.() == 3
  end

  # The full child list exists only with a database (update mode trims it).
  @tag :integration
  test "PhoenixKit.Supervisor starts the cache, then its listener, after the PubSub manager" do
    {:ok, {_flags, children}} = PhoenixKit.Supervisor.init(nil)

    ids =
      Enum.map(children, fn
        %{id: id} -> id
        {module, _arg} -> module
        module when is_atom(module) -> module
      end)

    position = fn id -> Enum.find_index(ids, &(&1 == id)) end

    assert %{start: {PhoenixKit.Cache, :start_link, [opts]}} =
             Enum.find(children, &match?(%{id: :api_approvals_menu_cache}, &1))

    assert opts[:name] == MenuCache.cache_name()
    assert opts[:ttl] == MenuCache.ttl()
    assert opts[:max_size] == MenuCache.max_size()
    assert position.(PhoenixKit.PubSub.Manager) < position.(:api_approvals_menu_cache)
    assert position.(:api_approvals_menu_cache) < position.(MenuCache)
  end
end
