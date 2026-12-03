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
    "data-size-key" => "media-viewer",
    "data-min-width" => "640",
    "data-min-height" => "420",
    "data-min-viewport" => "64rem",
    "data-portrait" => "width"
  }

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
    grips = query(view, "#mb-viewer-box > [data-pk-resize]")

    assert grips |> LazyHTML.attribute("data-pk-resize") |> Enum.sort() ==
             ~w(e n ne nw s se sw w)

    for class <- LazyHTML.attribute(grips, "class") do
      class = String.split(class)
      assert "hidden" in class
      assert "lg:block" in class or "lg:landscape:block" in class
      # Below the side chevrons (z-10) and the close and sidebar buttons (z-30).
      assert "z-[5]" in class
    end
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
end
