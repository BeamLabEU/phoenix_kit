defmodule PhoenixKitWeb.Components.Core.CursorPagerTest do
  @moduledoc """
  Render tests for `<.cursor_pager>`: links or events per side, a side with
  no page renders disabled, labels, the middle slot, and nothing at all
  when there is no other page.
  """
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest, only: [rendered_to_string: 1]
  import Phoenix.Component, only: [sigil_H: 2]
  import PhoenixKitWeb.Components.Core.Pagination, only: [cursor_pager: 1]

  test "events mode: an enabled side is a button with the event and target" do
    assigns = %{}

    html =
      rendered_to_string(~H"""
      <.cursor_pager
        has_prev={true}
        has_next={true}
        on_prev="prev_page"
        on_next="next_page"
        target="#list"
      >
        Page 2
      </.cursor_pager>
      """)

    assert html =~ ~s(phx-click="prev_page")
    assert html =~ ~s(phx-click="next_page")
    assert html =~ ~s(phx-target="#list")
    assert html =~ "Previous"
    assert html =~ "Next"
    assert html =~ "Page 2"
    refute html =~ "disabled"
  end

  test "a side with no page is a disabled button with no event" do
    assigns = %{}

    html =
      rendered_to_string(~H"""
      <.cursor_pager has_prev={false} has_next={true} on_prev="prev_page" on_next="next_page" />
      """)

    refute html =~ ~s(phx-click="prev_page")
    assert html =~ ~s(phx-click="next_page")
    assert html =~ "disabled"
  end

  test "links mode patches, with rel" do
    assigns = %{}

    html =
      rendered_to_string(~H"""
      <.cursor_pager has_prev={true} has_next={true} prev_path="/x?before=1" next_path="/x?after=9" />
      """)

    assert html =~ ~s(href="/x?before=1")
    assert html =~ ~s(href="/x?after=9")
    assert html =~ ~s(data-phx-link="patch")
    assert html =~ ~s(rel="prev")
    assert html =~ ~s(rel="next")
  end

  test "newer_older labels" do
    assigns = %{}

    html =
      rendered_to_string(~H"""
      <.cursor_pager has_prev={true} has_next={true} on_prev="a" on_next="b" labels={:newer_older} />
      """)

    assert html =~ "Newer"
    assert html =~ "Older"
    refute html =~ "Previous"
  end

  test "no other page and no middle renders nothing" do
    assigns = %{}

    html =
      rendered_to_string(~H"""
      <.cursor_pager has_prev={false} has_next={false} on_prev="a" on_next="b" />
      """)

    refute html =~ "<div"
  end
end
