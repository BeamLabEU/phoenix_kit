defmodule PhoenixKitWeb.Live.Users.MediaPageSizeTest do
  @moduledoc """
  Paging on the real `/admin/media`, where the page lives in the URL
  (controlled mode). Under Auto a page number means nothing without the size
  it was counted at, so a URL past page 1 carries it (`?per_page=`).
  """

  use PhoenixKitWeb.ConnCase, async: true

  alias PhoenixKit.Modules.Storage
  alias PhoenixKit.Modules.Storage.File, as: StorageFile
  alias PhoenixKit.Users.ViewPrefs
  alias PhoenixKit.Utils.Routes

  @media_path Routes.path("/admin/media")
  @selector "#media-browser-pagination-per-page"

  setup %{conn: conn} do
    {user, _token} = create_admin_user()
    %{conn: log_in_user(conn, user), user: user}
  end

  # Newest first, so the file made last is first on page 1: `n` files are
  # returned in the order the page lists them.
  defp files!(user, count, folder_uuid \\ nil) do
    now = DateTime.utc_now(:second)

    for position <- 1..count do
      n = System.unique_integer([:positive])

      Repo.insert!(%StorageFile{
        original_file_name: "file_#{position}.jpg",
        file_name: "file_#{n}.jpg",
        mime_type: "image/jpeg",
        file_type: "image",
        ext: "jpg",
        file_checksum: "sha256:page-size-#{n}",
        user_file_checksum: "user-sha256:page-size-#{n}",
        size: 1024,
        status: "active",
        folder_uuid: folder_uuid,
        user_uuid: user.uuid,
        inserted_at: DateTime.add(now, -position)
      })
    end
  end

  defp visit(conn, query \\ "") do
    {:ok, view, _html} = live(conn, @media_path <> query)
    # The component's own messages (a navigation, its echo) are handled.
    render(view)
    view
  end

  defp event(view, selector, event, params) do
    view |> element(selector) |> render_hook(event, params)
    render(view)
  end

  # What the selector's hook pushes after measuring the screen.
  defp measure(view, size),
    do:
      event(view, "#media-browser", "change_per_page", %{"per_page" => "#{size}", "auto" => "1"})

  defp pick(view, size),
    do: event(view, "#media-browser", "change_per_page", %{"per_page" => "#{size}"})

  defp go(view, page),
    do:
      view
      |> element(~s(#media-browser-pagination button[phx-value-page="#{page}"]))
      |> render_click()
      |> then(fn _ -> render(view) end)

  defp listed(view) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query(~s(#media-browser-files [phx-click="click_file"]))
    |> LazyHTML.attribute("phx-value-file-uuid")
    |> Enum.uniq()
  end

  # `files` from the `from`th to the `to`th, as the page lists them.
  defp range(files, from, to),
    do: files |> Enum.slice((from - 1)..(to - 1)) |> Enum.map(& &1.uuid)

  defp query(view) do
    path = assert_patch(view)
    URI.decode_query(URI.parse(path).query || "")
  end

  describe "a page number in the URL under Auto" do
    test "a page turned past the first carries the measured size", %{conn: conn, user: user} do
      files!(user, 60)
      view = visit(conn)
      measure(view, 10)
      go(view, 6)

      assert query(view) == %{"page" => "6", "per_page" => "10"}
    end

    test "loaded again it shows the same files", %{conn: conn, user: user} do
      files = files!(user, 60)
      view = visit(conn, "?page=6&per_page=10")

      assert listed(view) == range(files, 51, 60)
      assert render(view) =~ "Showing 51 to 60 of 60 files"

      # The client's measure equals the URL's size: nothing moves.
      measure(view, 10)
      assert listed(view) == range(files, 51, 60)
      # The measured size is the screen's, never saved.
      assert ViewPrefs.get(user, "media") == %{}
    end

    test "opened on a bigger screen, the page that holds its first file",
         %{conn: conn, user: user} do
      files = files!(user, 60)
      view = visit(conn, "?page=6&per_page=10")
      measure(view, 25)

      assert listed(view) == range(files, 51, 60)
      assert query(view) == %{"page" => "3", "per_page" => "25"}
    end

    test "after this screen was measured, an older URL keeps the screen's size",
         %{conn: conn, user: user} do
      files = files!(user, 60)
      view = visit(conn)
      measure(view, 20)

      # Back to a URL written before a re-measure: file 31 was first there.
      render_patch(view, @media_path <> "?page=4&per_page=10")

      assert listed(view) == range(files, 21, 40)
    end

    test "a size picked by hand translates the URL's page by first item", %{
      conn: conn,
      user: user
    } do
      files = files!(user, 60)
      ViewPrefs.put(user.uuid, "media", %{"page_size" => 25})

      # Page 2 at 10/page starts at file 11 -> page 1 at 25/page.
      assert listed(visit(conn, "?page=2&per_page=10")) == range(files, 1, 25)
      # Page 4 at 10/page starts at file 31 -> page 2 at 25/page.
      assert listed(visit(conn, "?page=4&per_page=10")) == range(files, 26, 50)
      # Non-numeric per_page falls back to the viewer's own page 2.
      assert listed(visit(conn, "?page=2&per_page=auto")) == range(files, 26, 50)
    end

    test "the URL's size is clamped, junk is ignored", %{conn: conn, user: user} do
      files = files!(user, 60)

      assert listed(visit(conn, "?per_page=5000")) == range(files, 1, 60)

      for junk <- ["0", "-3", "lots"] do
        assert listed(visit(conn, "?page=2&per_page=#{junk}")) == range(files, 51, 60), junk
      end

      assert listed(visit(conn, "?page=2&per_page[a]=1")) == range(files, 51, 60)
    end

    test "a page past the end shows the last page and replaces the URL", %{conn: conn, user: user} do
      files = files!(user, 60)
      view = visit(conn, "?page=99&per_page=25")

      assert listed(view) == range(files, 51, 60)
      assert render(view) =~ "Showing 51 to 60 of 60 files"
      assert query(view) == %{"page" => "3", "per_page" => "25"}
    end

    test "a page past the end in an empty folder clamps to page 1 and replaces the URL",
         %{conn: conn} do
      view = visit(conn, "?page=99&per_page=25")

      assert listed(view) == []
      assert query(view) == %{}
    end

    test "a viewer opened on a later page keeps the size in the URL",
         %{conn: conn, user: user} do
      files = files!(user, 30)
      view = visit(conn, "?page=2&per_page=10")
      file = Enum.at(files, 10)

      event(view, "#media-browser", "click_file", %{"file-uuid" => file.uuid})

      assert query(view) == %{"page" => "2", "per_page" => "10", "file" => file.uuid}
    end
  end

  describe "a size change under a URL-synced browser" do
    test "a re-measure on page 3 goes to the page holding the first file shown",
         %{conn: conn, user: user} do
      files = files!(user, 60)
      view = visit(conn, "?page=3&per_page=10")
      measure(view, 10)

      measure(view, 20)

      assert query(view) == %{"page" => "2", "per_page" => "20"}
      assert listed(view) == range(files, 21, 40)
    end

    test "a re-measure that keeps the page number still writes the new size",
         %{conn: conn, user: user} do
      files!(user, 60)
      view = visit(conn, "?page=2&per_page=20")

      measure(view, 18)

      assert query(view) == %{"page" => "2", "per_page" => "18"}
    end

    test "a re-measure keeps the open viewer anchored on its file and refreshes viewer siblings",
         %{conn: conn, user: user} do
      files = files!(user, 60)
      # File 18 is late on page 1 at 20/page; shrinking to 10/page should move
      # to page 2 (files 11..20) instead of pushing file 18 off page 1.
      file18 = Enum.at(files, 17)
      file19 = Enum.at(files, 18)
      view = visit(conn, "?page=1&per_page=20&file=#{file18.uuid}")
      assert has_element?(view, "#media-browser-viewer-modal")

      measure(view, 10)

      assert query(view) == %{"page" => "2", "per_page" => "10", "file" => file18.uuid}
      assert listed(view) == range(files, 11, 20)
      assert has_element?(view, "#media-browser-viewer-modal")

      # Stepping next uses the refreshed page 2 siblings (reaches file 19).
      event(view, "#media-browser-viewer-modal", "viewer_keydown", %{"key" => "ArrowRight"})
      assert query(view) == %{"page" => "2", "per_page" => "10", "file" => file19.uuid}
    end

    test "invalid change_per_page params do not reset auto_measured", %{conn: conn, user: user} do
      files = files!(user, 60)
      view = visit(conn)
      measure(view, 20)

      # Bogus non-auto event must not clear auto_measured.
      event(view, "#media-browser", "change_per_page", %{"per_page" => "lots"})

      # Back to an older URL still translates to the screen's measured 20/page.
      render_patch(view, @media_path <> "?page=4&per_page=10")
      assert listed(view) == range(files, 21, 40)
    end

    test "a size picked by hand lists from page 1, in the URL too", %{conn: conn, user: user} do
      files = files!(user, 60)
      view = visit(conn, "?page=3&per_page=10")

      pick(view, 25)

      assert query(view) == %{}
      assert listed(view) == range(files, 1, 25)
      assert ViewPrefs.get(user, "media") == %{"page_size" => 25}
    end

    test "no frame shows the new size over the old files", %{conn: conn, user: user} do
      files = files!(user, 60)
      view = visit(conn, "?page=3&per_page=10")
      measure(view, 10)

      # The reply to the event itself, before the navigation comes back.
      html =
        view
        |> element("#media-browser")
        |> render_hook("change_per_page", %{"per_page" => "20", "auto" => "1"})

      assert html =~ "Showing 21 to 40 of 60 files"
      assert listed(view) == range(files, 21, 40)
    end
  end

  describe "what Auto measures" do
    test "the selector names the files area and what stands above it",
         %{conn: conn, user: user} do
      files!(user, 3)
      {:ok, folder} = Storage.create_folder(%{name: "Photos"})
      files!(user, 1, folder.uuid)
      view = visit(conn)

      assert has_element?(view, ~s(#{@selector}[phx-hook="PageSizeAutoFit"][data-fit="grid"]))
      assert has_element?(view, ~s(#{@selector}[data-table-id="media-browser-files"]))

      fit_key = fn ->
        [key] =
          view
          |> render()
          |> LazyHTML.from_fragment()
          |> LazyHTML.query(@selector)
          |> LazyHTML.attribute("data-fit-key")

        key
      end

      in_grid = fit_key.()
      event(view, "#media-browser", "set_view_mode", %{"mode" => "list"})
      refute fit_key.() == in_grid

      in_list = fit_key.()
      event(view, "#media-browser", "navigate_folder", %{"folder-uuid" => folder.uuid})
      refute fit_key.() == in_list
    end

    test "every view gives the files area its id, folders marked as taken",
         %{conn: conn, user: user} do
      files!(user, 3)
      {:ok, _} = Storage.create_folder(%{name: "Photos"})
      {:ok, _} = Storage.create_folder(%{name: "Papers"})
      view = visit(conn)

      event(view, "#media-browser", "set_view_mode", %{"mode" => "grid"})
      assert has_element?(view, "#media-browser-files")
      assert count(view, "#media-browser-files > [data-fit-taken]") == 2

      event(view, "#media-browser", "set_view_mode", %{"mode" => "list"})
      assert has_element?(view, "tbody#media-browser-files > tr[data-fit-taken]")

      event(view, "#media-browser", "set_view_mode", %{"mode" => "stacks"})
      assert has_element?(view, "#media-browser-files[data-fit-screen]")
    end

    test "Albums with no piles is measured where it stands", %{conn: conn, user: user} do
      files!(user, 3)
      view = visit(conn)
      event(view, "#media-browser", "set_view_mode", %{"mode" => "stacks"})

      assert has_element?(view, "#media-browser-files")
      refute has_element?(view, "#media-browser-files[data-fit-screen]")
    end

    test "the footer counts one file and many", %{conn: conn, user: user} do
      files!(user, 1)
      assert visit(conn) |> render() =~ "Showing 1 to 1 file"
    end
  end

  defp count(view, selector) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query(selector)
    |> Enum.count()
  end
end
