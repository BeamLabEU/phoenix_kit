defmodule PhoenixKitWeb.Live.Components.MediaSelectorModal do
  alias PhoenixKit.Utils.Pagination

  @moduledoc """
  Media selector modal component.

  A reusable modal component for selecting media files from anywhere in the admin panel.
  Supports both single and multiple selection modes.

  ## Usage

      # In parent LiveView, add to socket assigns
      socket
      |> assign(:show_media_selector, false)
      |> assign(:media_selection_mode, :single)
      |> assign(:media_selected_uuids, [])

      # In template (IMPORTANT: Must pass phoenix_kit_current_user for uploads to work)
      <.live_component
        module={PhoenixKitWeb.Live.Components.MediaSelectorModal}
        id="media-selector-modal"
        show={@show_media_selector}
        mode={@media_selection_mode}
        selected_uuids={@media_selected_uuids}
        phoenix_kit_current_user={@phoenix_kit_current_user}
      />

      # To open the modal
      def handle_event("open_media_selector", _params, socket) do
        {:noreply, assign(socket, :show_media_selector, true)}
      end

      # To receive selected media
      def handle_info({:media_selected, file_uuids}, socket) do
        # Handle the selected file UUIDs
        {:noreply, socket |> assign(:gallery_uuids, file_uuids)}
      end

  ## Required host wiring (do not skip — silent failure otherwise)

  This is a `LiveComponent`, so it has no `handle_info` of its own; it
  reports the user's choice by sending a **process message to the host
  LiveView**. The host MUST handle it, or the selection is silently
  dropped (the modal closes, nothing happens — no crash, no warning):

    * `handle_info({:media_selected, file_uuids}, socket)` — **required.**
      Fired when the user confirms; `file_uuids` is the chosen list.
    * `handle_info({:media_selector_closed}, socket)` — recommended (fired
      on cancel/close) so the host can reset its own open-state assign.

  Each host does something different with the files (avatar, gallery,
  product images…), so there is intentionally no `use ...Embed` macro to
  inject this — the handling is yours to write.

  Alternative — `:notify`: pass `notify: {SomeComponent, id}` and the
  result is delivered to that **component** via `send_update` instead
  (`update(%{media_selected: uuids}, socket)` /
  `update(%{media_selector_closed: true}, socket)`), for when the
  consumer is itself a LiveComponent.

  ## Attrs

    * `show` — boolean, controls modal visibility
    * `mode` — `:single` or `:multiple`
    * `selected_uuids` — list of already-selected file UUIDs
    * `phoenix_kit_current_user` — required for uploads to attribute the file
    * `file_type_filter` — `:all` (default), `:image`, `:video`, or `:audio`.
      Filters the library grid AND gates uploads (server-side, not just the
      client `accept` list).
    * `lock_file_type` — `false` (default) treats `file_type_filter` as a
      starting point the user can change; `true` makes it a constraint: the
      type `<select>` is hidden and the change event is refused. Use it
      whenever the selection fills a typed field — an audio slot, an image
      slot — so the user can't pick something the consumer will only reject
      afterwards.
    * `title` — heading for the modal. Pass the picker's purpose ("Select
      Featured Image", "Select Avatar") so the user knows what they are
      choosing FOR. nil (default) derives a type-aware fallback: a locked
      image picker titles itself "Select Image" (or "Select Images" in
      `:multiple` mode); everything else stays "Select Media".
    * `always_show_search` — `false` (default) lets the search/filter row
      hide itself when it could do nothing: a locked picker browsing without
      a query shows it only once the library holds 10+ files (below that
      everything fits on one screen). `true` forces the row to always render.
    * `browse` — `true` (default) shows the library grid + search + type filter;
      `false` is upload-only (dropzone + Confirm; uploaded files auto-select)
    * `user_uuid` — when set, restricts the library to files owned by
      that user; nil (default) shows the full library
    * `scope_folder_id` — when set, restricts both the browse query
      and the post-upload home folder to this folder UUID. Plugins
      scoping the picker to a single domain object (e.g. a catalogue
      item) pass this after lazy-creating their folder; files already
      living elsewhere get a `FolderLink` into the scope folder on
      re-upload rather than being moved out from under their original
      owner. `nil` (default) = no scope, legacy full-library behaviour.
    * `group_by_folder` — `false` (default) lists the scoped library as one
      newest-first grid. `true` (with `scope_folder_id` holding subfolders)
      sorts it by the folder each file sits in — the scope folder first, then
      its subfolders in path order, newest first within each — and opens each
      folder's files with a heading tile in the same grid: its path below the
      scope and its file count. A folder cut by a page break repeats its
      heading on the next page, marked "continued". A file linked into the
      scope (`FolderLink`) is grouped where it is linked unless its home
      folder is inside the scope.
    * `folder_labels` — `%{folder_uuid => name}`: what a folder is called in
      the `group_by_folder` headings instead of its stored name, for hosts
      whose folders stand for records ("sub-2" → "No. 30-2 — Kitchen").
      Folders not in the map keep their own name.
    * `size` — `:default` (a centred window up to 80rem wide, 30 files a
      page) or `:full` (the whole viewport, up to 10 columns, 60 files a
      page) for pickers where many images are chosen from.
    * `per_page` — files per page; defaults by `size`.
    * `allow_id_entry` — `true` (default) puts "Enter a media ID…" in the
      header's ⋮ menu: a small form that takes a file's uuid (pasted from
      the Media page, say) and picks it as a click on its tile would — in
      `:single` mode it confirms at once (the host gets `{:media_selected,
      [uuid]}` / the `notify` update), in `:multiple` mode it joins the
      selection. Only a file the grid could list is taken: the same scope
      (`user_uuid`, `scope_folder_id`, live, not system-managed, no private
      library) and, with `lock_file_type`, the same type. Anything else
      answers "No file with that ID", whether it does not exist or is out of
      the picker's reach. `false` removes the menu entry (the event is refused
      too). An upload-only picker (`browse: false`) never offers it.
  """
  use PhoenixKitWeb, :live_component

  require Logger

  alias Phoenix.LiveView.JS
  alias Phoenix.LiveView.UploadConfig
  alias PhoenixKit.Modules.Storage
  alias PhoenixKit.Modules.Storage.{File, FileInstance, Folder, FolderLink, Libraries, URLSigner}
  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Utils.Format
  alias PhoenixKit.Utils.TreeQuery
  alias PhoenixKitWeb.Components.Core.MediaThumbnail
  alias PhoenixKitWeb.Components.Core.UploadManager
  alias PhoenixKitWeb.ResumableUpload

  import Ecto.Query

  # Import core components
  import PhoenixKitWeb.Components.Core.Icon

  @per_page 30

  def update(assigns, socket) do
    # Check if any enabled buckets exist (a user's own counts: V206)
    has_buckets = Storage.buckets_available?()

    # Save previous state BEFORE assigning new values
    previous_filter = socket.assigns[:file_type_filter]
    was_shown = socket.assigns[:show] || false
    previous_selected_uuids = socket.assigns[:selected_uuids]

    socket =
      socket
      # Before the caller's filter replaces the one the files were chosen under.
      |> keep_chosen_filters()
      |> assign(assigns)
      |> assign(:has_buckets, has_buckets)
      # Normalize once so every handler can rely on :single/:multiple atoms —
      # a consumer passing "multiple" as a string used to work for clicking
      # but crash the upload auto-select's case.
      |> then(&assign(&1, :mode, normalize_mode(&1.assigns[:mode])))
      # Optional cap on how many files a :multiple picker accepts (nil =
      # unlimited). MediaGallery passes its max_count so users can't select
      # past the limit only to have the gallery silently truncate on confirm.
      |> assign_new(:max_select, fn -> nil end)
      |> assign_new(:limit_hit, fn -> false end)
      |> assign_new(:user_uuid, fn -> nil end)
      # When set, restricts both the browse query and the post-upload
      # home folder to this folder UUID. Plugins scoping the picker to
      # a single domain object (e.g. a catalogue item) pass this
      # after lazy-creating their folder.
      |> assign_new(:scope_folder_id, fn -> nil end)
      |> assign_new(:group_by_folder, fn -> false end)
      |> assign_new(:folder_labels, fn -> %{} end)
      |> assign_new(:size, fn -> :default end)
      |> assign_new(:notify, fn -> nil end)
      # `browse: false` → upload-only mode: hide the library grid, search,
      # type filter, pagination, and the accepted-types hint, leaving just the
      # dropzone + Confirm. Uploaded files auto-select, so Confirm still works.
      |> assign_new(:browse, fn -> true end)
      |> assign_new(:file_type_filter, fn -> :all end)
      # `lock_file_type: true` makes `file_type_filter` a constraint rather
      # than a starting point: the type <select> is hidden and the event that
      # changes it is refused. For pickers filling a typed field, where
      # letting someone switch to "All Files" means they can choose a PNG for
      # an audio slot and only learn it was wrong from the rejection.
      # Default false, so existing callers that pass a filter as a starting
      # point keep their switcher.
      |> assign_new(:lock_file_type, fn -> false end)
      # Purpose-specific heading ("Select Featured Image", "Select Avatar", …).
      # nil falls back to a type-aware default — a locked image picker titles
      # itself "Select Image", not the generic "Select Media".
      |> assign_new(:title, fn -> nil end)
      # Force the search/filter row even over a tiny library — see
      # show_search_bar?/1 for when it hides on its own.
      |> assign_new(:always_show_search, fn -> false end)
      # "Enter a media ID…" in the header's ⋮ menu — see the moduledoc.
      |> assign_new(:allow_id_entry, fn -> true end)
      |> assign_new(:id_entry_open, fn -> false end)
      |> assign_new(:id_entry_error, fn -> nil end)
      |> assign_new(:id_entry_value, fn -> "" end)
      |> assign_new(:search_query, fn -> "" end)
      |> assign_new(:current_page, fn -> 1 end)
      |> assign_new(:per_page, fn -> default_per_page(assigns[:size]) end)
      |> assign_new(:uploaded_files, fn -> [] end)
      |> assign_new(:refused_uploads, fn -> [] end)
      |> assign_new(:total_count, fn -> 0 end)
      |> assign_new(:total_pages, fn -> 0 end)
      |> put_upload_rule()
      |> maybe_allow_upload(has_buckets)
      |> drop_refused_entries(previous_filter)

    # Handle selected_uuids - only reset when modal is opening, otherwise
    # preserve selection. Selection is an ORDERED list (not a MapSet): the
    # order the user picked files in is part of the result — MediaGallery
    # treats the first entry as the Featured image, and a set would silently
    # re-sort it on every confirm.
    socket =
      cond do
        # Modal is opening (show transitions from false to true) - initialize from incoming assigns
        assigns[:show] && !was_shown ->
          selected_uuids_list = assigns[:selected_uuids] || []

          socket
          |> assign(
            :selected_uuids,
            normalize_selection(
              selected_uuids_list,
              socket.assigns.mode,
              socket.assigns.max_select
            )
          )
          |> assign(:limit_hit, false)
          |> reset_id_entry()
          |> assign(:refused_uploads, [])

        # Modal already open and has selection state - preserve it
        is_list(previous_selected_uuids) ->
          assign(socket, :selected_uuids, previous_selected_uuids)

        # First mount or no previous state - initialize empty
        true ->
          assign(socket, :selected_uuids, [])
      end

    # Load files if modal is shown
    socket =
      if assigns[:show] do
        {files, total_count} = load_files(socket, socket.assigns.current_page)
        total_pages = Pagination.total_pages(total_count, socket.assigns.per_page)

        socket
        |> assign(:uploaded_files, files)
        |> assign(:total_count, total_count)
        |> assign(:total_pages, total_pages)
      else
        socket
      end

    {:ok, socket}
  end

  defp maybe_allow_upload(socket, has_buckets) do
    cond do
      socket.assigns[:uploads] ->
        socket

      has_buckets ->
        UploadManager.allow_upload(
          socket,
          :media_files,
          upload_options(upload_rule_key(socket))
        )

      true ->
        # No buckets - don't allow upload
        socket
    end
  end

  # The upload takes any file and is never allowed again: replacing it while
  # the browser still refers to it loses the files on their way and can crash
  # the page. The type is checked by the server instead, by the `:validator`
  # when a file is chosen and by `handle_progress/3` while it arrives. The
  # second is all there is on a LiveView without that option.
  @doc false
  # Public so that the branch this LiveView does not take can be tested.
  def upload_options(rule_key, validator? \\ upload_validator_supported?()) do
    options = [
      accept: :any,
      max_entries: Storage.max_upload_files(),
      max_file_size: Storage.max_upload_size_mb() * 1_000_000,
      progress: &handle_progress/3,
      resumable: Storage.resumable_uploads?()
    ]

    if validator?,
      do: options ++ [validator: upload_validator(rule_key)],
      else: options
  end

  # `allow_upload/3` takes a `:validator` from LiveView 1.2.14 on. Asked of the
  # library itself: its upload config has a field for it.
  @doc false
  def upload_validator_supported?(config \\ UploadConfig.__struct__()),
    do: Map.has_key?(config, :validator)

  # The validator is given to `allow_upload/3` once and only gets the entry, so
  # the filter and the lock of the moment are kept in the LiveView's process,
  # where it runs.
  defp upload_rule_key(socket), do: {__MODULE__, :upload_rule, socket.assigns[:myself]}

  defp put_upload_rule(socket) do
    Process.put(
      upload_rule_key(socket),
      {socket.assigns.lock_file_type, socket.assigns.file_type_filter}
    )

    socket
  end

  defp upload_validator(rule_key) do
    fn entry ->
      {locked?, current} = Process.get(rule_key, {false, :all})

      if file_taken?(entry, locked?, current, tagged_filter(entry)),
        do: :ok,
        else: {:error, :not_accepted}
    end
  end

  # A locked type is the caller's constraint and holds for every file. In an
  # unlocked picker the type is the user's own choice, so a file is taken if it
  # fits what is chosen now or what was chosen when it was picked.
  defp file_taken?(entry, locked?, current, chosen) do
    upload_type_allowed?(current, entry) or
      (!locked? and chosen != nil and upload_type_allowed?(chosen, entry))
  end

  # The upload manager tags a file when it is picked: it may hand the file over
  # much later. The tag comes from the browser, which can choose any type in an
  # unlocked picker anyway.
  defp tagged_filter(%{client_meta: %{"pk_type" => "image"}}), do: :image
  defp tagged_filter(%{client_meta: %{"pk_type" => "video"}}), do: :video
  defp tagged_filter(%{client_meta: %{"pk_type" => "audio"}}), do: :audio
  defp tagged_filter(%{client_meta: %{"pk_type" => "all"}}), do: :all
  defp tagged_filter(_entry), do: nil

  # A file that went straight into the upload has no tag: what was chosen then is
  # recorded before it changes. Only files still in the upload are kept.
  defp keep_chosen_filters(socket) do
    case socket.assigns[:uploads][:media_files] do
      nil ->
        assign_new(socket, :chosen_filters, fn -> %{} end)

      config ->
        records = socket.assigns.chosen_filters
        current = socket.assigns.file_type_filter

        kept =
          Map.new(config.entries, fn entry ->
            {entry.ref, Map.get(records, entry.ref) || tagged_filter(entry) || current}
          end)

        assign(socket, :chosen_filters, kept)
    end
  end

  defp forget_chosen_filter(socket, ref),
    do: assign(socket, :chosen_filters, Map.delete(socket.assigns.chosen_filters, ref))

  # A refused file stays listed in the upload. After the type changes it could be
  # tried again, and its old entry would still say "Not accepted" for it.
  defp drop_refused_entries(socket, previous_filter) do
    config = socket.assigns[:uploads][:media_files]

    if config && previous_filter && previous_filter != socket.assigns.file_type_filter do
      config.entries
      |> Enum.reject(& &1.valid?)
      |> Enum.reduce(assign(socket, :refused_uploads, []), &drop_upload_entry(&2, &1.ref))
    else
      socket
    end
  end

  # The entry may be gone already (saved, refused or cancelled a moment ago), or
  # its channel just ending; `cancel_upload/3` raises or exits on those, which
  # would take the host's LiveView down.
  defp drop_upload_entry(socket, ref) do
    socket = forget_chosen_filter(socket, ref)
    config = socket.assigns[:uploads][:media_files]

    if config && Enum.any?(config.entries, &(&1.ref == ref)),
      do: cancel_upload(socket, :media_files, ref),
      else: socket
  catch
    :exit, _reason -> socket
  end

  # What the file dialog offers for a type. A hint only, so an extension the
  # host's `mime` does not know can stand in it.
  defp accept_hint(filter) do
    case accept_for(filter) do
      :any -> false
      list -> Enum.join(list, ",")
    end
  end

  defp accept_for(:image), do: ~w(.jpg .jpeg .png .gif .webp .svg .bmp .avif .heic .heif)
  # `.ogg` sits with audio, not video: `Storage.determine_file_type/2` and the
  # browser's own audio detection both read it as audio, so offering it in a
  # video picker only got it refused afterwards. (Ogg video is `.ogv`.)
  defp accept_for(:video), do: ~w(.mp4 .mov .webm .mkv .avi .m4v .ogv video/*)
  defp accept_for(:audio), do: ~w(.mp3 .m4a .aac .wav .flac .oga .ogg .opus .weba audio/*)
  defp accept_for(_), do: :any

  # Heading fallback when the caller passes no `title`. Only a LOCKED filter
  # speaks in the title — an unlocked filter is a starting point the user can
  # change, so promising "Select Image" there would lie the moment they switch
  # the type dropdown.
  defp default_title(%{lock_file_type: true} = assigns) do
    case {assigns.mode, assigns.file_type_filter} do
      {:single, :image} -> gettext("Select Image")
      {:single, :video} -> gettext("Select Video")
      {:single, :audio} -> gettext("Select Audio")
      {:multiple, :image} -> gettext("Select Images")
      {:multiple, :video} -> gettext("Select Videos")
      {:multiple, :audio} -> gettext("Select Audio")
      _ -> gettext("Select Media")
    end
  end

  defp default_title(_assigns), do: gettext("Select Media")

  # Below this many files everything fits on one screen and search is noise.
  # Well under @per_page (30), so the threshold can never hide search from a
  # library that actually paginates.
  @search_bar_threshold 10

  # The search/filter row earns its place only when it can do something.
  # An active query always keeps it (the user must be able to refine or
  # clear), `always_show_search` forces it, and unlocked pickers keep it
  # because the type dropdown is the only way to widen the scope back out.
  # What remains is a locked picker browsing without a query — there the row
  # shows only once the library is big enough for search to beat scrolling.
  defp show_search_bar?(assigns) do
    cond do
      assigns.always_show_search -> true
      assigns.search_query != "" -> true
      not assigns.lock_file_type -> true
      true -> assigns.total_count >= @search_bar_threshold
    end
  end

  # Empty-state copy per type, split by whether a search came up dry or the
  # library is simply empty.
  defp empty_title(:image), do: gettext("No images yet")
  defp empty_title(:video), do: gettext("No videos yet")
  defp empty_title(:audio), do: gettext("No audio files yet")
  defp empty_title(_), do: gettext("No media files yet")

  defp empty_icon(:video), do: "hero-video-camera"
  defp empty_icon(:audio), do: "hero-musical-note"
  defp empty_icon(_), do: "hero-photo"

  # Modal copy that reflects the active type filter, so an all/video picker
  # doesn't always say "images". Referenced from the template.
  defp selection_hint(:single, :image), do: gettext("Click on an image to select it")
  defp selection_hint(:single, :video), do: gettext("Click on a video to select it")
  defp selection_hint(:single, :audio), do: gettext("Click on an audio file to select it")
  defp selection_hint(:single, _), do: gettext("Click on a file to select it")
  defp selection_hint(_multiple, :image), do: gettext("Select one or more images")
  defp selection_hint(_multiple, :video), do: gettext("Select one or more videos")
  defp selection_hint(_multiple, :audio), do: gettext("Select one or more audio files")
  defp selection_hint(_multiple, _), do: gettext("Select one or more files")

  defp accepted_types_hint(:image), do: gettext("Images")
  defp accepted_types_hint(:video), do: gettext("Videos")
  defp accepted_types_hint(:audio), do: gettext("Audio files")
  defp accepted_types_hint(_), do: gettext("Images, videos, or documents")

  # Authoritative server-side type gate for uploads: the file dialog's `accept`
  # hint does not bind a dropped file, nor anything a browser sends.
  defp upload_type_allowed?(:image, entry),
    do: entry_file_type(entry) == "image" and offered_image?(entry)

  defp upload_type_allowed?(:video, entry), do: entry_file_type(entry) == "video"
  defp upload_type_allowed?(:audio, entry), do: entry_file_type(entry) == "audio"
  defp upload_type_allowed?(_all, _entry), do: true

  # A browser calls TIFF and PSD images too, and neither can be counted on to
  # show in the picker (a PSD gets no sizes at all). So an image must also be
  # one the file dialog offers, by extension or by type, as LiveView matches it.
  defp offered_image?(entry) do
    extensions = accept_for(:image)

    String.downcase(Path.extname(entry.client_name), :ascii) in extensions or
      Enum.any?(extensions, &(MIME.type(String.trim_leading(&1, ".")) == entry.client_type))
  end

  # The filename is passed as well as the mime type: browsers report `.m4a`
  # and `.flac` as `application/octet-stream` (or as nothing at all), and a
  # file the `accept` hint above invited must not be refused by this gate.
  defp entry_file_type(entry) do
    Storage.determine_file_type(entry.client_type, entry.client_name)
  end

  defp off_type_upload_error(:image), do: gettext("Only image files can be added here.")
  defp off_type_upload_error(:video), do: gettext("Only video files can be added here.")
  defp off_type_upload_error(:audio), do: gettext("Only audio files can be added here.")
  defp off_type_upload_error(_), do: gettext("Only the allowed file types can be added here.")

  def handle_event("noop", _params, socket) do
    # No-op event to prevent click propagation
    {:noreply, socket}
  end

  def handle_event("toggle_selection", %{"file-uuid" => file_uuid}, socket) do
    selected_uuids = socket.assigns.selected_uuids

    if file_uuid in selected_uuids or selectable?(socket, file_uuid),
      do: {:noreply, toggle(socket, file_uuid)},
      else: {:noreply, socket}
  end

  def handle_event("confirm_selection", _params, socket) do
    {:noreply, confirm_selection(socket)}
  end

  # Double-click on a tile in single mode: pick that file and confirm in one
  # gesture, file-dialog style. Multiple mode ignores it — a double-click
  # there is just an emphatic toggle, not "I'm done".
  def handle_event("quick_confirm", %{"file-uuid" => file_uuid}, socket) do
    if socket.assigns.mode == :single and selectable?(socket, file_uuid) do
      {:noreply,
       socket
       |> assign(:selected_uuids, [file_uuid])
       |> confirm_selection()}
    else
      {:noreply, socket}
    end
  end

  # "Enter a media ID…": the ⋮ menu reveals the form, Cancel / Esc hides it.
  def handle_event("open_id_entry", _params, socket) do
    if id_entry_available?(socket.assigns),
      do: {:noreply, socket |> reset_id_entry() |> assign(:id_entry_open, true)},
      else: {:noreply, socket}
  end

  def handle_event("close_id_entry", _params, socket) do
    {:noreply, reset_id_entry(socket)}
  end

  def handle_event("submit_id_entry", params, socket) do
    if id_entry_available?(socket.assigns) do
      # Matched, not get_in/2: a forged `media_id` that is not a map must be
      # refused like an empty field, not crash the picker.
      raw =
        case params do
          %{"media_id" => %{"id" => raw}} when is_binary(raw) -> raw
          _ -> ""
        end

      {:noreply, enter_media_id(socket, raw)}
    else
      {:noreply, socket}
    end
  end

  def handle_event("close_modal", _params, socket) do
    case socket.assigns[:notify] do
      {module, id} ->
        send_update(module, id: id, media_selector_closed: true)

      _ ->
        send(self(), {:media_selector_closed})
    end

    {:noreply, socket |> assign(:refused_uploads, []) |> assign(:show, false)}
  end

  def handle_event("search", %{"search" => %{"query" => query}}, socket) do
    {:noreply, apply_search(socket, query)}
  end

  def handle_event("clear_search", _params, socket) do
    {:noreply, apply_search(socket, "")}
  end

  def handle_event("filter_type", _params, %{assigns: %{lock_file_type: true}} = socket) do
    # The <select> is hidden when locked, but the event is still reachable
    # from a console — and the consumer is relying on the constraint to know
    # what it's getting back, so enforce it here rather than in the markup.
    {:noreply, socket}
  end

  def handle_event("filter_type", %{"filter" => filter}, socket) do
    parsed_filter = parse_filter(filter)

    socket =
      socket
      |> keep_chosen_filters()
      |> assign(:file_type_filter, parsed_filter)
      |> put_upload_rule()
      |> drop_refused_entries(socket.assigns.file_type_filter)
      |> assign(:current_page, 1)

    {files, total_count} = load_files(socket, 1)
    total_pages = Pagination.total_pages(total_count, socket.assigns.per_page)

    socket =
      socket
      |> assign(:uploaded_files, files)
      |> assign(:total_count, total_count)
      |> assign(:total_pages, total_pages)

    {:noreply, socket}
  end

  def handle_event("change_page", %{"page" => page}, socket) do
    # The payload is client-controlled — a malformed value must not crash the
    # host LiveView (this component runs inside the caller's process).
    page =
      case Integer.parse(to_string(page)) do
        {n, ""} when n > 0 -> n
        _ -> 1
      end

    {files, total_count} = load_files(socket, page)
    total_pages = Pagination.total_pages(total_count, socket.assigns.per_page)

    socket =
      socket
      |> assign(:current_page, page)
      |> assign(:uploaded_files, files)
      |> assign(:total_count, total_count)
      |> assign(:total_pages, total_pages)

    {:noreply, socket}
  end

  def handle_event("cancel_upload", %{"ref" => ref}, socket) do
    refused = Enum.reject(socket.assigns.refused_uploads, &(&1.ref == ref))

    {:noreply, socket |> assign(:refused_uploads, refused) |> drop_upload_entry(ref)}
  end

  def handle_event("validate", _params, socket) do
    {:noreply, forget_retried(socket)}
  end

  def handle_event("save", _params, socket) do
    {files, total_count} = load_files(socket, 1)
    total_pages = Pagination.total_pages(total_count, socket.assigns.per_page)

    socket =
      socket
      |> assign(:current_page, 1)
      |> assign(:uploaded_files, files)
      |> assign(:total_count, total_count)
      |> assign(:total_pages, total_pages)

    {:noreply, socket}
  end

  # Adds or removes one file — a remove always, an add only for a file this
  # picker lists (`selectable?/2`, checked by the caller).
  defp toggle(socket, file_uuid) do
    selected_uuids = socket.assigns.selected_uuids
    mode = socket.assigns.mode

    Logger.debug(
      "MediaSelectorModal toggle_selection: mode=#{inspect(mode)}, file_uuid=#{file_uuid}"
    )

    # `update/2` normalizes :mode, so only the two atoms reach here. Appending
    # (not set-insertion) keeps the user's pick order — see update/2.
    {new_selected_uuids, limit_hit} =
      case mode do
        :multiple ->
          cond do
            file_uuid in selected_uuids ->
              {List.delete(selected_uuids, file_uuid), false}

            selection_at_cap?(selected_uuids, socket.assigns.max_select) ->
              # At the cap: reject the add and surface the limit instead of
              # letting the consumer silently truncate on confirm.
              {selected_uuids, true}

            true ->
              {selected_uuids ++ [file_uuid], false}
          end

        :single ->
          {[file_uuid], false}
      end

    socket
    |> assign(:selected_uuids, new_selected_uuids)
    |> assign(:limit_hit, limit_hit)
  end

  # The host points a record at whatever comes back (an avatar, a featured
  # image), so a uuid the browser sends is taken only when this picker could
  # have listed that file: live, inside the scope folder, the user's own when
  # restricted, of the locked type — whatever page or search is showing. An
  # upload-only picker lists nothing; its uploads select themselves.
  defp selectable?(%{assigns: %{browse: false}}, _file_uuid), do: false

  defp selectable?(socket, file_uuid) do
    visible_file?(
      socket,
      file_uuid,
      if(socket.assigns[:lock_file_type], do: socket.assigns.file_type_filter, else: :all)
    )
  end

  # Whether the grid could list this file under the given type filter — the
  # same scopes as `load_files/2`, whatever page or search is showing.
  defp visible_file?(socket, file_uuid, type) do
    case Ecto.UUID.cast(file_uuid) do
      {:ok, uuid} when byte_size(file_uuid) == 36 ->
        from(f in File, where: f.uuid == ^uuid)
        |> where([f], f.status != "trashed" and f.system_managed == false)
        |> Libraries.exclude_user_libraries()
        |> scope_files_by_user(socket.assigns[:user_uuid])
        |> scope_files_by_folder(socket.assigns[:scope_folder_id])
        |> scope_files_by_type(type)
        |> PhoenixKit.Config.get_repo().exists?()

      _ ->
        false
    end
  end

  # Closes the "Enter a media ID" form and puts focus back on the ⋮ that
  # opened it: the form (and the focused field in it) is about to go.
  defp close_id_entry_js(id, myself) do
    "close_id_entry"
    |> JS.push(target: myself)
    |> JS.focus(to: "##{id}-more-menu [data-row-menu-trigger]")
  end

  defp id_entry_available?(assigns),
    do: assigns[:allow_id_entry] == true and assigns[:browse] != false

  defp reset_id_entry(socket) do
    socket
    |> assign(:id_entry_open, false)
    |> assign(:id_entry_error, nil)
    |> assign(:id_entry_value, "")
  end

  # A typed or pasted uuid picks its file exactly as a click on its tile
  # would — in :single mode that is the click plus Confirm (the host gets
  # what Confirm sends), in :multiple mode the file joins the selection.
  defp enter_media_id(socket, raw) do
    value = String.trim(raw)
    socket = assign(socket, :id_entry_value, value)

    with {:ok, uuid} <- parse_media_id(value),
         :ok <- check_entered_file(socket, uuid) do
      pick_entered_file(socket, uuid)
    else
      {:error, message} -> assign(socket, :id_entry_error, message)
    end
  end

  defp parse_media_id(""), do: {:error, gettext("Enter a media ID.")}

  defp parse_media_id(value) do
    case Ecto.UUID.cast(value) do
      {:ok, uuid} when byte_size(value) == 36 -> {:ok, uuid}
      _ -> {:error, gettext("That is not a valid media ID.")}
    end
  end

  # Unknown and out-of-reach read the same, so the form can't be used to
  # probe for files the picker would not list. Only a file the picker could
  # list but for its locked type says why: the user can see that one exists.
  defp check_entered_file(socket, uuid) do
    locked_type = if socket.assigns[:lock_file_type], do: socket.assigns.file_type_filter

    cond do
      selectable?(socket, uuid) ->
        :ok

      locked_type not in [nil, :all] and visible_file?(socket, uuid, :all) ->
        {:error, wrong_type_error(locked_type)}

      true ->
        {:error, gettext("No file with that ID")}
    end
  end

  defp pick_entered_file(%{assigns: %{mode: :single}} = socket, uuid) do
    socket
    |> reset_id_entry()
    |> assign(:selected_uuids, [uuid])
    |> confirm_selection()
  end

  defp pick_entered_file(socket, uuid) do
    cond do
      uuid in socket.assigns.selected_uuids ->
        reset_id_entry(socket)

      selection_at_cap?(socket.assigns.selected_uuids, socket.assigns.max_select) ->
        socket
        |> assign(:limit_hit, true)
        |> assign(
          :id_entry_error,
          gettext("Maximum %{count} files", count: socket.assigns.max_select)
        )

      true ->
        socket
        |> reset_id_entry()
        |> toggle(uuid)
    end
  end

  defp wrong_type_error(:image), do: gettext("That file is not an image.")
  defp wrong_type_error(:video), do: gettext("That file is not a video.")
  defp wrong_type_error(:audio), do: gettext("That file is not an audio file.")
  defp wrong_type_error(_type), do: gettext("That file is not the right type.")

  defp confirm_selection(socket) do
    selected_uuids = socket.assigns.selected_uuids

    # `on_select` first, as the wrapper's own event override delivers: the
    # pick-by-ID and double-click paths come through this private function, not
    # through the wrapper's "confirm_selection" event clause, so without this
    # branch they fell to the default message and the host's on_select never
    # fired (the pick was silently lost).
    case socket.assigns[:on_select] do
      {module, id, action} ->
        case List.first(selected_uuids) do
          nil -> :ok
          file_uuid -> send_update(module, %{id: id, action: action, file_uuid: file_uuid})
        end

      _ ->
        case socket.assigns[:notify] do
          {module, id} ->
            send_update(module, id: id, media_selected: selected_uuids)

          _ ->
            # Default: send to parent LiveView process
            send(self(), {:media_selected, selected_uuids})
        end
    end

    socket |> assign(:refused_uploads, []) |> assign(:show, false)
  end

  defp apply_search(socket, query) do
    socket =
      socket
      |> assign(:search_query, query)
      |> assign(:current_page, 1)

    {files, total_count} = load_files(socket, 1)
    total_pages = Pagination.total_pages(total_count, socket.assigns.per_page)

    socket
    |> assign(:uploaded_files, files)
    |> assign(:total_count, total_count)
    |> assign(:total_pages, total_pages)
  end

  defp handle_progress(:media_files, entry, socket) do
    %{lock_file_type: locked?, file_type_filter: current, chosen_filters: records} =
      socket.assigns

    chosen = Map.get(records, entry.ref) || tagged_filter(entry)

    cond do
      # Already cancelled: its last progress report was still on the way.
      entry.cancelled? ->
        {:noreply, socket}

      not file_taken?(entry, locked?, current, chosen) ->
        # The validator has refused most of these already. What is left: a type
        # the caller locked after the file was chosen, and any off-type file on
        # a LiveView without the option. Neither is stored.
        {:noreply,
         socket
         |> refuse_upload(entry)
         |> put_flash(:error, off_type_upload_error(current))}

      entry.done? ->
        # Consume the uploaded entry and capture the file ID
        uploaded_results =
          ResumableUpload.consume(socket, entry, fn %{path: path} ->
            process_upload(socket, path, entry)
          end)

        # Check if upload failed and handle error
        socket =
          case uploaded_results do
            file_uuid when is_binary(file_uuid) ->
              # Success - reload files and auto-select
              {files, total_count} = load_files(socket, socket.assigns.current_page)
              total_pages = Pagination.total_pages(total_count, socket.assigns.per_page)

              selected_uuids =
                case socket.assigns.mode do
                  :single ->
                    [file_uuid]

                  :multiple ->
                    # Respect the cap: an upload past it still stores the file
                    # (it appears in the grid), it just isn't auto-selected.
                    if selection_at_cap?(socket.assigns.selected_uuids, socket.assigns.max_select) do
                      socket.assigns.selected_uuids
                    else
                      Enum.uniq(socket.assigns.selected_uuids ++ [file_uuid])
                    end
                end

              socket
              |> assign(:uploaded_files, files)
              |> assign(:total_count, total_count)
              |> assign(:total_pages, total_pages)
              |> assign(:selected_uuids, selected_uuids)

            _ ->
              # Upload failed - show error message. The consume postponed, so
              # a resumable upload keeps the bytes it received; the entry is
              # cancelled rather than left in the upload.
              socket
              |> list_failed(entry, "not_saved")
              |> drop_upload_entry(entry.ref)
              |> put_flash(
                :error,
                gettext(
                  "Upload failed: No storage buckets configured. Please configure at least one storage bucket before uploading files."
                )
              )
          end

        {:noreply, forget_chosen_filter(socket, entry.ref)}

      true ->
        {:noreply, socket}
    end
  end

  # Cancels a file which is already being sent.
  defp refuse_upload(socket, entry) do
    socket
    |> drop_upload_entry(entry.ref)
    |> list_failed(entry, "not_accepted")
  end

  # The upload panel reads an entry that has vanished as saved, so it is told
  # otherwise. One row per entry, even when a cancel did not go through.
  defp list_failed(socket, entry, error) do
    file = %{
      ref: entry.ref,
      key: UploadManager.client_key(entry),
      size: entry.client_size,
      error: error
    }

    others = Enum.reject(socket.assigns.refused_uploads, &(&1.ref == entry.ref))

    assign(socket, :refused_uploads, others ++ [file])
  end

  # A file handed over again is a new entry: the refusal of the old one is over.
  defp forget_retried(socket) do
    entries =
      case socket.assigns[:uploads][:media_files] do
        nil -> []
        config -> config.entries
      end

    refused =
      Enum.reject(socket.assigns.refused_uploads, fn file ->
        Enum.any?(entries, &(&1.ref != file.ref and UploadManager.client_key(&1) == file.key))
      end)

    assign(socket, :refused_uploads, refused)
  end

  defp process_upload(socket, path, entry) do
    ext = Path.extname(entry.client_name) |> String.replace_leading(".", "")
    mime_type = entry.client_type || MIME.from_path(entry.client_name)
    file_type = Storage.determine_file_type(mime_type, entry.client_name)

    current_user = socket.assigns[:phoenix_kit_current_user]

    if current_user do
      user_uuid = current_user.uuid
      file_hash = Auth.calculate_file_hash(path)

      case Storage.store_file_in_buckets(
             path,
             file_type,
             user_uuid,
             file_hash,
             ext,
             entry.client_name,
             mime_type: mime_type
           ) do
        {:ok, file, :duplicate} ->
          Logger.info("Duplicate file uploaded: #{file.uuid}")
          # The same bytes may be in the trash: an upload is meant to be picked.
          file = Storage.revive_duplicate(file)
          _ = maybe_set_folder(file, socket.assigns[:scope_folder_id])
          {:ok, file.uuid}

        {:ok, file} ->
          Logger.info("New file uploaded: #{file.uuid}")
          _ = maybe_set_folder(file, socket.assigns[:scope_folder_id])
          {:ok, file.uuid}

        # Postponed, not taken: `ResumableUpload.consume/3` deletes the received
        # bytes of a file it hands over, and they would have to be sent again.
        {:error, reason} ->
          Logger.error("Upload failed: #{inspect(reason)}")
          {:postpone, :error}
      end
    else
      Logger.error("Upload failed: No authenticated user")
      {:postpone, :error}
    end
  end

  # When the picker is scoped to a folder, ensure the file is visible
  # in that folder. Three cases:
  # - Same folder (or already linked): no-op.
  # - File has no home yet: adopt as home (set folder_uuid).
  # - File has a different home: add a `FolderLink` so the file
  #   appears in both folders without being yanked from its current
  #   owner. Callers doing per-object isolation (catalogue items)
  #   rely on this so uploading the same file to two items leaves
  #   both with their own reference.
  defp maybe_set_folder(_file, nil), do: :noop

  defp maybe_set_folder(%File{folder_uuid: current}, new) when current == new,
    do: :already_in_folder

  # Adopt a file with no home, link one homed elsewhere — the one attach
  # rule (`Storage.attach_file_to_folder/2`), which also refuses a trashed
  # folder or one in another library.
  defp maybe_set_folder(%File{} = file, folder_uuid) do
    file
    |> Storage.attach_file_to_folder(folder_uuid)
    |> warn_on_folder_error(file.uuid, folder_uuid)
  end

  defp warn_on_folder_error({:ok, _} = result, _file_uuid, _folder_uuid), do: result

  defp warn_on_folder_error({:error, reason} = result, file_uuid, folder_uuid) do
    Logger.warning(
      "MediaSelectorModal: could not scope file #{file_uuid} to folder #{folder_uuid}: #{inspect(reason)}"
    )

    result
  end

  defp load_files(socket, page) do
    repo = PhoenixKit.Config.get_repo()
    per_page = socket.assigns.per_page

    query =
      from(f in File)
      # Don't suggest trashed, system-managed, or private-library files.
      |> where([f], f.status != "trashed" and f.system_managed == false)
      |> Libraries.exclude_user_libraries()
      |> scope_files_by_user(socket.assigns[:user_uuid])
      |> scope_files_by_folder(socket.assigns[:scope_folder_id])
      |> scope_files_by_type(socket.assigns.file_type_filter)
      |> scope_files_by_search(socket.assigns.search_query)

    total_count = repo.aggregate(query, :count, :uuid)
    offset = (page - 1) * per_page

    {files, file_groups} =
      page_files(query, folder_groups(socket), per_page, offset, repo)

    file_uuids = Enum.map(files, & &1.uuid)

    instances_by_file =
      if Enum.any?(file_uuids) do
        from(fi in FileInstance, where: fi.file_uuid in ^file_uuids)
        |> repo.all()
        |> Enum.group_by(& &1.file_uuid)
      else
        %{}
      end

    # The language and the site's primary language, read once for the batch.
    alt_opts = MediaThumbnail.alt_opts()

    # Files in a private library get time-window URLs; one query for all.
    private = files |> Enum.map(& &1.library_uuid) |> Libraries.private_among()

    files_with_urls =
      files
      |> Enum.zip(file_groups)
      |> Enum.map(fn {file, group} ->
        instances = Map.get(instances_by_file, file.uuid, [])

        urls =
          generate_urls_from_instances(
            instances,
            file.uuid,
            to_string(file.library_uuid) in private
          )

        %{
          file_uuid: file.uuid,
          filename: file.original_file_name || file.file_name || "Unknown",
          # The file's own alt text in the page's language; without one the
          # thumbnail keeps the file name, which is what this grid lists files by.
          alt: MediaThumbnail.alt_text(file, alt_opts),
          # Reconciled against the row's own evidence — see
          # `Storage.display_file_type/1`.
          file_type: Storage.display_file_type(file),
          mime_type: file.mime_type,
          size: file.size,
          urls: urls,
          # Saved orientation — thumbnails apply it as a CSS transform, so
          # the picker shows images the same way up as the media grid.
          rotation: Map.get(file.metadata || %{}, "rotation"),
          width: get_dimension_from_instances(instances, :width),
          height: get_dimension_from_instances(instances, :height),
          # The folder heading this file is listed under (`group_by_folder`),
          # nil when the picker is not grouped.
          group: group
        }
      end)

    {files_with_urls, total_count}
  end

  # One page of files, each paired with its folder group: newest first, or —
  # grouped — in folder order, then newest first within a folder.
  # `inserted_at` is second-precision, so a batch upload ties; the uuid
  # (UUIDv7, time-ordered) breaks the tie, or LIMIT/OFFSET pages have no
  # stable order and a file can show on two pages while another shows on none.
  defp page_files(query, nil, per_page, offset, repo) do
    files =
      query
      |> order_by([f], desc: f.inserted_at, desc: f.uuid)
      |> limit(^per_page)
      |> offset(^offset)
      |> repo.all()

    {files, List.duplicate(nil, length(files))}
  end

  defp page_files(query, groups, per_page, offset, repo) do
    ordered = Enum.map(groups, & &1.uuid)

    rows =
      query
      |> with_group_position(ordered)
      |> order_by([f, lp],
        asc:
          fragment(
            "COALESCE(array_position(?, ?), ?)",
            type(^ordered, {:array, UUIDv7}),
            f.folder_uuid,
            lp.pos
          ),
        desc: f.inserted_at,
        desc: f.uuid
      )
      |> select(
        [f, lp],
        {f,
         fragment(
           "COALESCE(array_position(?, ?), ?)",
           type(^ordered, {:array, UUIDv7}),
           f.folder_uuid,
           lp.pos
         )}
      )
      |> limit(^per_page)
      |> offset(^offset)
      |> repo.all()

    by_position = group_positions(query, groups, ordered, repo)
    {files, positions} = Enum.unzip(rows)
    {files, Enum.map(positions, &Map.get(by_position, &1))}
  end

  # A file's group is its home folder when that is inside the scope,
  # otherwise the first scope folder (in path order) it is linked into.
  defp with_group_position(query, ordered) do
    link_positions =
      from(fl in FolderLink,
        where: fl.folder_uuid in type(^ordered, {:array, UUIDv7}),
        group_by: fl.file_uuid,
        select: %{
          file_uuid: fl.file_uuid,
          pos:
            min(
              fragment("array_position(?, ?)", type(^ordered, {:array, UUIDv7}), fl.folder_uuid)
            )
        }
      )

    join(query, :left, [f], lp in subquery(link_positions), on: lp.file_uuid == f.uuid)
  end

  # Position (1-based, in `ordered`) → the group with its file count over the
  # whole filtered list and the offset its first file sits at — what the
  # heading shows and what tells a page that a folder continues from the one
  # before.
  defp group_positions(query, groups, ordered, repo) do
    counts =
      from(
        x in subquery(
          query
          |> with_group_position(ordered)
          |> select([f, lp], %{
            pos:
              fragment(
                "COALESCE(array_position(?, ?), ?)",
                type(^ordered, {:array, UUIDv7}),
                f.folder_uuid,
                lp.pos
              )
          })
        ),
        group_by: x.pos,
        select: {x.pos, count()}
      )
      |> repo.all()
      |> Map.new()

    groups
    |> Enum.with_index(1)
    |> Enum.map_reduce(0, fn {group, pos}, start ->
      count = Map.get(counts, pos, 0)
      {{pos, Map.merge(group, %{count: count, start: start})}, start + count}
    end)
    |> elem(0)
    |> Map.new()
  end

  # `group_by_folder` on a scope that has subfolders: the scope folder and
  # every folder beneath it in path order (a folder, then its subfolders by
  # name, depth first), labelled by their path below the scope — the scope
  # folder by its own name. nil = a flat, ungrouped list.
  defp folder_groups(%{assigns: %{group_by_folder: true, scope_folder_id: scope} = assigns})
       when is_binary(scope) and scope != "" do
    labels = assigns[:folder_labels] || %{}

    uuids = TreeQuery.subtree_uuids(Folder, [scope])

    folders =
      from(fo in Folder,
        where: fo.uuid in type(^uuids, {:array, UUIDv7}),
        select: {fo.uuid, fo.name, fo.parent_uuid}
      )
      |> PhoenixKit.Config.get_repo().all()

    in_tree = MapSet.new(folders, &elem(&1, 0))

    case {length(folders), Enum.find(folders, &(elem(&1, 2) not in in_tree))} do
      {n, root} when n > 1 and root != nil ->
        by_parent = Enum.group_by(folders, &elem(&1, 2))

        root
        |> folder_paths([], by_parent, labels)
        |> Enum.map(fn
          {uuid, []} -> %{uuid: uuid, label: Map.get(labels, uuid) || elem(root, 1)}
          {uuid, path} -> %{uuid: uuid, label: Enum.join(path, " / ")}
        end)

      _ ->
        nil
    end
  end

  defp folder_groups(_socket), do: nil

  # Subfolders sort by their stored name, numbers by value ("sub-2" before
  # "sub-10"); a host label (`folder_labels`) only changes what is shown.
  defp folder_paths({uuid, _name, _parent}, path, by_parent, labels) do
    children =
      by_parent
      |> Map.get(uuid, [])
      |> Enum.sort_by(fn {_uuid, name, _parent} -> natural_key(name) end)

    [
      {uuid, path}
      | Enum.flat_map(children, fn {child_uuid, name, _parent} = child ->
          folder_paths(child, path ++ [Map.get(labels, child_uuid) || name], by_parent, labels)
        end)
    ]
  end

  defp natural_key(name) do
    ~r/(\d+)/
    |> Regex.split(String.downcase(name || ""), include_captures: true, trim: true)
    |> Enum.map(fn part ->
      case Integer.parse(part) do
        {number, ""} -> {0, number, ""}
        _ -> {1, 0, part}
      end
    end)
  end

  defp default_per_page(:full), do: @per_page * 2
  defp default_per_page(_size), do: @per_page

  defp container_class(:full), do: "min-h-screen p-2 flex items-stretch justify-center"

  defp container_class(_size),
    do: "min-h-screen px-2 py-2 sm:px-4 sm:py-6 flex items-center justify-center"

  defp panel_class(:full),
    do:
      "bg-base-100 rounded-lg shadow-2xl w-full h-[calc(100dvh-1rem)] overflow-hidden flex flex-col"

  defp panel_class(_size),
    do:
      "bg-base-100 rounded-lg shadow-2xl max-w-7xl w-full max-h-[90vh] overflow-hidden flex flex-col"

  defp grid_class(:full),
    do: "grid grid-cols-3 sm:grid-cols-4 md:grid-cols-6 lg:grid-cols-8 2xl:grid-cols-10 gap-2"

  defp grid_class(_size),
    do: "grid grid-cols-2 md:grid-cols-3 lg:grid-cols-4 xl:grid-cols-5 gap-3"

  # The grid's runs: consecutive files under the same folder heading. An
  # ungrouped picker is one run without a heading. A run that opens a page
  # but whose folder began on an earlier page is marked `continued?`.
  defp file_runs(files, current_page, per_page) do
    offset = (current_page - 1) * per_page

    files
    |> Enum.chunk_by(&(Map.get(&1, :group) && &1.group.uuid))
    |> Enum.with_index()
    |> Enum.map(fn {[first | _] = run, index} ->
      group = Map.get(first, :group)

      %{
        group: group,
        files: run,
        continued?: index == 0 and group != nil and group.start < offset
      }
    end)
  end

  # Scope helpers for load_files/2. Each one returns the query
  # unchanged when the scope isn't set, otherwise narrows it. Keeps
  # load_files readable and lets credo stop yelling about cyclomatic
  # complexity on the combined set of scope branches.

  defp scope_files_by_user(query, nil), do: query

  defp scope_files_by_user(query, user_uuid),
    do: where(query, [f], f.user_uuid == ^user_uuid)

  # Scope to a specific folder when the caller provides one. Without
  # a scope, the picker shows the full user library (legacy behavior).
  # Files that are `FolderLink`-attached to the scope folder are
  # included too, so per-object pickers still see files that live in
  # another object's folder but are also shared with this one.
  defp scope_files_by_folder(query, nil), do: query

  # Scopes to the folder AND every nested folder beneath it, so a picker
  # scoped to (e.g.) an order's folder also surfaces images uploaded into
  # its sub-order subfolders.
  defp scope_files_by_folder(query, folder_uuid) do
    # One recursive query, however deep the tree (the order-keeping
    # `Storage.folder_subtree_uuids/1` costs one per level).
    folder_uuids = TreeQuery.subtree_uuids(Folder, [folder_uuid])

    linked_subq =
      from(fl in FolderLink,
        where: fl.folder_uuid in ^folder_uuids,
        select: fl.file_uuid
      )

    where(query, [f], f.folder_uuid in ^folder_uuids or f.uuid in subquery(linked_subq))
  end

  defp scope_files_by_type(query, :image), do: where(query, [f], f.file_type == "image")
  defp scope_files_by_type(query, :video), do: where(query, [f], f.file_type == "video")
  defp scope_files_by_type(query, :audio), do: where(query, [f], f.file_type == "audio")
  defp scope_files_by_type(query, _), do: query

  defp scope_files_by_search(query, ""), do: query

  defp scope_files_by_search(query, search) when is_binary(search) do
    where(query, [f], ilike(f.original_file_name, ^"%#{search}%"))
  end

  defp scope_files_by_search(query, _), do: query

  defp generate_urls_from_instances(instances, file_uuid, private?) do
    Enum.reduce(instances, %{}, fn instance, acc ->
      url =
        URLSigner.signed_url(file_uuid, instance.variant_name,
          version: instance,
          private: private?
        )

      Map.put(acc, instance.variant_name, url)
    end)
  end

  defp get_dimension_from_instances(instances, field) do
    case Enum.find(instances, &(&1.variant_name == "original")) do
      nil -> nil
      instance -> Map.get(instance, field)
    end
  end

  defp parse_filter(nil), do: :all
  defp parse_filter("image"), do: :image
  defp parse_filter("video"), do: :video
  defp parse_filter("audio"), do: :audio
  defp parse_filter("all"), do: :all
  defp parse_filter(_), do: :all

  # Callers pass :single / :multiple; tolerate the string forms and default
  # anything else to :single so downstream `case` clauses stay total.
  defp normalize_mode(:multiple), do: :multiple
  defp normalize_mode("multiple"), do: :multiple
  defp normalize_mode(_), do: :single

  # Seeded selections keep their order but drop duplicates; a :single picker
  # keeps only the first uuid — otherwise a multi-uuid seed lets Confirm
  # return several files from a single-select modal. A :multiple picker with
  # a max_select cap clamps the seed the same way.
  defp normalize_selection(uuids, :single, _max), do: uuids |> Enum.uniq() |> Enum.take(1)

  defp normalize_selection(uuids, _mode, max) when is_integer(max) and max > 0,
    do: uuids |> Enum.uniq() |> Enum.take(max)

  defp normalize_selection(uuids, _mode, _max), do: Enum.uniq(uuids)

  defp selection_at_cap?(selected, max) when is_integer(max) and max > 0,
    do: length(selected) >= max

  defp selection_at_cap?(_selected, _max), do: false

  defp format_file_size(bytes), do: Format.bytes(bytes, decimals: 2, unknown: "0 B")

  defp pagination_range(current_page, total_pages) do
    cond do
      total_pages <= 7 ->
        Enum.to_list(1..total_pages)

      current_page <= 4 ->
        [1, 2, 3, 4, 5, :ellipsis, total_pages]

      current_page >= total_pages - 3 ->
        [1, :ellipsis | Enum.to_list((total_pages - 4)..total_pages)]

      true ->
        [1, :ellipsis, current_page - 1, current_page, current_page + 1, :ellipsis, total_pages]
    end
  end
end
