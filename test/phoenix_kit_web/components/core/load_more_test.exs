defmodule PhoenixKitWeb.Components.Core.LoadMoreTest do
  @moduledoc """
  Render tests for `<.load_more>`. Pins three branches:

  - total=0 → component renders nothing (empty list / not loaded yet)
  - 0<loaded<total → status line + Load more button
  - loaded>=total → status line only, no button (fully loaded)
  """
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest, only: [rendered_to_string: 1]
  import Phoenix.Component, only: [sigil_H: 2]
  import PhoenixKitWeb.Components.Core.Pagination, only: [load_more: 1]

  describe "load_more/1" do
    test "total=0 renders nothing" do
      assigns = %{}

      result =
        rendered_to_string(~H"""
        <.load_more loaded={0} total={0} />
        """)

      refute result =~ "Showing"
      refute result =~ "Load more"
    end

    test "loaded < total → status text + Load more button" do
      assigns = %{}

      result =
        rendered_to_string(~H"""
        <.load_more loaded={50} total={120} noun_plural="projects" />
        """)

      assert result =~ "Showing 50 of 120 projects"
      assert result =~ "Load more"
      assert result =~ ~s(phx-click="load_more")
      assert result =~ ~s(phx-disable-with="Loading…")
    end

    test "loaded >= total → status text but no button" do
      assigns = %{}

      result =
        rendered_to_string(~H"""
        <.load_more loaded={120} total={120} noun_plural="projects" />
        """)

      assert result =~ "Showing 120 of 120 projects"
      refute result =~ ~s(>Load more</button>)
    end

    test "custom on_load_more rewires the click event" do
      assigns = %{}

      result =
        rendered_to_string(~H"""
        <.load_more loaded={10} total={50} on_load_more="my_load_event" />
        """)

      assert result =~ ~s(phx-click="my_load_event")
    end

    test "extra attributes ride along to the button" do
      # A page with more than one load-more list needs to tell its handler
      # which list was clicked; without a passthrough each list would need
      # an event name of its own.
      assigns = %{}

      result =
        rendered_to_string(~H"""
        <.load_more loaded={10} total={50} on_load_more="load_more_rows" phx-value-field="title" />
        """)

      assert result =~ ~s(phx-value-field="title")
      assert result =~ ~s(phx-click="load_more_rows")
    end

    test "loaded == 0 with total > 0 renders the button" do
      assigns = %{}

      result =
        rendered_to_string(~H"""
        <.load_more loaded={0} total={5} noun_plural="items" />
        """)

      assert result =~ "Showing 0 of 5 items"
      assert result =~ "Load more"
    end
  end

  describe "load_more/1 without a total" do
    test "has_more shows the button and no Showing line" do
      assigns = %{}

      result =
        rendered_to_string(~H"""
        <.load_more loaded={25} has_more={true} />
        """)

      assert result =~ "Load more"
      refute result =~ "Showing"
    end

    test "has_more=false with rows loaded keeps the footer, without a button" do
      assigns = %{}

      result =
        rendered_to_string(~H"""
        <.load_more id="lm" loaded={25} has_more={false} infinite />
        """)

      assert result =~ ~s(id="lm")
      refute result =~ "Load more"
      refute result =~ "InfiniteScroll"
    end

    test "nothing loaded and nothing more renders nothing" do
      assigns = %{}

      result =
        rendered_to_string(~H"""
        <.load_more loaded={0} has_more={false} />
        """)

      refute result =~ "<div"
    end

    test "infinite with has_more attaches the hook" do
      assigns = %{}

      result =
        rendered_to_string(~H"""
        <.load_more id="lm" loaded={25} has_more={true} infinite cursor="c2" />
        """)

      assert result =~ ~s(phx-hook="InfiniteScroll")
      assert result =~ ~s(data-cursor="c2")
    end

    test "has_more wins over loaded < total when both are given" do
      assigns = %{}

      result =
        rendered_to_string(~H"""
        <.load_more loaded={10} total={50} has_more={false} />
        """)

      assert result =~ "Showing 10 of 50"
      refute result =~ "Load more"
    end

    test "has_more=true shows the button even when total says 0" do
      assigns = %{}

      result =
        rendered_to_string(~H"""
        <.load_more id="lm" loaded={0} total={0} has_more={true} infinite />
        """)

      assert result =~ "Load more"
      assert result =~ ~s(phx-hook="InfiniteScroll")
    end

    test "target is the button's phx-target" do
      assigns = %{}

      result =
        rendered_to_string(~H"""
        <.load_more loaded={10} total={50} target="#browser" />
        """)

      assert result =~ ~s(phx-target="#browser")
    end

    test "neither total nor has_more raises" do
      assigns = %{}

      assert_raise ArgumentError, ~r/total. or .has_more/, fn ->
        rendered_to_string(~H"""
        <.load_more loaded={10} />
        """)
      end
    end
  end
end
