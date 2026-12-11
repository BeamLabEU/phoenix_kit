defmodule PhoenixKitWeb.Components.Core.ConfirmButtonTest do
  use ExUnit.Case, async: true

  import Phoenix.Component, only: [sigil_H: 2]
  import Phoenix.LiveViewTest, only: [rendered_to_string: 1]
  import PhoenixKitWeb.Components.Core.ConfirmButton
  import PhoenixKitWeb.Components.Core.TableRowMenu
  import PhoenixKitWeb.Components.Core.ContextMenu, only: [context_menu_button: 1]

  defp doc(html), do: LazyHTML.from_fragment(html)
  defp attr(doc, sel, name), do: doc |> LazyHTML.query(sel) |> LazyHTML.attribute(name)
  defp count(doc, sel), do: doc |> LazyHTML.query(sel) |> Enum.count()

  describe "confirm_button/1" do
    test "a button carrying the two-step marker, its event and values untouched" do
      assigns = %{}

      d =
        doc(
          rendered_to_string(~H"""
          <.confirm_button
            id="t1"
            phx-click="trash"
            phx-value-uuid="u1"
            phx-target="#c"
            icon="hero-trash"
            label="Move to trash"
          />
          """)
        )

      assert attr(d, "button#t1", "type") == ["button"]
      assert attr(d, "button#t1", "phx-click") == ["trash"]
      assert attr(d, "button#t1", "phx-value-uuid") == ["u1"]
      assert attr(d, "button#t1", "phx-target") == ["#c"]
      assert attr(d, "button#t1", "data-pk-two-step") == ["Confirm? Move to trash"]
      assert attr(d, "button#t1", "data-pk-two-step-timeout") == ["3000"]
      assert [mounted] = attr(d, "button#t1", "phx-mounted")
      assert mounted =~ "ignore_attrs"
      assert mounted =~ "data-pk-armed"

      [class] = attr(d, "button#t1", "class")
      assert class =~ "btn-ghost"
      assert class =~ "btn-sm"
      assert class =~ "data-[pk-armed]:bg-error"

      # Both labels in one grid cell: the wider one sets the width.
      assert LazyHTML.text(d) =~ "Move to trash"
      assert d |> LazyHTML.query("[data-pk-two-step-armed]") |> LazyHTML.text() =~ "Confirm?"
      assert count(d, "[data-pk-two-step-armed].invisible") == 1
      assert count(d, ".hero-trash") == 1
    end

    test "confirm_label, variant, size and timeout" do
      assigns = %{}

      d =
        doc(
          rendered_to_string(~H"""
          <.confirm_button
            phx-click="x"
            label="Detach"
            confirm_label="Sure?"
            variant="outline"
            size="xs"
            timeout={5000}
          />
          """)
        )

      assert attr(d, "button", "data-pk-two-step") == ["Sure? Detach"]
      assert attr(d, "button", "data-pk-two-step-timeout") == ["5000"]
      [class] = attr(d, "button", "class")
      assert class =~ "btn-outline"
      assert class =~ "btn-xs"
      assert d |> LazyHTML.query("[data-pk-two-step-armed]") |> LazyHTML.text() =~ "Sure?"
    end

    test "icon_only: the label is for screen readers, the armed label an overlay" do
      assigns = %{}

      d =
        doc(
          rendered_to_string(~H"""
          <.confirm_button phx-click="x" icon="hero-x-mark" icon_only label="Remove Ann" />
          """)
        )

      assert d |> LazyHTML.query(".sr-only") |> LazyHTML.text() == "Remove Ann"
      assert count(d, "[data-pk-two-step-armed].absolute") == 1
    end

    test "disabled passes through" do
      assigns = %{}
      html = rendered_to_string(~H|<.confirm_button phx-click="x" label="Go" disabled />|)
      assert attr(doc(html), "button", "disabled") != []
    end
  end

  describe "confirm_attrs/2" do
    test "data-confirm with the dialog's words" do
      assert confirm_attrs("Delete it?") == %{
               "data-confirm" => "Delete it?",
               "data-pk-confirm-label" => "Confirm",
               "data-pk-confirm-cancel" => "Cancel"
             }

      attrs = confirm_attrs("It goes.", title: "Delete forever?", label: "Delete", danger: true)
      assert attrs["data-pk-confirm-title"] == "Delete forever?"
      assert attrs["data-pk-confirm-label"] == "Delete"
      assert attrs["data-pk-confirm-danger"] == ""
      refute Map.has_key?(confirm_attrs("x", danger: false), "data-pk-confirm-danger")
    end
  end

  describe "row menu items" do
    test "confirm asks in the dialog, naming the item's own label" do
      assigns = %{}

      d =
        doc(
          rendered_to_string(~H"""
          <.table_row_menu id="m1">
            <.table_row_menu_button
              phx-click="delete"
              label="Delete"
              variant="error"
              confirm="Delete this user?"
            />
            <.table_row_menu_link href="/x" label="Leave" confirm="Leave?" />
          </.table_row_menu>
          """)
        )

      assert attr(d, "button[phx-click=delete]", "data-confirm") == ["Delete this user?"]
      assert attr(d, "button[phx-click=delete]", "data-pk-confirm-label") == ["Delete"]
      assert attr(d, "button[phx-click=delete]", "data-pk-confirm-danger") == [""]
      assert attr(d, "a[href='/x']", "data-confirm") == ["Leave?"]
      assert attr(d, "a[href='/x']", "data-pk-confirm-danger") == []
    end

    test "two_step makes the item the two-step button" do
      assigns = %{}

      d =
        doc(
          rendered_to_string(~H"""
          <.table_row_menu id="m1">
            <.table_row_menu_button phx-click="trash" label="Move to trash" two_step />
          </.table_row_menu>
          """)
        )

      assert attr(d, "button[phx-click=trash]", "data-pk-two-step") == ["Confirm? Move to trash"]
      assert d |> LazyHTML.query("[data-pk-two-step-armed]") |> LazyHTML.text() =~ "Confirm?"
      assert attr(d, "button[phx-click=trash]", "data-confirm") == []
    end

    test "an item without either renders as before" do
      assigns = %{}

      d =
        doc(
          rendered_to_string(~H"""
          <.table_row_menu id="m1"><.table_row_menu_button phx-click="x" label="X" /></.table_row_menu>
          """)
        )

      assert attr(d, "button[phx-click=x]", "data-confirm") == []
      assert attr(d, "button[phx-click=x]", "data-pk-two-step") == []
    end

    test "a context menu item takes confirm too" do
      assigns = %{}

      d =
        doc(
          rendered_to_string(~H"""
          <.context_menu_button phx-click="delete" label="Delete" confirm="Delete it?" />
          """)
        )

      assert attr(d, "button", "data-confirm") == ["Delete it?"]
    end
  end
end
