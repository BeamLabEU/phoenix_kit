defmodule PhoenixKitWeb.Components.Core.ResizableModalTest do
  @moduledoc """
  Render tests for `<.resizable_modal>`: the same dialog as `<.modal>` with
  a box the `PkResizable` hook resizes by eight grips.
  """
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest, only: [rendered_to_string: 1]
  import Phoenix.Component, only: [sigil_H: 2]
  import PhoenixKitWeb.Components.Core.ResizableModal, only: [resizable_modal: 1, resize_grips: 1]

  defp grips(html) do
    html
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("[data-pk-resize]")
    |> LazyHTML.attribute("data-pk-resize")
  end

  test "renders the dialog with the PkDialog hook and a box with the PkResizable hook" do
    assigns = %{}

    html =
      rendered_to_string(~H"""
      <.resizable_modal id="compose" show={true} on_close="close">
        <:title>New message</:title>
        body
        <:actions><button>Send</button></:actions>
      </.resizable_modal>
      """)

    doc = LazyHTML.from_fragment(html)

    assert LazyHTML.attribute(LazyHTML.query(doc, "dialog#compose"), "phx-hook") == ["PkDialog"]

    assert LazyHTML.attribute(LazyHTML.query(doc, "dialog#compose"), "data-close-event") == [
             "close"
           ]

    box = LazyHTML.query(doc, "#compose-box.modal-box")
    assert LazyHTML.attribute(box, "phx-hook") == ["PkResizable"]
    assert LazyHTML.attribute(box, "data-size-key") == ["compose"]
    assert LazyHTML.attribute(box, "data-min-width") == ["320"]
    assert LazyHTML.attribute(box, "data-min-height") == ["240"]

    assert Enum.sort(grips(html)) == ~w(e n ne nw s se sw w)
    assert html =~ "compose-title"
    assert html =~ "modal-action"
  end

  test "never renders the open attribute, and nothing while hidden" do
    assigns = %{}

    shown =
      rendered_to_string(~H"""
      <.resizable_modal id="m" show={true} on_close="close">body</.resizable_modal>
      """)

    refute shown =~ ~r/<dialog[^>]*\sopen/

    hidden =
      rendered_to_string(~H"""
      <.resizable_modal id="m" show={false} on_close="close">body</.resizable_modal>
      """)

    refute hidden =~ "<dialog"
  end

  test "keep_in_dom renders the hidden dialog for the hook to open" do
    assigns = %{}

    html =
      rendered_to_string(~H"""
      <.resizable_modal id="m" show={false} on_close="close" keep_in_dom>body</.resizable_modal>
      """)

    assert html =~ ~s(data-show="false")
    assert grips(html) != []
  end

  test "height, the minimums and the initial width are the caller's" do
    assigns = %{}

    html =
      rendered_to_string(~H"""
      <.resizable_modal
        id="m"
        show={true}
        on_close="close"
        max_width="4xl"
        height="70vh"
        min_width={480}
        min_height={300}
      >
        body
      </.resizable_modal>
      """)

    assert html =~ "max-w-4xl"
    assert html =~ ~s(data-min-width="480")
    assert html =~ ~s(data-min-height="300")
  end

  test "the initial height is a custom property that applies from sm up, never an inline height" do
    assigns = %{}

    html =
      rendered_to_string(~H"""
      <.resizable_modal id="m" show={true} on_close="close" height="70vh">body</.resizable_modal>
      """)

    box = LazyHTML.query(LazyHTML.from_fragment(html), "#m-box")
    [style] = LazyHTML.attribute(box, "style")
    [class] = LazyHTML.attribute(box, "class")

    assert style == "--pk-resizable-h: 70vh"
    refute style =~ ~r/(^|;)\s*height/
    assert class =~ "sm:h-[var(--pk-resizable-h)]"
    # The phone sheet keeps its own full height: nothing unprefixed sets one.
    assert class =~ "max-sm:h-full"
    refute class =~ ~r/(^|\s)h-\[var/
  end

  test "without fullscreen_on_mobile the height applies at every width" do
    assigns = %{}

    html =
      rendered_to_string(~H"""
      <.resizable_modal id="m" show={true} on_close="close" height="600px" fullscreen_on_mobile={false}>
        body
      </.resizable_modal>
      """)

    [class] =
      html |> LazyHTML.from_fragment() |> LazyHTML.query("#m-box") |> LazyHTML.attribute("class")

    assert class =~ ~r/(^|\s)h-\[var\(--pk-resizable-h\)\]/
    refute class =~ "sm:h-[var"
  end

  test "the server renders no style content without a height" do
    assigns = %{}

    html =
      rendered_to_string(~H"""
      <.resizable_modal id="m" show={true} on_close="close">body</.resizable_modal>
      """)

    box = LazyHTML.query(LazyHTML.from_fragment(html), "#m-box")
    # Phoenix renders an empty `style=""` for a nil one; either way it is empty.
    assert LazyHTML.attribute(box, "style") in [[], [""]]
  end

  test "a width outside the table falls back as <.modal> does" do
    assigns = %{width: "9xl"}

    html =
      rendered_to_string(~H"""
      <.resizable_modal id="m" show={true} on_close="close" max_width={@width}>body</.resizable_modal>
      """)

    assert html =~ "max-w-md"
  end

  test "the box fills a phone's screen unless the caller turns that off" do
    assigns = %{}

    full =
      rendered_to_string(~H"""
      <.resizable_modal id="m" show={true} on_close="close">body</.resizable_modal>
      """)

    assert full =~ "max-sm:h-full"

    boxed =
      rendered_to_string(~H"""
      <.resizable_modal id="m" show={true} on_close="close" fullscreen_on_mobile={false}>
        body
      </.resizable_modal>
      """)

    refute boxed =~ "max-sm:h-full"
  end

  defp grip_classes(html) do
    doc = html |> LazyHTML.from_fragment() |> LazyHTML.query("[data-pk-resize]")

    doc
    |> LazyHTML.attribute("data-pk-resize")
    |> Enum.zip(Enum.map(LazyHTML.attribute(doc, "class"), &String.split/1))
    |> Map.new()
  end

  test "the modal's grips show from sm up, above its content" do
    assigns = %{}

    classes =
      rendered_to_string(~H"""
      <.resizable_modal id="m" show={true} on_close="close">body</.resizable_modal>
      """)
      |> grip_classes()

    assert map_size(classes) == 8

    for {_dir, class} <- classes do
      assert "hidden" in class
      assert "sm:block" in class
      assert "z-10" in class
    end
  end

  test "resize_grips: the breakpoint and the stacking are the caller's" do
    assigns = %{}

    classes =
      rendered_to_string(~H"""
      <.resize_grips breakpoint="lg" class="z-[5]" />
      """)
      |> grip_classes()

    assert map_size(classes) == 8

    for {_dir, class} <- classes do
      assert "hidden" in class
      assert "lg:block" in class
      assert "z-[5]" in class
      refute "sm:block" in class
      refute "z-10" in class
    end
  end

  test "resize_grips: a box hung from its top has no n grip in portrait, and its top corners are width-only" do
    assigns = %{}

    classes =
      rendered_to_string(~H"""
      <.resize_grips breakpoint="lg" portrait_top_anchored />
      """)
      |> grip_classes()

    assert map_size(classes) == 8

    assert "lg:landscape:block" in classes["n"]
    refute "lg:block" in classes["n"]

    for dir <- ~w(s e w ne nw se sw), do: assert("lg:block" in classes[dir], dir)

    # The cursor says what the corner does there: sideways only.
    for dir <- ~w(ne nw), do: assert("portrait:cursor-ew-resize" in classes[dir], dir)

    for dir <- ~w(n s e w se sw),
        do: refute("portrait:cursor-ew-resize" in classes[dir], dir)
  end

  test "resize_grips: without portrait_top_anchored a portrait window changes nothing" do
    assigns = %{}

    classes =
      rendered_to_string(~H"""
      <.resize_grips />
      """)
      |> grip_classes()

    assert map_size(classes) == 8

    for {_dir, class} <- classes do
      refute Enum.any?(class, &String.contains?(&1, "portrait"))
    end
  end

  test "the box-level PkResizable options are attributes of the component, rendered on the box — not rest on the dialog" do
    assigns = %{}

    html =
      rendered_to_string(~H"""
      <.resizable_modal
        id="viewer"
        show={true}
        on_close="close"
        min_viewport="64rem"
        portrait_top
        important
        swallow_drag_click
        grip_breakpoint="lg"
        data-whatever="host"
      >
        body
      </.resizable_modal>
      """)

    doc = LazyHTML.from_fragment(html)
    box = LazyHTML.query(doc, "#viewer-box.modal-box")

    assert LazyHTML.attribute(box, "data-min-viewport") == ["64rem"]
    assert LazyHTML.attribute(box, "data-portrait") == ["top"]
    # Presence is what the hook reads (`getAttribute(...) !== null`).
    assert LazyHTML.attribute(box, "data-important") == [""]
    assert LazyHTML.attribute(box, "data-swallow-drag-click") == [""]

    # Global rest still lands on the <dialog>, where host-level attributes belong.
    dialog = LazyHTML.query(doc, "dialog#viewer")
    assert LazyHTML.attribute(dialog, "data-whatever") == ["host"]
    assert LazyHTML.attribute(dialog, "data-min-viewport") == []
    assert LazyHTML.attribute(dialog, "data-portrait") == []

    # The grips follow: hidden below lg, and portrait-top-anchored.
    classes =
      html
      |> grip_classes()

    assert "lg:block" in classes["s"]
    assert "lg:landscape:block" in classes["n"]
  end

  test "by default the box carries only the size key and the minimums" do
    assigns = %{}

    html =
      rendered_to_string(~H"""
      <.resizable_modal id="m" show={true} on_close="close">body</.resizable_modal>
      """)

    box = LazyHTML.from_fragment(html) |> LazyHTML.query("#m-box.modal-box")
    assert LazyHTML.attribute(box, "data-min-viewport") == []
    assert LazyHTML.attribute(box, "data-portrait") == []
    assert LazyHTML.attribute(box, "data-important") == []
    assert LazyHTML.attribute(box, "data-swallow-drag-click") == []
  end
end
