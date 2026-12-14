defmodule PhoenixKit.Integration.Users.PermissionsMatrixPhoneTest do
  @moduledoc """
  On a phone the pinned first column of the permissions matrix is capped, so
  the role columns scroll beside it instead of being covered, and the toggle
  buttons keep a touch-sized target. From `md` up the column is unchanged.

  On every screen the header row with the role names is pinned to the top of the
  table's own scroll area, so it stays in view however long the list is.
  """
  use PhoenixKitWeb.ConnCase, async: true

  alias PhoenixKit.Utils.Routes

  setup %{conn: conn} do
    {admin, _token} = create_admin_user()
    {:ok, conn: log_in_user(conn, admin)}
  end

  defp classes(node), do: node |> Floki.attribute("class") |> List.first() |> String.split()

  test "the pinned first column is capped on small screens and unchanged from md up", %{
    conn: conn
  } do
    {:ok, view, _html} = live(conn, Routes.path("/admin/users/permissions"))
    doc = view |> render() |> Floki.parse_document!()

    header = doc |> Floki.find("table thead th") |> hd()
    body_cells = Floki.find(doc, "table tbody tr > td:first-child[title]")
    total = doc |> Floki.find("table tbody tr:last-child > td") |> hd()

    assert body_cells != []

    for cell <- [header, total | body_cells] do
      cls = classes(cell)
      assert "sticky" in cls
      assert "left-0" in cls
      assert "max-md:max-w-[40vw]" in cls
      assert "max-md:break-words" in cls
      # the single-line column only from md up, so a long label wraps on a phone
      assert "md:whitespace-nowrap" in cls
      refute "whitespace-nowrap" in cls
    end

    # a pinned cell is opaque on a phone, or the scrolled columns show through
    assert "max-md:bg-primary" in classes(header)
    assert "max-md:bg-base-100" in classes(total)

    # the full label stays reachable when it wraps
    assert Enum.all?(body_cells, &(Floki.attribute(&1, "title") != [""]))
  end

  test "the role names stay pinned to the top of the table's own scroll area", %{conn: conn} do
    {:ok, view, _html} = live(conn, Routes.path("/admin/users/permissions"))
    doc = view |> render() |> Floki.parse_document!()

    # The table scrolls in its own area, both ways, no taller than the screen: a cell
    # pins to the nearest scroller, and the wrapper has to scroll sideways anyway.
    [wrapper] =
      doc
      |> Floki.find("div")
      |> Enum.filter(fn {_tag, _attrs, children} ->
        Enum.any?(children, &match?({"table", _, _}, &1))
      end)

    wrapper_classes = classes(wrapper)
    assert "overflow-auto" in wrapper_classes
    assert Enum.any?(wrapper_classes, &String.starts_with?(&1, "max-h-["))
    refute "overflow-y-clip" in wrapper_classes

    # The component's pinned header, with the striped rows kept.
    table = classes(doc |> Floki.find("table") |> hd())
    assert "table-pin-rows" in table
    assert "table-zebra" in table

    # The variant paints the header row in the page's background and puts it level with
    # the pinned first column: the row carries the header colour and the header is lifted.
    assert "z-10" in classes(doc |> Floki.find("table thead") |> hd())
    assert "bg-primary" in classes(doc |> Floki.find("table thead tr") |> hd())

    # The pinned first column stays under the header.
    body_cell = doc |> Floki.find("table tbody tr > td:first-child[title]") |> hd()
    assert "z-[1]" in classes(body_cell)
  end

  test "a section heading keeps its label at the left edge while the columns scroll", %{
    conn: conn
  } do
    {:ok, view, _html} = live(conn, Routes.path("/admin/users/permissions"))
    doc = view |> render() |> Floki.parse_document!()

    rows = Floki.find(doc, "table tbody tr[data-section-row]")
    # Full Access, Core Sections, Integrations, Feature Modules (Custom only with host keys)
    assert length(rows) >= 4

    for row <- rows do
      # One cell across the whole table: pinning the cell does nothing, so the label is
      # what is pinned, at the cell's own padding.
      [cell] = Floki.find(row, "td")
      refute "sticky" in classes(cell)

      [label] = Floki.find(cell, "span")
      assert "sticky" in classes(label)
      assert "left-3" in classes(label)
      assert "inline-block" in classes(label)
      assert Floki.text(label) != ""
    end

    assert rows |> hd() |> Floki.text() =~ "Full Access"
  end

  test "an editable toggle is at least 44px square on small screens", %{conn: conn} do
    {:ok, view, _html} = live(conn, Routes.path("/admin/users/permissions"))
    doc = view |> render() |> Floki.parse_document!()

    toggles = Floki.find(doc, ~s(button[phx-click="toggle_permission"]))
    assert toggles != []

    for toggle <- toggles do
      cls = classes(toggle)
      # min-h-11 / min-w-11 = 2.75rem = 44px, the touch-target guidance
      assert "max-md:min-h-11" in cls
      assert "max-md:min-w-11" in cls
      assert "max-md:inline-flex" in cls
    end
  end
end
