defmodule PhoenixKitWeb.Components.MediaViewerCloseGuardTest do
  @moduledoc """
  What the media viewers render for their close guard (the logic itself is in
  `test/js/viewer_close_guard.test.cjs`): each way out of the viewer is marked
  `data-pk-leaves`, and the lightbox opts in with `data-close-guard="ask"` and
  carries core's `<.close_ask>`. No database; the media browser's viewer is in
  `media_browser_viewer_close_guard_test.exs`.
  """
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest, only: [rendered_to_string: 1]
  import PhoenixKitWeb.MediaCanvasViewerFixtures

  alias PhoenixKitWeb.Components.MediaViewer

  defp query(html, selector), do: html |> LazyHTML.from_fragment() |> LazyHTML.query(selector)

  defp leaves(html),
    do: html |> query("[data-pk-leaves]") |> LazyHTML.attribute("data-pk-leaves") |> Enum.sort()

  defp full_viewer(overrides \\ %{}) do
    %{
      has_prev: true,
      has_next: true,
      sidebar_collapsed: false,
      details_path: "/admin/media/x/storage",
      edit_target: {__MODULE__, "mb"},
      file_writable: true,
      file_row: nil,
      media_tags: [],
      media_meta_values: %{},
      media_meta_langs: [],
      file_exif: nil,
      file_geo: {nil, nil},
      exif_tags: nil,
      exif_status: nil,
      comments: false
    }
    |> Map.merge(overrides)
    |> render_html()
  end

  describe "the viewer's controls" do
    test "every way out is marked, and so is what folds typed text away" do
      html = full_viewer()

      # Two sidebar toggles: the one on the picture and the one on the seam.
      assert leaves(html) == ~w(close details edit next prev sidebar sidebar storage)

      for {name, event} <- [close: "close_viewer", edit: "edit_image"] do
        assert html |> query("[data-pk-leaves=#{name}]") |> LazyHTML.attribute("phx-click") ==
                 [event]
      end

      for dir <- ~w(prev next) do
        assert html |> query("[data-pk-leaves=#{dir}]") |> LazyHTML.attribute("phx-value-dir") ==
                 [dir]
      end

      assert html |> query("a[data-pk-leaves=storage]") |> LazyHTML.attribute("href") ==
               ["/admin/media/x/storage"]
    end

    test "an edge of the list has no mark on that side" do
      refute "next" in leaves(full_viewer(%{has_next: false}))
    end

    test "a fold names what it takes off the page" do
      html = full_viewer()

      for {event, name, drops} <- [
            {"toggle_viewer_sidebar", "sidebar", "[data-viewer-sidebar]"},
            {"toggle_media_details", "details", "form[phx-submit=save_media_details]"}
          ] do
        toggles = query(html, "[phx-click=#{event}]")
        assert Enum.uniq(LazyHTML.attribute(toggles, "data-pk-leaves")) == [name]
        assert Enum.uniq(LazyHTML.attribute(toggles, "data-pk-drops")) == [drops]
      end
    end
  end

  describe "the lightbox" do
    defp lightbox do
      assigns = %{
        id: "lb",
        current_uuid: file_uuid(),
        current_file: nil,
        current_user: nil,
        files: [file_uuid()],
        myself: %Phoenix.LiveComponent.CID{cid: 1}
      }

      rendered_to_string(MediaViewer.render(assigns))
    end

    test "opts into the guard and says which file it shows" do
      dialog = query(lightbox(), "dialog#lb")

      assert LazyHTML.attribute(dialog, "data-close-guard") == ["ask"]
      assert LazyHTML.attribute(dialog, "data-viewer-file") == [file_uuid()]
      # Not a PkDialog: the guard is the viewer's own.
      assert LazyHTML.attribute(dialog, "phx-hook") == ["MediaViewerDialog"]
    end

    test "names its close event, for a host dialog that relays a grouped cancel to it" do
      dialog = query(lightbox(), "dialog#lb")

      # PkDialog closes a stacked child it cannot tell the server about
      # without the event, and the hook's `updated()` then re-opens it.
      assert LazyHTML.attribute(dialog, "data-close-event") == ["close_viewer"]
    end

    test "the backdrop is a way out" do
      assert lightbox() |> query(".modal-backdrop[data-pk-leaves=backdrop]") |> Enum.count() == 1
    end

    test "carries the question, closed and never patched, answering on the lightbox" do
      html = lightbox()

      assert html
             |> query("dialog#lb > #lb-close-ask-root")
             |> LazyHTML.attribute("phx-update") == ["ignore"]

      ask = query(html, "dialog#lb-close-ask")
      assert LazyHTML.attribute(ask, "data-show") == ["false"]
      assert LazyHTML.attribute(ask, "open") == []

      for {button, event} <- [
            {"cancel", "pk:close-ask-stay"},
            {"confirm", "pk:close-ask-leave"}
          ] do
        [click] = html |> query("#lb-close-ask-#{button}") |> LazyHTML.attribute("phx-click")
        assert [["dispatch", %{"event" => ^event, "to" => ~s([id="lb"])}]] = Jason.decode!(click)
      end

      assert LazyHTML.text(ask) =~ "Close without saving"
    end
  end
end
