defmodule PhoenixKitWeb.Components.MediaBrowserViewerCloseGuardTest do
  @moduledoc """
  The media browser's file viewer opts into the close guard: it says it asks
  and which file it shows, marks its backdrop as a way out, and renders core's
  `<.close_ask>` beside itself for as long as it is open.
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

  defp file!(folder, user, n) do
    Repo.insert!(%StorageFile{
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
  end

  defp mount_browser do
    n = System.unique_integer([:positive])

    {:ok, user} =
      Auth.register_user(%{
        email: "media-browser-close-guard-#{n}@example.com",
        password: "ValidPassword123!"
      })

    {:ok, folder} = Storage.create_folder(%{name: "folder_#{n}"})
    file = file!(folder, user, n)

    {:ok, view, _html} =
      live_isolated(Phoenix.ConnTest.build_conn(), Host, session: %{"folder_uuid" => folder.uuid})

    {view, file}
  end

  defp open(view, file) do
    view
    |> element("[phx-click='click_file'][phx-value-file-uuid='#{file.uuid}']")
    |> render_click()
  end

  defp query(view, selector),
    do: view |> render() |> LazyHTML.from_fragment() |> LazyHTML.query(selector)

  test "the viewer asks, names its file, and marks its backdrop and close button" do
    {view, file} = mount_browser()
    open(view, file)

    viewer = query(view, "#mb-viewer-modal")
    assert LazyHTML.attribute(viewer, "data-close-guard") == ["ask"]
    assert LazyHTML.attribute(viewer, "data-viewer-file") == [file.uuid]

    assert view
           |> query("#mb-viewer-modal > .modal-backdrop[data-pk-leaves=backdrop]")
           |> Enum.count() ==
             1

    assert view |> query("#mb-viewer-modal button[data-pk-leaves=close]") |> Enum.count() == 1
  end

  defp comments_changed(view, file_uuid, action) do
    Phoenix.LiveView.send_update(view.pid, MediaBrowser,
      id: "mb",
      file_comments_changed: %{resource_type: "file", resource_uuid: file_uuid, action: action}
    )

    # Two hops: the browser, then the viewer it pokes.
    render(view)
    render(view)
  end

  test "a posted or edited comment tells the guard which box was saved" do
    {view, file} = mount_browser()
    open(view, file)
    box = "media-comments-box-" <> file.uuid

    for action <- [:created, :updated] do
      comments_changed(view, file.uuid, action)
      assert_push_event(view, "pk:dialog-saved", %{id: ^box})
    end
  end

  test "a deleted comment, or one on another file, saves nothing" do
    {view, file} = mount_browser()
    open(view, file)

    comments_changed(view, file.uuid, :deleted)
    comments_changed(view, Ecto.UUID.generate(), :created)

    refute_push_event(view, "pk:dialog-saved", %{})
  end

  test "the question is beside the viewer, closed, and goes with it" do
    {view, file} = mount_browser()
    assert view |> query("#mb-viewer-modal-close-ask") |> Enum.empty?()

    open(view, file)

    # Beside, not inside: a picker's viewer is a popover.
    assert view |> query("#mb-viewer-modal #mb-viewer-modal-close-ask") |> Enum.empty?()

    assert view |> query("#mb-viewer-modal + #mb-viewer-modal-close-ask-root") |> Enum.count() ==
             1

    ask = query(view, "dialog#mb-viewer-modal-close-ask")
    assert LazyHTML.attribute(ask, "data-show") == ["false"]
    assert LazyHTML.attribute(ask, "open") == []

    view |> element("#mb-viewer-modal .modal-backdrop") |> render_click()
    assert view |> query("#mb-viewer-modal-close-ask") |> Enum.empty?()
  end
end
