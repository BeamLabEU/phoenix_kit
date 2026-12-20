defmodule PhoenixKit.Dashboard.TabHelpers do
  @moduledoc """
  Shared helper functions for dashboard sidebar navigation.

  Extracted from `AdminSidebar` and `Sidebar` to eliminate duplication.
  Import this module in sidebar components to use these functions in HEEX templates.
  """

  alias PhoenixKit.Dashboard.Tab

  @doc """
  Sets the `:active` key on each tab based on path matching.
  """
  @spec add_active_state([Tab.t()], String.t()) :: [map()]
  def add_active_state(tabs, current_path) do
    Enum.map(tabs, fn tab ->
      Map.put(tab, :active, Tab.matches_path?(tab, current_path))
    end)
  end

  @doc """
  Marks a tab active when the page open is one of its hidden pages.

  A page that needs a route but no sidebar entry (an edit or detail page) is
  a tab with `visible: false`, or a route-pattern path, and a `parent:`.
  The sidebar never draws it, so its path cannot light anything itself: while
  one of `hidden_tabs` matches `current_path`, its parent among `tabs` is
  marked active. When several hidden pages match, the most specific one
  counts (`Tab.match_rank/2`: on `/admin/x/new` a page at `/admin/x/new`, not
  one at `/admin/x/:id`). Nothing more is lit when a sidebar entry is itself
  the page open (`Tab.same_page?/2`), and a parent that is not in `tabs` (the
  viewer cannot see it) stays out.
  """
  @spec activate_hidden_parents([map()], [Tab.t()], String.t()) :: [map()]
  def activate_hidden_parents(tabs, hidden_tabs, current_path) do
    ranked =
      for %Tab{parent: parent} = tab <- hidden_tabs,
          not is_nil(parent),
          rank = Tab.match_rank(tab, current_path),
          do: {rank, parent}

    parents =
      if ranked == [] or Enum.any?(tabs, &sidebar_page?(&1, current_path)) do
        MapSet.new()
      else
        best = ranked |> Enum.map(&elem(&1, 0)) |> Enum.max()

        # A sidebar entry already lit by its own prefix is the better answer
        # than a hidden page that matched only a prefix too: on
        # `/admin/shop/orders/7`, Orders (`/admin/shop/orders`) and not the
        # parent of a hidden `/admin/shop/:slug`. A hidden page that ends
        # where the path ends still lights its parent.
        if List.last(best) == 0 and Enum.any?(tabs, &(Map.get(&1, :active) == true)) do
          MapSet.new()
        else
          for {^best, parent} <- ranked, into: MapSet.new(), do: parent
        end
      end

    if MapSet.size(parents) == 0 do
      tabs
    else
      Enum.map(tabs, fn tab ->
        if MapSet.member?(parents, tab.id), do: Map.put(tab, :active, true), else: tab
      end)
    end
  end

  defp sidebar_page?(%Tab{} = tab, current_path), do: Tab.same_page?(tab, current_path)

  defp sidebar_page?(%{path: path}, current_path) when is_binary(path),
    do: Tab.same_page?(struct(Tab, path: path), current_path)

  defp sidebar_page?(_tab, _current_path), do: false

  @doc """
  Groups tabs by their `:group` field.
  """
  @spec group_tabs([Tab.t()]) :: %{optional(atom()) => [Tab.t()]}
  def group_tabs(tabs) do
    Enum.group_by(tabs, & &1.group)
  end

  @doc """
  Filters to groups that have tabs and sorts by priority.
  """
  @spec sorted_groups([map()], map()) :: [map()]
  def sorted_groups(groups, grouped_tabs) do
    group_ids_with_tabs = Map.keys(grouped_tabs) |> Enum.reject(&is_nil/1)

    groups
    |> Enum.filter(&(&1.id in group_ids_with_tabs))
    |> Enum.sort_by(& &1.priority)
  end

  @doc """
  Filters to only top-level tabs (no parent).
  """
  @spec filter_top_level([Tab.t()]) :: [Tab.t()]
  def filter_top_level(tabs) do
    Enum.filter(tabs, &Tab.top_level?/1)
  end

  @doc """
  Gets subtabs for a given parent tab ID, sorted by priority.
  """
  @spec get_subtabs_for(atom(), [Tab.t()]) :: [Tab.t()]
  def get_subtabs_for(parent_id, all_tabs) do
    Enum.filter(all_tabs, fn tab ->
      tab.parent == parent_id
    end)
    |> Enum.sort_by(& &1.priority)
  end

  @doc """
  Where a parent tab flagged `redirect_to_first_subtab` should lead.

  `subtabs` are the parent's subtabs the viewer can open, sorted by priority
  (what `get_subtabs_for/2` returns from a scope-filtered tab list). The
  parent's own landing subtab — the one sharing the parent's path — wins
  whenever it is among them: a module subtab registered with a lower priority
  must not take the link from a viewer who can open the landing page.
  Otherwise the first subtab by priority. `nil` when there are no subtabs.

  The one rule for every place that follows the flag: both sidebars.
  """
  @spec redirect_target(%{:path => String.t(), optional(atom()) => any()}, [Tab.t()]) ::
          String.t() | nil
  def redirect_target(_parent, []), do: nil

  def redirect_target(%{path: parent_path}, [first | _] = subtabs) do
    if Enum.any?(subtabs, &(&1.path == parent_path)), do: parent_path, else: first.path
  end
end
