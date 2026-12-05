defmodule PhoenixKitWeb.Components.Core.TableRowMenuTest do
  use ExUnit.Case, async: true

  import Phoenix.Component, only: [sigil_H: 2]
  import Phoenix.LiveViewTest, only: [rendered_to_string: 1]
  import PhoenixKitWeb.Components.Core.TableRowMenu

  defp trigger_html(extra_attrs) do
    assigns = %{extra: extra_attrs}

    html =
      rendered_to_string(~H"""
      <.table_row_menu id="m1" {@extra}>
        <.table_row_menu_button phx-click="x" label="X" />
      </.table_row_menu>
      """)

    html
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("[data-row-menu-trigger]")
  end

  defp trigger_class(extra_attrs) do
    extra_attrs |> trigger_html() |> LazyHTML.attribute("class") |> hd()
  end

  defp trigger_icon_class(extra_attrs) do
    extra_attrs
    |> trigger_html()
    |> LazyHTML.query("span")
    |> LazyHTML.attribute("class")
    |> hd()
  end

  describe "trigger_size" do
    test "defaults to xs: the same classes in the same order, and the same icon, as before" do
      # Same tokens as the trigger rendered before `trigger_size` existed. (The
      # old class attribute also ended in a space, `"... btn-circle "`; that
      # whitespace is not reproduced.)
      assert trigger_class([]) |> String.split() == ~w(btn btn-xs btn-ghost btn-circle)
      assert trigger_icon_class([]) == "hero-ellipsis-vertical w-4 h-4"

      # and asking for "xs" is asking for the default
      assert trigger_html(trigger_size: "xs") |> LazyHTML.to_html() ==
               trigger_html([]) |> LazyHTML.to_html()
    end

    test "sm and md swap the size class instead of adding to btn-xs" do
      # In the built CSS `.btn-xs` sorts after `.btn-sm`, so a trigger carrying
      # both renders 24px: the size has to be REPLACED, never appended.
      sm = trigger_class(trigger_size: "sm")
      assert sm =~ "btn-sm"
      refute sm =~ "btn-xs"

      md = trigger_class(trigger_size: "md")
      assert md =~ "btn-md"
      refute md =~ "btn-xs"
      refute md =~ "btn-sm"
    end

    test "the icon grows with the trigger" do
      assert trigger_icon_class([]) =~ "w-4 h-4"
      assert trigger_icon_class(trigger_size: "sm") =~ "w-5 h-5"
      assert trigger_icon_class(trigger_size: "md") =~ "w-6 h-6"
    end

    test "trigger_class is still appended after the size class" do
      assert trigger_class(trigger_size: "sm", trigger_class: "extra-x") =~ "btn-sm"
      assert trigger_class(trigger_size: "sm", trigger_class: "extra-x") =~ "extra-x"
    end

    test "the size classes are literals in the source, so Tailwind's scanner sees them" do
      source = File.read!("lib/phoenix_kit_web/components/core/table_row_menu.ex")

      for size <- ["btn-xs", "btn-sm", "btn-md"] do
        literal = "btn #{size} btn-ghost btn-circle"
        assert source =~ ~s("#{literal}"), "expected the literal #{literal} in table_row_menu.ex"
      end
    end
  end

  defp doc(html), do: LazyHTML.from_fragment(html)
  defp attr(doc, sel, name), do: doc |> LazyHTML.query(sel) |> LazyHTML.attribute(name)

  describe "trigger slot" do
    test "replaces the ⋮ with the slot, still the hook's trigger button" do
      assigns = %{}

      d =
        doc(
          rendered_to_string(~H"""
          <.table_row_menu id="s1" label="Change status" trigger_class="extra-y">
            <:trigger><span class="badge">Published</span></:trigger>
            <.table_row_menu_choice label="Draft" phx-click="x" />
          </.table_row_menu>
          """)
        )

      [button] = d |> LazyHTML.query("button[data-row-menu-trigger]") |> Enum.to_list()
      html = LazyHTML.to_html(button)
      assert html =~ ~s(<span class="badge">Published</span>)
      refute html =~ "hero-ellipsis-vertical"
      assert attr(d, "[data-row-menu-trigger]", "aria-haspopup") == ["menu"]
      assert attr(d, "[data-row-menu-trigger]", "aria-expanded") == ["false"]
      assert attr(d, "[data-row-menu-trigger]", "title") == ["Change status"]
      # The badge's own text names the button; the label follows it for screen readers.
      assert attr(d, "[data-row-menu-trigger]", "aria-label") == []

      assert d |> LazyHTML.query("[data-row-menu-trigger] .sr-only") |> LazyHTML.text() =~
               "Change status"

      assert hd(attr(d, "[data-row-menu-trigger]", "class")) =~ "extra-y"
      assert attr(d, "#s1", "phx-hook") == ["RowMenu"]
      # Not the row's right-click menu: that stays the ⋮ one.
      assert attr(d, "#s1", "data-row-menu-no-context") == [""]
      assert d |> LazyHTML.query("#s1-content[data-row-menu-content]") |> Enum.count() == 1
    end

    test "without it the ⋮ trigger is unchanged" do
      html = trigger_html([]) |> LazyHTML.to_html()
      assert html =~ "hero-ellipsis-vertical"
      assert html =~ ~s(aria-label="Actions")
      refute html =~ "sr-only"

      assigns = %{}

      plain =
        rendered_to_string(~H"""
        <.table_row_menu id="p1"><.table_row_menu_button label="X" /></.table_row_menu>
        """)

      refute plain =~ "data-row-menu-no-context"
    end
  end

  describe "table_row_menu_choice" do
    defp choice_doc(selected) do
      assigns = %{selected: selected}

      doc(
        rendered_to_string(~H"""
        <.table_row_menu_choice
          label="Draft"
          dot_class="bg-warning"
          selected={@selected}
          phx-click="change_status"
          phx-value-status="draft"
        />
        """)
      )
    end

    test "an unselected choice: radio item, dot, clickable, no tick" do
      d = choice_doc(false)
      assert attr(d, "li", "role") == ["none"]
      assert attr(d, "button", "role") == ["menuitemradio"]
      assert attr(d, "button", "aria-checked") == ["false"]
      assert attr(d, "button", "disabled") == []
      assert attr(d, "button", "phx-click") == ["change_status"]
      assert attr(d, "button", "phx-value-status") == ["draft"]
      assert hd(attr(d, "button > span[aria-hidden]", "class")) =~ "bg-warning"
      assert LazyHTML.text(d) =~ "Draft"
      refute LazyHTML.to_html(d) =~ "hero-check"
    end

    test "the selected choice is ticked and checked, focusable but inert" do
      d = choice_doc(true)
      assert attr(d, "button", "aria-checked") == ["true"]
      # Not `disabled`: arrow keys and screen readers must still reach the
      # current value. aria-disabled says it does nothing, and nothing is sent.
      assert attr(d, "button", "disabled") == []
      assert attr(d, "button", "aria-disabled") == ["true"]
      assert attr(d, "button", "phx-click") == []
      assert attr(d, "button", "phx-value-status") == []
      assert LazyHTML.to_html(d) =~ "hero-check"
    end

    test "a choice disabled without being selected stays disabled and strips live bindings" do
      assigns = %{}

      d =
        doc(
          rendered_to_string(
            ~H|<.table_row_menu_choice label="A" disabled phx-click="x" data-confirm="Sure?" />|
          )
        )

      assert attr(d, "button", "disabled") == [""]
      assert attr(d, "button", "aria-disabled") == []
      assert attr(d, "button", "phx-click") == []
      assert attr(d, "button", "data-confirm") == []
    end

    test "no dot without dot_class" do
      assigns = %{}
      html = rendered_to_string(~H|<.table_row_menu_choice label="A" />|)
      refute html =~ "rounded-full"
    end
  end

  describe "table_row_menu_submenu" do
    test "an entry that opens a side list holding the items" do
      assigns = %{}

      d =
        doc(
          rendered_to_string(~H"""
          <.table_row_menu id="m2">
            <.table_row_menu_submenu label="Change status" icon="hero-arrow-path">
              <.table_row_menu_choice label="Draft" selected />
              <.table_row_menu_choice label="Archived" />
            </.table_row_menu_submenu>
          </.table_row_menu>
          """)
        )

      assert d |> LazyHTML.query("[data-row-menu-content] > li[data-pk-submenu]") |> Enum.count() ==
               1

      assert attr(d, "[data-pk-submenu-toggle]", "role") == ["menuitem"]
      assert attr(d, "[data-pk-submenu-toggle]", "aria-haspopup") == ["menu"]
      assert attr(d, "[data-pk-submenu-toggle]", "aria-expanded") == ["false"]
      assert d |> LazyHTML.query("[data-pk-submenu-toggle]") |> LazyHTML.text() =~ "Change status"
      assert attr(d, "[data-pk-submenu-list]", "role") == ["menu"]
      assert attr(d, "[data-pk-submenu-list]", "aria-label") == ["Change status"]
      assert hd(attr(d, "[data-pk-submenu-list]", "class")) =~ "hidden"

      assert d |> LazyHTML.query("[data-pk-submenu-list] [role=menuitemradio]") |> Enum.count() ==
               2

      # Shown by hover or by `data-open` (the script's state), never by focus
      # alone: a focused entry whose list was closed with Esc/← stays closed.
      list_class = hd(attr(d, "[data-pk-submenu-list]", "class"))
      assert list_class =~ "group-hover/pksub:block"
      assert list_class =~ "group-data-[open]/pksub:block"
      refute list_class =~ "focus"
      # Logical sides, so a right-to-left page opens it on the left.
      assert list_class =~ "start-full"
      refute list_class =~ "left-full"
      assert list_class =~ "group-data-[flip]/pksub:end-full"

      # The popover's UA `overflow: auto` would clip the side list.
      assert hd(attr(d, "[data-row-menu-content]", "class")) =~
               "has-[[data-pk-submenu]]:overflow-visible"
    end
  end
end
