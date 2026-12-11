defmodule PhoenixKitWeb.Live.PageHeadingResetTest do
  @moduledoc """
  Core's admin `on_mount` clears `page_heading` / `page_heading_path` on every
  `handle_params` after the first, so a heading set for one live action does
  not outlive a `push_patch` to another. The first `handle_params` (the
  initial render) keeps what `mount/3` set.
  """
  use PhoenixKitWeb.ConnCase, async: false

  @path "/phoenix_kit/admin/__test/page-heading-probe"

  defp title(html) do
    html |> Floki.parse_document!() |> Floki.find("#pk-header-title")
  end

  setup %{conn: conn} do
    {admin, _} = create_admin_user()
    %{conn: log_in_user(conn, admin)}
  end

  test "the heading set in mount survives the initial render", %{conn: conn} do
    {:ok, lv, html} = live(conn, @path)

    assert html =~ ~s(heading=&quot;Copper&quot;)
    assert [el] = title(html)
    assert Floki.text(el) == "Copper"
    assert Floki.attribute(el, "href") == ["/phoenix_kit/admin/projects/1"]

    # Connected render too (mount + first handle_params run again).
    assert [el] = title(render(lv))
    assert Floki.text(el) == "Copper"
  end

  test "a patch clears a heading the page does not set again", %{conn: conn} do
    {:ok, lv, _html} = live(conn, @path)

    html = render_patch(lv, @path <> "?tab=other")

    assert html =~ "heading=nil"
    assert [el] = title(html)
    # Back to page_title, plain text, no stale link to the record.
    assert Floki.text(el) == "Edit Copper"
    assert Floki.attribute(el, "href") == []
  end

  test "a page that sets the heading in handle_params keeps it across patches", %{conn: conn} do
    {:ok, lv, _html} = live(conn, @path <> "?heading=Tin")

    assert [el] = title(render(lv))
    assert Floki.text(el) == "Tin"

    html = render_patch(lv, @path <> "?heading=Zinc")
    assert [el] = title(html)
    assert Floki.text(el) == "Zinc"
  end
end
