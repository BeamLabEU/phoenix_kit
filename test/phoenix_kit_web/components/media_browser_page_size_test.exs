defmodule PhoenixKitWeb.Components.MediaBrowserPageSizeTest do
  @moduledoc """
  Outside a picker the media browser pages by the viewer's own size — 25, 50,
  100 or Auto (as many full rows as the screen shows, measured on the client)
  — kept in the viewer's view preferences as 25, 50, 100 or "auto". And a
  folder with hundreds of subfolders shows the first `folder_cap/0` of them until "Show all folders".

  The pure parts and the list view's markup: no database involved.
  """
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest, only: [rendered_to_string: 1]

  alias PhoenixKitWeb.Components.MediaBrowser
  alias PhoenixKitWeb.Components.MediaBrowser.Embed
  alias PhoenixKitWeb.Components.MediaBrowser.ListView

  describe "parse_page_size/1 (what the view preference holds)" do
    test "a size from the list" do
      assert MediaBrowser.parse_page_size(100) == %{auto: false, size: 100}
    end

    test "\"auto\", nothing saved, or junk is Auto starting at 50" do
      for saved <- ["auto", nil, "", 7, "50", "auto:36"] do
        assert MediaBrowser.parse_page_size(saved) == %{auto: true, size: 50}, inspect(saved)
      end
    end
  end

  describe "next_page_size/2 (the selector's change_per_page)" do
    @auto %{auto: true, size: 36}
    @fixed %{auto: false, size: 50}

    test "a size picked from the list turns Auto off" do
      assert MediaBrowser.next_page_size(%{"per_page" => "100"}, @auto) ==
               %{auto: false, size: 100}
    end

    test "a size not in the list changes nothing" do
      assert MediaBrowser.next_page_size(%{"per_page" => "37"}, @fixed) == @fixed
      assert MediaBrowser.next_page_size(%{"per_page" => "lots"}, @fixed) == @fixed
      assert MediaBrowser.next_page_size(%{}, @fixed) == @fixed
      assert MediaBrowser.next_page_size(%{"per_page" => %{"x" => 1}}, @fixed) == @fixed
      assert MediaBrowser.next_page_size(%{"per_page" => 100}, @fixed) == @fixed
    end

    test "Auto picked by hand keeps the size until the client measures" do
      assert MediaBrowser.next_page_size(%{"per_page" => "auto"}, @fixed) ==
               %{auto: true, size: 50}
    end

    test "the client's measure under Auto is taken as is, clamped" do
      assert MediaBrowser.next_page_size(%{"per_page" => "18", "auto" => "1"}, @auto) ==
               %{auto: true, size: 18}

      assert MediaBrowser.next_page_size(%{"per_page" => "5000", "auto" => "1"}, @auto) ==
               %{auto: true, size: 200}

      assert MediaBrowser.next_page_size(%{"per_page" => "0", "auto" => "1"}, @auto) == @auto
    end

    test "a measure that arrives after a size was picked by hand is late" do
      assert MediaBrowser.next_page_size(%{"per_page" => "18", "auto" => "1"}, @fixed) == @fixed
    end
  end

  describe "per_page in the URL" do
    test "it goes beside a page past the first, not beside page 1" do
      assert Embed.build_nav_query(%{page: 12, per_page: 10}) ==
               %{"page" => 12, "per_page" => 10}

      assert Embed.build_nav_query(%{page: 1, per_page: 10}) == %{}
      assert Embed.build_nav_query(%{page: 3}) == %{"page" => 3}
      # A host handing a parsed `?per_page[a]=1` straight back.
      assert Embed.build_nav_query(%{page: 3, per_page: %{"a" => "1"}}) == %{"page" => 3}
    end

    test "and is read back as it came" do
      assert Embed.parse_nav_params(%{"page" => "12", "per_page" => "10"}).per_page == "10"
      assert Embed.parse_nav_params(%{}).per_page == nil
    end
  end

  describe "files_noun/2 (the footer's word)" do
    # {total, per_page} -> the noun, in the sentence that total gives.
    defp noun(locale, total, per_page) do
      Gettext.with_locale(PhoenixKitWeb.Gettext, locale, fn ->
        MediaBrowser.files_noun(total, per_page)
      end)
    end

    test "the count's plural form, and after \"of\" the case it takes there" do
      # "Показано 1–21 файл", "Показано 1–50 из 121 файла"
      assert noun("ru", 21, 50) == "файл"
      assert noun("ru", 22, 50) == "файла"
      assert noun("ru", 25, 50) == "файлов"
      assert noun("ru", 121, 50) == "файла"
      assert noun("ru", 122, 50) == "файлов"

      assert noun("uk", 21, 50) == "файл"
      assert noun("uk", 121, 50) == "файлу"
      assert noun("uk", 125, 50) == "файлів"

      assert noun("pl", 1, 50) == "plik"
      assert noun("pl", 22, 50) == "pliki"
      assert noun("pl", 121, 50) == "plików"

      assert noun("et", 1, 50) == "fail"
      assert noun("de", 1, 50) == "Datei"
      assert noun("de", 51, 50) == "Dateien"
      assert noun("en", 1, 50) == "file"
      assert noun("en", 51, 50) == "files"
      assert noun("zh", 51, 50) == "文件"
    end
  end

  describe "shown_folders/1" do
    defp folders(n),
      do: for(i <- 1..n, do: %{uuid: "f#{i}", name: "Folder #{i}", color: nil, description: nil})

    test "up to the cap every folder is shown" do
      assigns = %{folders: folders(3), current_folder: nil}
      assert length(MediaBrowser.shown_folders(assigns)) == 3
      assert MediaBrowser.hidden_folder_count(assigns) == 0
    end

    test "past the cap the first ones, the rest counted" do
      cap = MediaBrowser.folder_cap()
      assigns = %{folders: folders(cap + 12), current_folder: %{uuid: "here"}}

      assert MediaBrowser.shown_folders(assigns) == Enum.take(assigns.folders, cap)
      assert MediaBrowser.hidden_folder_count(assigns) == 12
    end

    test "Show all folders brings them all, for that folder only" do
      cap = MediaBrowser.folder_cap()
      all = folders(cap + 12)

      here = %{folders: all, current_folder: %{uuid: "here"}, all_folders_shown: "here"}
      assert MediaBrowser.shown_folders(here) == all
      assert MediaBrowser.hidden_folder_count(here) == 0

      elsewhere = %{here | current_folder: %{uuid: "elsewhere"}}
      assert length(MediaBrowser.shown_folders(elsewhere)) == cap

      top = %{here | current_folder: nil}
      assert length(MediaBrowser.shown_folders(top)) == cap
    end
  end

  describe "fit_key/1 (when Auto measures again)" do
    @base %{
      view_mode: "grid",
      file_view: "folders",
      current_folder: %{uuid: "here"},
      folders: [%{uuid: "a"}, %{uuid: "b"}],
      current_page: 1,
      selected_files: MapSet.new()
    }

    test "it changes with how the files are drawn and what stands above them" do
      key = MediaBrowser.fit_key(@base)

      refute MediaBrowser.fit_key(%{@base | view_mode: "list"}) == key
      refute MediaBrowser.fit_key(%{@base | file_view: "all"}) == key
      refute MediaBrowser.fit_key(%{@base | current_folder: %{uuid: "there"}}) == key
      refute MediaBrowser.fit_key(%{@base | folders: [%{uuid: "a"}]}) == key
      refute MediaBrowser.fit_key(Map.put(@base, :filter_trash, true)) == key
    end

    test "a page turn or a selection does not change it" do
      key = MediaBrowser.fit_key(@base)

      assert MediaBrowser.fit_key(%{@base | current_page: 7}) == key
      assert MediaBrowser.fit_key(%{@base | selected_files: MapSet.new(["x"])}) == key
    end

    test "switching libraries or toggling hidden folders changes fit_key and does not leak all_folders_shown" do
      root = Map.put(@base, :current_folder, nil)
      lib_a = Map.put(root, :library_uuid, "lib-a")
      lib_b = Map.put(root, :library_uuid, "lib-b")
      refute MediaBrowser.fit_key(lib_a) == MediaBrowser.fit_key(lib_b)

      many = for i <- 1..55, do: %{uuid: "f#{i}"}
      exact = for i <- 1..50, do: %{uuid: "f#{i}"}

      refute MediaBrowser.fit_key(%{root | folders: many}) ==
               MediaBrowser.fit_key(%{root | folders: exact})

      # Expanding >50 folders at library A's root does not expand library B's root.
      shown_a =
        Map.merge(root, %{
          library_uuid: "lib-a",
          folders: many,
          all_folders_shown: {:top, "lib-a", nil}
        })

      shown_b = %{shown_a | library_uuid: "lib-b"}
      assert length(MediaBrowser.shown_folders(shown_a)) == 55
      assert length(MediaBrowser.shown_folders(shown_b)) == 50
    end
  end

  describe "Embed.build_nav_query/1 per_page validation" do
    test "omits empty or non-positive per_page values on pages past 1" do
      alias PhoenixKitWeb.Components.MediaBrowser.Embed

      assert Embed.build_nav_query(%{page: 2, per_page: ""}) == %{"page" => 2}
      assert Embed.build_nav_query(%{page: 2, per_page: 0}) == %{"page" => 2}
      assert Embed.build_nav_query(%{page: 2, per_page: -5}) == %{"page" => 2}
      assert Embed.build_nav_query(%{page: 2, per_page: 20}) == %{"page" => 2, "per_page" => 20}
    end
  end

  describe "Albums view stack footer pluralization" do
    test "uses genitive singular for Russian totals ending in 1 (e.g. 21)" do
      alias PhoenixKitWeb.Components.MediaBrowser.StacksView

      folder = %{uuid: "f1", name: "Album", color: nil, description: nil, inserted_at: nil}

      file = %{
        file_uuid: "u1",
        filename: "pic.jpg",
        file_type: "image",
        mime_type: "image/jpeg",
        size: 100,
        status: "active",
        urls: %{},
        folder_uuid: "f1",
        rotation: 0,
        width: 100,
        height: 100,
        inserted_at: nil,
        annotation_count: 0,
        comment_count: 0,
        is_linked: false
      }

      html =
        Gettext.with_locale(PhoenixKitWeb.Gettext, "ru", fn ->
          %{
            all_folders: [folder],
            allow_link: false,
            expanded_stacks: MapSet.new(["f1"]),
            featured: nil,
            filter_trash: false,
            folder_actions: false,
            folders: [folder],
            hidden_folders: 0,
            id: "mb",
            just_opened_stack: nil,
            mark: nil,
            myself: %Phoenix.LiveComponent.CID{cid: 1},
            readonly: true,
            removal_guarded: false,
            scope_folder_id: nil,
            select_mode: false,
            selected_files: MapSet.new(),
            stack_files: %{"f1" => [file]},
            stack_previews: %{"f1" => %{previews: [], count: 21}},
            stack_totals: %{"f1" => 21},
            uploaded_files: []
          }
          |> StacksView.stacks_view()
          |> rendered_to_string()
        end)

      assert html =~ "21 файла"
      refute html =~ "21 файлов"
    end
  end

  describe "the list view" do
    defp render_list(overrides) do
      %{
        current_folder: nil,
        drag: false,
        editing_folder_description: nil,
        featured: nil,
        file_view: "folders",
        filter_trash: false,
        folder_actions: false,
        folder_description_text: "",
        folders: [%{uuid: "f1", name: "Photos", color: nil, description: nil, inserted_at: nil}],
        id: "mb",
        myself: %Phoenix.LiveComponent.CID{cid: 1},
        readonly: false,
        mark: nil,
        removal_guarded: false,
        renaming_folder: nil,
        renaming_source: nil,
        renaming_text: "",
        scope: nil,
        scope_folder_id: nil,
        select_mode: false,
        selected_files: MapSet.new(),
        selected_folders: MapSet.new(),
        show_path: false,
        uploaded_files: []
      }
      |> Map.merge(overrides)
      |> ListView.list_view()
      |> rendered_to_string()
      |> LazyHTML.from_fragment()
    end

    defp count(doc, selector), do: doc |> LazyHTML.query(selector) |> Enum.count()

    test "the table's body carries the id Auto measures, folder rows marked as taken" do
      doc = render_list(%{})

      assert count(doc, "table tbody#mb-files") == 1
      assert count(doc, "tbody#mb-files > tr[data-fit-taken]") == 1
      assert count(doc, "tbody#mb-files > tr") == 1
    end

    test "the show-all row takes a row of its own" do
      assert count(
               render_list(%{hidden_folders: 3}),
               ~s(tbody#mb-files > tr[data-fit-taken="row"])
             ) == 1
    end

    test "hidden folders: a row that brings them, with the full count" do
      doc = render_list(%{hidden_folders: 40})
      button = LazyHTML.query(doc, "button#mb-show-all-folders[phx-click=show_all_folders]")

      assert Enum.count(button) == 1
      assert LazyHTML.text(button) =~ "Show all folders (41)"
    end

    test "no hidden folders, no such row" do
      assert count(render_list(%{}), "#mb-show-all-folders") == 0
      assert count(render_list(%{hidden_folders: 0}), "#mb-show-all-folders") == 0
    end
  end
end
