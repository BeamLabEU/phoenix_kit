defmodule PhoenixKitWeb.TableColumnsTest do
  @moduledoc """
  The column rules every admin table shares: what a stored choice shows,
  and how the modal's edits change it.
  """
  use ExUnit.Case, async: true

  alias PhoenixKitWeb.TableColumns

  defp spec(extra \\ %{}) do
    Map.merge(
      %{
        key: "test",
        columns: for(id <- ~w(a b c d), do: %{id: id, label: String.upcase(id)}),
        defaults: ~w(a b)
      },
      extra
    )
  end

  describe "resolve/2" do
    test "no choice shows the defaults, an empty choice shows nothing" do
      assert TableColumns.resolve(nil, spec()) == ~w(a b)
      assert TableColumns.resolve("garbage", spec()) == ~w(a b)
      assert TableColumns.resolve([], spec()) == []
    end

    test "a choice keeps its order and skips ids no longer offered" do
      assert TableColumns.resolve(~w(c gone a c), spec()) == ~w(c a)
    end

    test "a choice with nothing left shows the default" do
      assert TableColumns.resolve(~w(gone also_gone), spec()) == ~w(a b)
    end

    test "an empty site default is a choice too: no optional columns" do
      assert TableColumns.resolve(nil, spec(%{site_default: fn -> [] end})) == []
    end

    test "a choice or site default below the spec's minimum is not used" do
      keep_one = %{min: 1}
      assert TableColumns.resolve([], spec(keep_one)) == ~w(a b)

      assert TableColumns.resolve(nil, spec(Map.put(keep_one, :site_default, fn -> [] end))) ==
               ~w(a b)

      assert TableColumns.resolve(~w(c), spec(keep_one)) == ~w(c)
    end

    test "a spec's own defaults below its minimum fall back to every column" do
      assert TableColumns.resolve(nil, spec(%{defaults: [], min: 1})) == ~w(a b c d)
      assert TableColumns.default(spec(%{defaults: [], min: 1})) == ~w(a b c d)
    end

    test "the site's default wins over the spec's, when it still names a column" do
      assert TableColumns.resolve(nil, spec(%{site_default: fn -> ~w(d c) end})) == ~w(d c)
      assert TableColumns.resolve(nil, spec(%{site_default: fn -> ~w(gone) end})) == ~w(a b)
      assert TableColumns.resolve(nil, spec(%{site_default: fn -> nil end})) == ~w(a b)
    end

    test "without defaults, every column" do
      assert TableColumns.resolve(nil, Map.delete(spec(), :defaults)) == ~w(a b c d)
    end
  end

  describe "edits" do
    test "add appends an offered column once" do
      assert TableColumns.add(~w(a), "c", spec()) == ~w(a c)
      assert TableColumns.add(~w(a c), "c", spec()) == ~w(a c)
      assert TableColumns.add(~w(a), "forged", spec()) == ~w(a)
      assert TableColumns.add(~w(a), nil, spec()) == ~w(a)
    end

    test "remove keeps the spec's minimum" do
      assert TableColumns.remove(~w(a b), "a", spec()) == ~w(b)
      assert TableColumns.remove(~w(a), "a", spec()) == []
      assert TableColumns.remove(~w(a), "a", spec(%{min: 1})) == ~w(a)
      assert TableColumns.remove(~w(a), "c", spec()) == ~w(a)
    end

    test "reorder can reorder but never drop or add" do
      assert TableColumns.reorder(~w(a b c), ~w(c a b), spec()) == ~w(c a b)
      assert TableColumns.reorder(~w(a b c), ~w(c), spec()) == ~w(c a b)
      assert TableColumns.reorder(~w(a b), ~w(d b a b), spec()) == ~w(b a)
      assert TableColumns.reorder(~w(a b), "garbage", spec()) == ~w(a b)
    end
  end

  describe "per-column filters" do
    defp filter_spec(extra \\ %{}) do
      Map.merge(
        %{
          key: "test",
          columns: [
            %{id: "a", label: "A", filterable: true},
            %{id: "b", label: "B"},
            %{id: "c", label: "C", filterable: true}
          ]
        },
        extra
      )
    end

    defp socket(assigns) do
      %Phoenix.LiveView.Socket{assigns: Map.merge(%{__changed__: %{}}, assigns)}
    end

    test "events/1 adds the toggle only when asked" do
      refute "toggle_column_filter" in TableColumns.events()
      assert "toggle_column_filter" in TableColumns.events(filters: true)
      assert TableColumns.events() -- TableColumns.events(filters: true) == []
    end

    test "no choice is the spec's default_filters, an empty choice is none" do
      assert TableColumns.resolve_filters(nil, filter_spec()) == []

      assert TableColumns.resolve_filters(nil, filter_spec(%{default_filters: ~w(c b)})) ==
               ~w(c)

      assert TableColumns.resolve_filters([], filter_spec(%{default_filters: ~w(c)})) == []
    end

    test "a stored choice keeps only filterable, offered ids, once" do
      assert TableColumns.resolve_filters(~w(c b gone c a), filter_spec()) == ~w(c a)
      assert TableColumns.resolve_filters("garbage", filter_spec()) == []
    end

    test "toggle_filter turns a filterable column on and off, nothing else" do
      assert TableColumns.toggle_filter([], "a", filter_spec()) == ~w(a)
      assert TableColumns.toggle_filter(~w(a c), "a", filter_spec()) == ~w(c)
      assert TableColumns.toggle_filter([], "b", filter_spec()) == []
      assert TableColumns.toggle_filter([], "forged", filter_spec()) == []
      assert TableColumns.toggle_filter([], nil, filter_spec()) == []
    end

    test "filters_shown keeps the filters of shown columns, in column order" do
      assert TableColumns.filters_shown(~w(a c), ~w(c b)) == ~w(c)
      assert TableColumns.filters_shown(~w(c a), ~w(a b c)) == ~w(a c)
    end

    test "handle_event toggles the filters assign, and only with filters:" do
      s = socket(%{columns: ~w(a b), column_filters: []})

      toggled =
        TableColumns.handle_event(
          "toggle_column_filter",
          %{"column_id" => "a"},
          s,
          filter_spec(),
          :columns,
          filters: :column_filters
        )

      assert toggled.assigns.column_filters == ~w(a)
      assert toggled.assigns.columns == ~w(a b)

      untouched =
        TableColumns.handle_event(
          "toggle_column_filter",
          %{"column_id" => "a"},
          s,
          filter_spec(),
          :columns
        )

      assert untouched.assigns.column_filters == []
      assert untouched.assigns.columns == ~w(a b)
    end

    test "a filters: that is no separate assign is ignored" do
      s = socket(%{columns: ~w(a b), column_filters: []})

      for bad <- [false, true, nil, :columns, "column_filters"] do
        out =
          TableColumns.handle_event(
            "toggle_column_filter",
            %{"column_id" => "a"},
            s,
            filter_spec(),
            :columns,
            filters: bad
          )

        assert out.assigns == s.assigns
      end
    end

    test "reset with filters: resets both lists" do
      s = socket(%{columns: ~w(b), column_filters: ~w(a c)})
      spec = filter_spec(%{defaults: ~w(a b), default_filters: ~w(c)})

      reset =
        TableColumns.handle_event("reset_columns", %{}, s, spec, :columns,
          filters: :column_filters
        )

      assert reset.assigns.columns == ~w(a b)
      assert reset.assigns.column_filters == ~w(c)

      plain = TableColumns.handle_event("reset_columns", %{}, s, spec, :columns)
      assert plain.assigns.columns == ~w(a b)
      assert plain.assigns.column_filters == ~w(a c)
    end
  end
end
