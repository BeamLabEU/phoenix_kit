defmodule PhoenixKitWeb.Components.Core.SortableTest do
  @moduledoc """
  Render tests for `<.sortable_tbody>` and `<.sortable_row>`. These
  components encode the wire-format the `SortableGrid` JS hook reads.
  The tests pin the hook identifier, data attributes, and the
  enable/disable branch.
  """
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest, only: [rendered_to_string: 1]
  import Phoenix.Component, only: [sigil_H: 2]
  import PhoenixKitWeb.Components.Core.Sortable

  describe "sortable_tbody/1" do
    test "enabled attaches SortableGrid hook + data attrs" do
      assigns = %{}

      result =
        rendered_to_string(~H"""
        <.sortable_tbody id="projects-body" event="reorder_projects">
          <tr>
            <td>row</td>
          </tr>
        </.sortable_tbody>
        """)

      assert result =~ ~s(id="projects-body")
      assert result =~ ~s(phx-hook="SortableGrid")
      assert result =~ ~s(data-sortable="true")
      assert result =~ ~s(data-sortable-event="reorder_projects")
      assert result =~ ~s(data-sortable-items=".sortable-item")
      assert result =~ ~s(data-sortable-handle=".pk-drag-handle")
      assert result =~ "<tr>"
      assert result =~ "<td>row</td>"
    end

    test "disabled omits the hook and data-sortable but keeps the event attr" do
      assigns = %{}

      result =
        rendered_to_string(~H"""
        <.sortable_tbody id="projects-body" event="reorder_projects" enabled={false}>
          <tr>
            <td>row</td>
          </tr>
        </.sortable_tbody>
        """)

      refute result =~ ~s(phx-hook="SortableGrid")
      refute result =~ ~s(data-sortable="true")
      # A disabled tbody carries NO sortable attrs at all: the inert
      # `data-sortable-handle=".pk-drag-handle"` used to render even when
      # disabled, which broke consumers' honest `refute =~ "pk-drag-handle"`
      # assertions (phoenix_kit_projects' DnD-truncation test) and shipped
      # meaningless attributes to the client.
      refute result =~ "data-sortable-event"
      refute result =~ "data-sortable-items"
      refute result =~ "pk-drag-handle"
    end

    test "extra attrs pass through via :rest" do
      assigns = %{}

      result =
        rendered_to_string(~H"""
        <.sortable_tbody id="b" event="evt" data-extra="yep">
          <tr></tr>
        </.sortable_tbody>
        """)

      assert result =~ ~s(data-extra="yep")
    end
  end

  describe "sortable_row/1" do
    test "renders tr with sortable-item class + data-id" do
      assigns = %{}

      result =
        rendered_to_string(~H"""
        <.sortable_row item_id="abc-uuid">
          <td>cell</td>
        </.sortable_row>
        """)

      assert result =~ "<tr"
      assert result =~ "sortable-item"
      assert result =~ ~s(data-id="abc-uuid")
      assert result =~ "<td>cell</td>"
    end

    test "consumer class composes alongside sortable-item" do
      assigns = %{}

      result =
        rendered_to_string(~H"""
        <.sortable_row item_id="uuid" class="my-row-class">
          <td>c</td>
        </.sortable_row>
        """)

      assert result =~ "sortable-item"
      assert result =~ "my-row-class"
    end

    test "extra attrs pass through" do
      assigns = %{}

      result =
        rendered_to_string(~H"""
        <.sortable_row item_id="u" data-x="y">
          <td>c</td>
        </.sortable_row>
        """)

      assert result =~ ~s(data-x="y")
    end
  end

  describe "sortable_tbody/1 scope, group and target" do
    test "scope becomes data-sortable-scope-* attrs, group and target pass through" do
      assigns = %{}

      result =
        rendered_to_string(~H"""
        <.sortable_tbody
          id="cat-body"
          event="reorder_items"
          scope={%{category_uuid: "c1", parent: nil}}
          group="items"
          target="#catalogue"
        >
          <tr>
            <td>row</td>
          </tr>
        </.sortable_tbody>
        """)

      assert result =~ ~s(data-sortable-scope-category-uuid="c1")
      assert result =~ ~s(data-sortable-scope-parent="")
      assert result =~ ~s(data-sortable-group="items")
      assert result =~ ~s(data-sortable-target="#catalogue")
    end

    test "disabled drops scope, group and target with the hook" do
      assigns = %{}

      result =
        rendered_to_string(~H"""
        <.sortable_tbody id="b" event="e" enabled={false} scope={%{k: "v"}} group="g" target="#t">
          <tr>
            <td>row</td>
          </tr>
        </.sortable_tbody>
        """)

      refute result =~ "data-sortable-scope"
      refute result =~ "data-sortable-group"
      refute result =~ "data-sortable-target"
    end

    test "without them the body renders no scope, group or target" do
      assigns = %{}

      result =
        rendered_to_string(~H"""
        <.sortable_tbody id="b" event="e">
          <tr>
            <td>row</td>
          </tr>
        </.sortable_tbody>
        """)

      refute result =~ "data-sortable-scope"
      refute result =~ "data-sortable-group"
      refute result =~ "data-sortable-target"
    end
  end

  describe "scope_attrs/1" do
    test "dasherizes and lowercases keys, stringifies values, nil is empty" do
      assert Enum.sort(scope_attrs(%{"Group_Uuid" => "g", n: 3, none: nil})) == [
               {"data-sortable-scope-group-uuid", "g"},
               {"data-sortable-scope-n", "3"},
               {"data-sortable-scope-none", ""}
             ]

      assert scope_attrs(nil) == []
    end
  end
end
