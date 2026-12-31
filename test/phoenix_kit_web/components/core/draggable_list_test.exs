defmodule PhoenixKitWeb.Components.Core.DraggableListTest do
  @moduledoc """
  Render tests for `<.draggable_list>`'s scope, group, pass-through
  attributes and `:empty` slot.
  """
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest, only: [rendered_to_string: 1]
  import Phoenix.Component, only: [sigil_H: 2]
  import PhoenixKitWeb.Components.Core.DraggableList
  import PhoenixKitWeb.Components.Core.TableDefault, only: [drag_handle: 1]

  defp items, do: [%{id: "a", name: "A"}, %{id: "b", name: "B"}]

  test "scope, group and extra attrs land on the hooked container" do
    assigns = %{items: items()}

    html =
      rendered_to_string(~H"""
      <.draggable_list
        id="values"
        items={@items}
        on_reorder="reorder_values"
        layout={:list}
        sortable_handle=".pk-drag-handle"
        scope={%{attribute_uuid: "u1"}}
        group="values"
        data-role="values"
        aria-label="Values"
      >
        <:item :let={item}><.drag_handle /> {item.name}</:item>
      </.draggable_list>
      """)

    assert html =~ ~s(phx-hook="SortableGrid")
    assert html =~ ~s(data-sortable-scope-attribute-uuid="u1")
    assert html =~ ~s(data-sortable-group="values")
    assert html =~ ~s(data-role="values")
    assert html =~ ~s(aria-label="Values")
    assert html =~ "pk-drag-handle"
  end

  test "a list that is not draggable carries no scope or group" do
    assigns = %{items: items()}

    html =
      rendered_to_string(~H"""
      <.draggable_list
        id="v"
        items={@items}
        on_reorder="r"
        draggable={false}
        scope={%{k: "v"}}
        group="g"
      >
        <:item :let={item}>{item.name}</:item>
      </.draggable_list>
      """)

    refute html =~ "SortableGrid"
    refute html =~ "data-sortable-scope"
    refute html =~ "data-sortable-group"
  end

  test "without scope or group the container has neither" do
    assigns = %{items: items()}

    html =
      rendered_to_string(~H"""
      <.draggable_list id="v" items={@items} on_reorder="r">
        <:item :let={item}>{item.name}</:item>
      </.draggable_list>
      """)

    refute html =~ "data-sortable-scope"
    refute html =~ "data-sortable-group"
  end

  test ":empty renders inside the container, ignored by the hook" do
    assigns = %{items: []}

    html =
      rendered_to_string(~H"""
      <.draggable_list id="v" items={@items} on_reorder="r" group="g">
        <:item :let={item}>{item.name}</:item>
        <:empty>No values yet.</:empty>
        <:add_button><button>Add</button></:add_button>
      </.draggable_list>
      """)

    assert html =~ "No values yet."
    assert html =~ "Add"
    # Still a hooked, grouped container, so an empty list takes a drop.
    assert html =~ ~s(phx-hook="SortableGrid")
    assert html =~ ~s(data-sortable-group="g")
    # The placeholder is a direct child of the hooked container.
    assert html =~
             ~r/<div id="v"[^>]*phx-hook="SortableGrid"[^>]*>\s*<div class="sortable-ignore col-span-full">\s*No values yet./

    refute html =~ ~s(class="sortable-item)
  end

  test "with items the :empty slot is not rendered" do
    assigns = %{items: items()}

    html =
      rendered_to_string(~H"""
      <.draggable_list id="v" items={@items} on_reorder="r">
        <:item :let={item}>{item.name}</:item>
        <:empty>No values yet.</:empty>
      </.draggable_list>
      """)

    refute html =~ "No values yet."
    assert html =~ "SortableGrid"
  end

  test "an empty list without :empty still renders the container" do
    assigns = %{items: []}

    html =
      rendered_to_string(~H"""
      <.draggable_list id="v" items={@items} on_reorder="r">
        <:item :let={item}>{item.name}</:item>
      </.draggable_list>
      """)

    assert html =~ ~s(id="v")
    assert html =~ "SortableGrid"
  end

  describe "form mode, keyboard and touch delay" do
    test "input_name puts a hidden input holding its id in every item" do
      assigns = %{items: items()}

      html =
        rendered_to_string(~H"""
        <.draggable_list id="order" items={@items} input_name="order[]">
          <:item :let={item}>{item.name}</:item>
        </.draggable_list>
        """)

      assert html =~ ~s(data-sortable-input="order[]")
      assert length(Regex.scan(~r/<input type="hidden" name="order\[\]"/, html)) == 2
      assert html =~ ~s(value="a" data-sortable-order)
      # No event name: the form carries the order.
      refute html =~ "data-sortable-event"

      # The inputs sit inside their items, in item order.
      [a, b] =
        Regex.scan(~r/data-id="(\w)"[^>]*>\s*<input[^>]*value="(\w)"/, html,
          capture: :all_but_first
        )

      assert a == ["a", "a"] and b == ["b", "b"]
    end

    test "an empty list posts one blank value so the field stays in the form" do
      assigns = %{items: []}

      html =
        rendered_to_string(~H"""
        <.draggable_list id="order" items={@items} input_name="order[]">
          <:item :let={item}>{item.name}</:item>
        </.draggable_list>
        """)

      assert html =~ ~s(name="order[]")
      assert html =~ ~s(value="")
      assert html =~ "data-sortable-blank"
      refute html =~ "data-sortable-order"
    end

    test "with on_reorder too, both are set" do
      assigns = %{items: items()}

      html =
        rendered_to_string(~H"""
        <.draggable_list id="order" items={@items} input_name="order[]" on_reorder="moved">
          <:item :let={item}>{item.name}</:item>
        </.draggable_list>
        """)

      assert html =~ ~s(data-sortable-event="moved")
      assert html =~ ~s(data-sortable-input="order[]")
    end

    test "needs on_reorder or input_name" do
      assigns = %{items: items()}

      assert_raise ArgumentError, ~r/on_reorder or input_name/, fn ->
        rendered_to_string(~H"""
        <.draggable_list id="order" items={@items}>
          <:item :let={item}>{item.name}</:item>
        </.draggable_list>
        """)
      end

      # A list that does not drag needs neither.
      assert rendered_to_string(~H"""
             <.draggable_list id="order" items={@items} draggable={false}>
               <:item :let={item}>{item.name}</:item>
             </.draggable_list>
             """) =~ ~s(id="order")
    end

    test "keyboard makes each item a Tab stop and flags the container" do
      assigns = %{items: items()}

      html =
        rendered_to_string(~H"""
        <.draggable_list id="k" items={@items} on_reorder="r" keyboard touch_delay={250}>
          <:item :let={item}>{item.name}</:item>
        </.draggable_list>
        """)

      assert html =~ ~s(data-sortable-keyboard="true")
      assert html =~ ~s(data-sortable-touch-delay="250")
      assert length(Regex.scan(~r/tabindex="0"/, html)) == 2
    end

    test "a list that does not drag takes none of it" do
      assigns = %{items: items()}

      html =
        rendered_to_string(~H"""
        <.draggable_list id="k" items={@items} on_reorder="r" keyboard touch_delay={250} draggable={false}>
          <:item :let={item}>{item.name}</:item>
        </.draggable_list>
        """)

      refute html =~ "tabindex"
      refute html =~ "data-sortable-keyboard"
      refute html =~ "data-sortable-touch-delay"
    end

    test "without the new options nothing new renders" do
      assigns = %{items: items()}

      html =
        rendered_to_string(~H"""
        <.draggable_list id="k" items={@items} on_reorder="r">
          <:item :let={item}>{item.name}</:item>
        </.draggable_list>
        """)

      for attr <-
            ~w(tabindex data-sortable-input data-sortable-keyboard data-sortable-touch-delay <input),
          do: refute(html =~ attr)
    end
  end
end
