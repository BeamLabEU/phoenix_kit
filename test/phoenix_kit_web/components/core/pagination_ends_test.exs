defmodule PhoenixKitWeb.Components.Core.PaginationEndsTest do
  @moduledoc """
  `pagination_controls ends`: page 1 and the last page always a press away,
  a gap where pages are left out. And what the bar and the size selector
  take for a view that pages with events (a LiveComponent).
  """
  use ExUnit.Case, async: true

  import Phoenix.Component
  import Phoenix.LiveViewTest

  alias PhoenixKitWeb.Components.Core.Pagination

  describe "page_entries/3 with ends" do
    test "the current page and its neighbours between the two ends" do
      assert Pagination.page_entries(26, 51, true) == [1, :gap, 25, 26, 27, :gap, 51]
    end

    test "near an end there is no gap on that side" do
      assert Pagination.page_entries(1, 51, true) == [1, 2, :gap, 51]
      assert Pagination.page_entries(51, 51, true) == [1, :gap, 50, 51]
      assert Pagination.page_entries(3, 51, true) == [1, 2, 3, 4, :gap, 51]
    end

    test "a gap of one page shows that page instead" do
      assert Pagination.page_entries(4, 7, true) == [1, 2, 3, 4, 5, 6, 7]
    end

    test "few pages, and a page out of range" do
      assert Pagination.page_entries(1, 1, true) == [1]
      assert Pagination.page_entries(2, 2, true) == [1, 2]
      assert Pagination.page_entries(99, 5, true) == [1, :gap, 4, 5]
      assert Pagination.page_entries(1, 0, true) == [1]
    end

    test "without ends it is the old window" do
      assert Pagination.page_entries(26, 51, false) == [24, 25, 26, 27, 28]
    end
  end

  test "ends with events: page buttons for both ends, the gap not a button" do
    assigns = %{}

    html =
      rendered_to_string(~H"""
      <Pagination.pagination_controls
        page={26}
        total_pages={51}
        on_page="set_page"
        target="#browser"
        ends
      />
      """)

    doc = LazyHTML.from_fragment(html)
    buttons = LazyHTML.query(doc, "button[phx-click=set_page][phx-target='#browser']")

    # Prev, 1, 25, 26, 27, 51, Next.
    assert LazyHTML.attribute(buttons, "phx-value-page") == ~w(25 1 25 26 27 51 27)
    assert doc |> LazyHTML.query("[aria-hidden=true]") |> Enum.count() == 2

    assert doc
           |> LazyHTML.query("button[aria-current=page]")
           |> LazyHTML.attribute("phx-value-page") ==
             ["26"]

    # On a phone only the arrows: the words hide below `sm`, kept as labels.
    assert doc
           |> LazyHTML.query("button[aria-label=Prev] span.hidden.sm\\:inline")
           |> Enum.count() ==
             1
  end

  test "ends with links patches to every page shown" do
    assigns = %{}

    html =
      rendered_to_string(~H"""
      <Pagination.pagination_controls
        page={1}
        total_pages={9}
        build_url={&"/x?page=#{&1}"}
        ends
      />
      """)

    hrefs = html |> LazyHTML.from_fragment() |> LazyHTML.query("a") |> LazyHTML.attribute("href")
    assert hrefs == ~w(/x?page=1 /x?page=2 /x?page=9 /x?page=2)
  end

  test "ends with neither links nor events raises" do
    assigns = %{}

    assert_raise ArgumentError, fn ->
      rendered_to_string(~H"""
      <Pagination.pagination_controls page={1} total_pages={3} ends />
      """)
    end
  end

  describe "pagination_bar for a LiveComponent" do
    defp bar(extra) do
      assigns = %{extra: extra}

      ~H"""
      <Pagination.pagination_bar
        id="files-pagination"
        page={2}
        total_pages={4}
        total_count={150}
        per_page={36}
        on_page="set_page"
        target="#browser"
        ends
        options={[25, 50, 100]}
        auto
        fit={:grid}
        fit_key="grid|folders|here"
        table_id="files-grid"
        size_label="Per page"
        noun_plural="files"
        {@extra}
      />
      """
      |> rendered_to_string()
      |> LazyHTML.from_fragment()
    end

    test "pages with events and sends the size to the same target" do
      doc = bar(%{})

      assert doc
             |> LazyHTML.query("button[phx-click=set_page][phx-target='#browser']")
             |> Enum.any?()

      assert doc
             |> LazyHTML.query("form[phx-change=change_per_page][phx-target='#browser']")
             |> Enum.count() == 1

      assert doc |> LazyHTML.query("label") |> LazyHTML.text() == "Per page"
    end

    test "Auto over a grid: the hook measures the grid, the odd size stays out of the list" do
      doc = bar(%{})
      select = LazyHTML.query(doc, "select#files-pagination-per-page")

      assert LazyHTML.attribute(select, "data-fit") == ["grid"]
      assert LazyHTML.attribute(select, "data-table-id") == ["files-grid"]
      assert LazyHTML.attribute(select, "data-auto") == ["true"]
      assert LazyHTML.attribute(select, "data-fit-key") == ["grid|folders|here"]

      values = doc |> LazyHTML.query("option") |> LazyHTML.attribute("value")
      assert values == ~w(25 50 100 auto)
      assert doc |> LazyHTML.query("option[selected]") |> LazyHTML.attribute("value") == ["auto"]
    end

    test "shows the range of what is on the page" do
      text = bar(%{}) |> LazyHTML.text()
      assert text =~ "Showing 37 to 72 of 150 files"
    end
  end

  test "the selector keeps its old label and has no target or fit by default" do
    assigns = %{}

    doc =
      rendered_to_string(~H"""
      <Pagination.page_size_selector value={25} />
      """)
      |> LazyHTML.from_fragment()

    assert doc |> LazyHTML.query("label") |> LazyHTML.text() == "Rows per page"
    assert doc |> LazyHTML.query("form[phx-target]") |> Enum.count() == 0
    assert doc |> LazyHTML.query("select[data-fit]") |> Enum.count() == 0
  end
end
