defmodule PhoenixKitWeb.Components.MediaBrowserViewerResizeTest do
  @moduledoc """
  The media viewer's window is resized by its edges and corners: its box
  carries the `PkResizable` hook, the instant stand-in's box carries the same
  sizing attributes (it has to open at the kept size, or opening a file would
  jump), and the eight grips exist from `lg` up — below it the viewer is a
  full-screen sheet.
  """

  use PhoenixKitWeb.ConnCase, async: true

  alias PhoenixKit.Modules.Storage
  alias PhoenixKit.Modules.Storage.File, as: StorageFile
  alias PhoenixKit.Users.Auth
  alias PhoenixKitWeb.Components.MediaBrowser

  defmodule Host do
    @moduledoc false
    use Phoenix.LiveView

    alias PhoenixKitWeb.Components.MediaBrowser

    def mount(_params, session, socket) do
      {:ok,
       socket
       |> MediaBrowser.setup_uploads()
       |> Phoenix.Component.assign(:folder_uuid, session["folder_uuid"])}
    end

    def handle_event("validate", _params, socket), do: {:noreply, socket}

    def handle_info({MediaBrowser, _, _} = msg, socket) do
      MediaBrowser.handle_parent_info(msg, socket)
    end

    def render(assigns) do
      ~H"""
      <.live_component module={MediaBrowser} id="mb" scope_folder_id={@folder_uuid} />
      """
    end
  end

  @sizing %{
    "data-size-key" => "pk:media-viewer",
    "data-min-width" => "640",
    "data-min-height" => "420",
    "data-min-viewport" => "64rem",
    # In a portrait window the box hangs from its top and its size is kept apart.
    "data-portrait" => "top"
  }

  # What a height of the person's in a portrait window changes inside the box
  # (`PkResizable` marks it `data-pk-resized="tall"`): the details take what the
  # picture leaves instead of their 32vh, and never less than 10rem.
  @tall "lg:portrait:[[data-pk-resized=tall]_&]:"
  @tall_sidebar Enum.map(~w(flex-[1_1_10rem] min-h-[10rem] max-h-none), &(@tall <> &1))

  # The picture pane keeps its own height: while the details are shown, the box
  # is never lower than its content, whatever height was set (with them hidden,
  # before or after, it is that height).
  @tall_box "lg:portrait:[&[data-pk-resized=tall]:not(:has([data-alone],[data-viewer-pane]:only-child))]:min-h-min"

  defp open_viewer do
    n = System.unique_integer([:positive])

    {:ok, user} =
      Auth.register_user(%{
        email: "media-browser-viewer-resize-#{n}@example.com",
        password: "ValidPassword123!"
      })

    {:ok, folder} = Storage.create_folder(%{name: "folder_#{n}"})

    {:ok, file} =
      Repo.insert(%StorageFile{
        original_file_name: "file_#{n}.jpg",
        file_name: "file_#{n}.jpg",
        mime_type: "image/jpeg",
        file_type: "image",
        ext: "jpg",
        file_checksum: "sha256:test-#{n}",
        user_file_checksum: "user-sha256:test-#{n}",
        size: 1024,
        status: "active",
        folder_uuid: folder.uuid,
        user_uuid: user.uuid
      })

    {:ok, view, _html} =
      live_isolated(Phoenix.ConnTest.build_conn(), Host, session: %{"folder_uuid" => folder.uuid})

    view
    |> element("[phx-click='click_file'][phx-value-file-uuid='#{file.uuid}']")
    |> render_click()

    view
  end

  defp query(view, selector),
    do: view |> render() |> LazyHTML.from_fragment() |> LazyHTML.query(selector)

  test "the viewer's box is resizable, with the size kept under one key" do
    view = open_viewer()
    box = query(view, "#mb-viewer-modal > #mb-viewer-box.modal-box")

    assert LazyHTML.attribute(box, "phx-hook") == ["PkResizable"]

    for {name, value} <- @sizing do
      assert LazyHTML.attribute(box, name) == [value], "#{name} on the viewer box"
    end

    # The box's size classes are `!important`, so the inline size has to be too.
    assert LazyHTML.attribute(box, "data-important") == [""]
    # The click after a drag is swallowed, as a precaution: the grip holds the
    # pointer capture, so it should not reach the closing backdrop anyway.
    assert LazyHTML.attribute(box, "data-swallow-drag-click") == [""]
    # A patch (a step to the next file) leaves the hook's inline size and its
    # marker on the box: LiveView ignores exactly these two attributes.
    [mounted] = LazyHTML.attribute(box, "phx-mounted")
    assert [["ignore_attrs", %{"attrs" => ignored}]] = Jason.decode!(mounted)
    assert Enum.sort(ignored) == ["data-pk-resized", "style"]
  end

  test "eight grips, hidden below lg, under the viewer's own buttons" do
    view = open_viewer()
    doc = view |> render() |> LazyHTML.from_fragment()
    grips = LazyHTML.query(doc, "#mb-viewer-box > [data-pk-resize]")

    assert grips |> LazyHTML.attribute("data-pk-resize") |> Enum.sort() ==
             ~w(e n ne nw s se sw w)

    for dir <- ~w(e n ne nw s se sw w) do
      [class] =
        doc
        |> LazyHTML.query("#mb-viewer-box > [data-pk-resize='#{dir}']")
        |> LazyHTML.attribute("class")

      class = String.split(class)
      assert "hidden" in class
      # A portrait window's box hangs from its top, so only the n edge is gone
      # there.
      if dir == "n" do
        assert "lg:landscape:block" in class
        refute "lg:block" in class
      else
        assert "lg:block" in class, dir
      end

      if dir in ~w(ne nw) do
        assert "portrait:cursor-ew-resize" in class, dir
      else
        refute "portrait:cursor-ew-resize" in class, dir
      end

      # Below the side chevrons (z-10) and the close and sidebar buttons (z-30).
      assert "z-[5]" in class
    end
  end

  defp classes(view, selector) do
    [class] = view |> query(selector) |> LazyHTML.attribute("class")
    String.split(class)
  end

  test "a tall portrait box gives the extra height to the details, not to the picture" do
    view = open_viewer()

    sidebar = classes(view, "#mb-viewer-box [data-viewer-sidebar]")
    for class <- @tall_sidebar, do: assert(class in sidebar, class)
    # Until the person sets a height, the details stay capped as before.
    assert "lg:portrait:max-h-[32vh]" in sidebar

    pane = classes(view, "#mb-viewer-box [data-viewer-pane]")
    assert "lg:portrait:flex-none" in pane
    # It never gives way to a set height: the box does not go that low.
    refute (@tall <> "shrink") in pane
    refute (@tall <> "min-h-0") in pane
    # With the details collapsed the pane is alone and takes the whole box.
    assert (@tall <> "only:flex-1") in pane
    assert (@tall <> "only:max-h-none") in pane

    assert @tall_box in classes(view, "#mb-viewer-box")
  end

  # For that minimum the split has to be as tall as its content: at `h-full` it
  # measures as nothing and the box goes down to whatever height was set. It
  # still fills a taller box.
  test "a tall box's split gives the box a content height to stop at" do
    view = open_viewer()

    for selector <- [
          "#mb-viewer-box > [phx-hook='ViewerPaneFit'] > div.flex-col",
          "#mb-instant-viewer > .modal-box > div"
        ] do
      split = classes(view, selector)
      assert (@tall <> "h-auto") in split, selector
      assert (@tall <> "flex-auto") in split, selector
    end
  end

  test "a portrait box is a column, so the details give way inside its 90vh" do
    # The picture's 60vh and the details' 32vh are more than the box's cap: in
    # a block box the end of the details was cut off and could not be scrolled to.
    view = open_viewer()

    for selector <- ["#mb-viewer-box", "#mb-instant-viewer > .modal-box"] do
      box = classes(view, selector)
      assert "lg:portrait:flex" in box, selector
      assert "lg:portrait:flex-col" in box, selector
    end
  end

  test "the stand-in lays a tall box out the same way" do
    view = open_viewer()

    sidebar = classes(view, "#mb-instant-viewer [data-pane='sidebar']")
    for class <- @tall_sidebar, do: assert(class in sidebar, class)

    # Its sidebar is hidden rather than absent, so the hook says "alone".
    assert @tall_box in classes(view, "#mb-instant-viewer > .modal-box")

    column = classes(view, "#mb-instant-viewer > .modal-box > div > div:first-child")
    refute (@tall <> "shrink") in column
    refute (@tall <> "min-h-0") in column
    assert (@tall <> "data-alone:flex-1") in column
    assert (@tall <> "data-alone:max-h-none") in column
  end

  test "the instant stand-in's box is sized by the same attributes" do
    view = open_viewer()
    box = query(view, "#mb-instant-viewer > .modal-box")

    for {name, value} <- @sizing do
      assert LazyHTML.attribute(box, name) == [value], "#{name} on the stand-in box"
    end

    assert LazyHTML.attribute(box, "data-important") == [""]
    # It is only ever shown, never dragged.
    assert LazyHTML.attribute(box, "phx-hook") == []
  end

  test "collapsing the details leaves [data-viewer-pane] as the split's only child, and the sidebar clears the east grip" do
    view = open_viewer()

    assert "lg:[[data-size-key]_&]:mr-1.5" in classes(
             view,
             "#mb-viewer-box [data-viewer-sidebar]"
           )

    assert "lg:[[data-size-key]_&]:mr-1.5" in classes(
             view,
             "#mb-instant-viewer [data-pane='sidebar']"
           )

    assert Enum.empty?(query(view, "#mb-viewer-box [data-viewer-pane]:only-child"))
    assert Enum.count(query(view, "#mb-viewer-box [data-viewer-sidebar]")) == 1

    view
    |> element("#mb-viewer-box [data-sidebar-seam-toggle]")
    |> render_click()

    assert Enum.count(query(view, "#mb-viewer-box [data-viewer-pane]:only-child")) == 1
    assert Enum.empty?(query(view, "#mb-viewer-box [data-viewer-sidebar]"))
  end
end
