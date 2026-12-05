defmodule PhoenixKit.API.Approvals.MenuCache do
  @moduledoc """
  What the admin menu shows about approvals, cached: whether the Approvals entry
  is there (`PhoenixKit.API.Approvals.in_use?/0`) and the number on it for one
  viewer (`PhoenixKit.API.Approvals.pending_count/1`).

  The menu is drawn with every render of an admin page, and a page re-renders
  on every event it handles — an editor on every keystroke, its co-editors on
  every caret move. Read from the database, the two answers cost up to three
  queries per render per open page.

  Any change to an approval (`{:api_approval_changed, _}` on
  `PhoenixKit.API.Approvals.topic/0`, a cluster-wide PubSub topic) empties the
  cache on every node, so a new or decided approval shows on the next render
  as before. What no broadcast announces — a pending approval running out, a
  key being marked "requires approval", the viewer's permissions changing —
  shows within `ttl/0`. A count is kept per viewer and per set of roles and
  permissions, so a scope refresh is a new entry, not a stale one.

  The entries live in a `PhoenixKit.Cache` instance named
  `:api_approvals_menu` that `PhoenixKit.Supervisor` starts; this module is
  also the small process that listens for the broadcasts. Without the cache
  process every read goes to the database, as before.
  """

  use GenServer

  alias PhoenixKit.API.Approvals
  alias PhoenixKit.PubSub.Manager, as: PubSubManager
  alias PhoenixKit.Users.Auth.Scope

  @cache :api_approvals_menu
  @ttl :timer.seconds(30)
  # One entry per viewer and set of roles and permissions. Nothing sweeps an
  # expired entry (it goes when its key is read again or the cache is
  # emptied), so a site with approvals that rarely change keeps every old
  # scope's entry; this caps them.
  @max_size 5_000

  @doc "The name of the `PhoenixKit.Cache` instance."
  @spec cache_name() :: atom()
  def cache_name, do: @cache

  @doc "How long an entry lives when no broadcast drops it first, in milliseconds."
  @spec ttl() :: pos_integer()
  def ttl, do: @ttl

  @doc "The most entries the cache holds before it evicts some."
  @spec max_size() :: pos_integer()
  def max_size, do: @max_size

  @doc false
  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "Whether the site uses approvals, from the cache or from `loader`."
  @spec in_use?((-> boolean())) :: boolean()
  def in_use?(loader) when is_function(loader, 0) do
    PhoenixKit.Cache.remember(@cache, :in_use, loader)
  end

  @doc "The pending approvals `scope` may decide, from the cache or from `loader`."
  @spec pending_count(Scope.t(), (-> non_neg_integer())) :: non_neg_integer()
  def pending_count(%Scope{} = scope, loader) when is_function(loader, 0) do
    # The roles and permissions themselves, not a hash of them: two sets that
    # hashed alike would share a count one of them may not decide.
    key =
      {:pending, Scope.user_uuid(scope), canonical(scope.cached_roles),
       canonical(scope.cached_permissions)}

    PhoenixKit.Cache.remember(@cache, key, loader)
  end

  @doc """
  Empties the cache on this node. Never raises, and does nothing (quietly)
  when the cache is not running.

  `PhoenixKit.API.Approvals.broadcast/1` calls it before it broadcasts, so the
  process that changed an approval reads an empty cache on its very next
  render (the clear and that read are messages from one process to the cache,
  so they arrive in order); the listener below empties the other nodes.
  """
  @spec clear() :: :ok
  def clear do
    if running?(), do: PhoenixKit.Cache.clear(@cache)
    :ok
  end

  defp running? do
    PhoenixKit.Cache.Registry.cache_exists?(@cache)
  rescue
    _ -> false
  end

  @impl GenServer
  def init(_opts) do
    PubSubManager.subscribe(Approvals.topic())
    {:ok, %{}}
  end

  @impl GenServer
  def handle_info({:api_approval_changed, _approval}, state) do
    clear()
    {:noreply, state}
  end

  def handle_info(_message, state), do: {:noreply, state}

  defp canonical(value) when is_list(value), do: Enum.sort(value)
  defp canonical(%MapSet{} = value), do: value |> MapSet.to_list() |> Enum.sort()
  defp canonical(value), do: value
end
