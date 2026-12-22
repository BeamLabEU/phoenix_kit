defmodule PhoenixKitWeb.Live.Components.MediaSelectorIdEntryTest do
  @moduledoc """
  "Enter a media ID…" in the media selector's ⋮ menu: a pasted uuid picks
  its file as a click on its tile would, and only a file the grid could list
  is taken — whatever is outside the picker's reach reads as unknown.
  """

  use PhoenixKitWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias PhoenixKit.Modules.Storage
  alias PhoenixKit.Modules.Storage.File, as: StorageFile
  alias PhoenixKitWeb.Live.Components.MediaSelectorModal

  defmodule Host do
    @moduledoc false
    use Phoenix.LiveView

    def mount(_params, session, socket) do
      {:ok,
       assign(socket,
         test_pid: session["test_pid"],
         scope: session["scope"],
         mode: String.to_existing_atom(session["mode"] || "single"),
         lock: session["lock"] || false,
         allow: Map.get(session, "allow", true),
         max: session["max"]
       )}
    end

    def render(assigns) do
      ~H"""
      <.live_component
        module={MediaSelectorModal}
        id="picker"
        show={true}
        mode={@mode}
        selected_uuids={[]}
        scope_folder_id={@scope}
        file_type_filter={:image}
        lock_file_type={@lock}
        allow_id_entry={@allow}
        max_select={@max}
        phoenix_kit_current_user={nil}
      />
      """
    end

    def handle_info({:media_selected, uuids}, socket) do
      send(socket.assigns.test_pid, {:picked, uuids})
      {:noreply, socket}
    end

    def handle_info({:media_selector_closed}, socket) do
      send(socket.assigns.test_pid, :closed)
      {:noreply, socket}
    end

    def handle_info(_message, socket), do: {:noreply, socket}
  end

  defmodule SelectTarget do
    @moduledoc false
    use Phoenix.LiveComponent

    def update(assigns, socket) do
      if assigns[:file_uuid] do
        send(socket.assigns.test_pid, {:on_select, assigns[:action], assigns[:file_uuid]})
      end

      {:ok, assign(socket, assigns)}
    end

    def render(assigns) do
      ~H"""
      <div id="select-target"></div>
      """
    end
  end

  defmodule WrapperHost do
    @moduledoc false
    use Phoenix.LiveView

    alias PhoenixKitWeb.Live.Components.UserMediaSelectorModal

    def mount(_params, session, socket) do
      {:ok, assign(socket, test_pid: session["test_pid"], scope: session["scope"])}
    end

    def render(assigns) do
      ~H"""
      <.live_component module={SelectTarget} id="target" test_pid={@test_pid} />
      <.live_component
        module={UserMediaSelectorModal}
        id="picker"
        show={true}
        mode={:single}
        selected_uuids={[]}
        scope_folder_id={@scope}
        file_type_filter={:image}
        on_select={{SelectTarget, "target", :set_avatar}}
        phoenix_kit_current_user={nil}
      />
      """
    end

    def handle_info({:media_selected, _uuids}, socket) do
      send(socket.assigns.test_pid, :stray_default_delivery)
      {:noreply, socket}
    end

    def handle_info(_message, socket), do: {:noreply, socket}
  end

  @form "#picker-id-entry-form"
  @no_file "No file with that ID"

  defp file!(folder, attrs \\ %{}) do
    n = System.unique_integer([:positive])

    Repo.insert!(
      struct(
        %StorageFile{
          original_file_name: "f#{n}.png",
          file_name: "f#{n}.png",
          mime_type: "image/png",
          file_type: "image",
          ext: "png",
          file_checksum: "ide-#{n}",
          user_file_checksum: "ide-u-#{n}",
          size: 1,
          status: "active",
          folder_uuid: folder && folder.uuid,
          user_uuid: Process.get(:owner_uuid)
        },
        attrs
      )
    )
  end

  defp pdf!(folder) do
    file!(folder, %{
      original_file_name: "doc.pdf",
      file_name: "doc.pdf",
      mime_type: "application/pdf",
      file_type: "document",
      ext: "pdf"
    })
  end

  defp open(conn, scope, opts \\ []) do
    live_isolated(conn, Host,
      session: %{
        "test_pid" => self(),
        "scope" => scope && scope.uuid,
        "mode" => to_string(Keyword.get(opts, :mode, :single)),
        "lock" => Keyword.get(opts, :lock, false),
        "allow" => Keyword.get(opts, :allow, true),
        "max" => Keyword.get(opts, :max)
      }
    )
  end

  # The ⋮ menu's entry, then the form.
  defp reveal(view) do
    view |> element(~s(button[phx-click="open_id_entry"])) |> render_click()
    assert has_element?(view, @form)
    view
  end

  defp enter(view, value),
    do: view |> form(@form, media_id: %{id: value}) |> render_submit()

  defp error_text(view) do
    if has_element?(view, "#picker-id-entry-error"),
      do:
        view
        |> element("#picker-id-entry-error")
        |> render()
        |> Floki.parse_fragment!()
        |> Floki.text()
        |> String.trim()
  end

  defp selected_badge(view), do: view |> element("header .badge-primary") |> render()

  setup do
    {user, _token} = create_admin_user()
    Process.put(:owner_uuid, user.uuid)
    {:ok, scope} = Storage.create_folder(%{name: "Scope #{System.unique_integer([:positive])}"})
    {:ok, other} = Storage.create_folder(%{name: "Other #{System.unique_integer([:positive])}"})
    %{scope: scope, other: other}
  end

  test "the form stays hidden until the ⋮ entry is chosen", %{conn: conn, scope: scope} do
    {:ok, view, _html} = open(conn, scope)

    assert has_element?(view, "#picker-more-menu")
    refute has_element?(view, @form)
    reveal(view)
  end

  test "a valid id in single mode picks the file and confirms, as a double-click does",
       %{conn: conn, scope: scope} do
    inside = file!(scope)
    {:ok, view, _html} = open(conn, scope)

    view |> reveal() |> enter("  #{String.upcase(inside.uuid)}\n")

    assert_receive {:picked, [picked]}
    assert picked == inside.uuid
  end

  test "a picked id reaches the wrapper's on_select instead of the default message",
       %{conn: conn, scope: scope} do
    inside = file!(scope)

    {:ok, view, _html} =
      live_isolated(conn, WrapperHost, session: %{"test_pid" => self(), "scope" => scope.uuid})

    view |> reveal() |> enter(inside.uuid)

    assert_receive {:on_select, :set_avatar, picked}
    assert picked == inside.uuid
    refute_receive :stray_default_delivery, 100
  end

  test "a valid id in multiple mode joins the selection without confirming",
       %{conn: conn, scope: scope} do
    first = file!(scope)
    second = file!(scope)
    {:ok, view, _html} = open(conn, scope, mode: :multiple)

    view |> element(~s(div[phx-value-file-uuid="#{first.uuid}"])) |> render_click()
    view |> reveal() |> enter(second.uuid)

    refute_receive {:picked, _}, 100
    refute has_element?(view, @form)
    assert selected_badge(view) =~ "2 selected"

    view |> element(~s(button[phx-click="confirm_selection"])) |> render_click()
    assert_receive {:picked, [a, b]}
    assert [a, b] == [first.uuid, second.uuid]
  end

  test "an id already selected in multiple mode stays selected once",
       %{conn: conn, scope: scope} do
    first = file!(scope)
    {:ok, view, _html} = open(conn, scope, mode: :multiple)

    view |> element(~s(div[phx-value-file-uuid="#{first.uuid}"])) |> render_click()
    view |> reveal() |> enter(first.uuid)

    assert selected_badge(view) =~ "1 selected"
  end

  test "multiple mode at its cap refuses the id and says so", %{conn: conn, scope: scope} do
    first = file!(scope)
    second = file!(scope)
    {:ok, view, _html} = open(conn, scope, mode: :multiple, max: 1)

    view |> element(~s(div[phx-value-file-uuid="#{first.uuid}"])) |> render_click()
    view |> reveal() |> enter(second.uuid)

    assert error_text(view) == "Maximum 1 files"
    assert selected_badge(view) =~ "1 of 1 selected"
  end

  test "an empty field and a malformed id are refused with their own message",
       %{conn: conn, scope: scope} do
    {:ok, view, _html} = open(conn, scope)
    reveal(view)

    enter(view, "   ")
    assert error_text(view) == "Enter a media ID."

    for bad <- ["not-a-uuid", "12345", "0190f1b2c3d4e5f60718293a4b5c6d7e"] do
      enter(view, bad)
      assert error_text(view) == "That is not a valid media ID."
    end

    refute_receive {:picked, _}, 100
    # The typed value stays in the field to be corrected.
    assert view |> element("#picker-id-entry-input") |> render() =~
             "0190f1b2c3d4e5f60718293a4b5c6d7e"
  end

  test "an unknown id reads as no file", %{conn: conn, scope: scope} do
    {:ok, view, _html} = open(conn, scope)

    view |> reveal() |> enter(Ecto.UUID.generate())

    assert error_text(view) == @no_file
    refute_receive {:picked, _}, 100
  end

  test "a file outside the picker's scope reads exactly like an unknown id",
       %{conn: conn, scope: scope, other: other} do
    outside = file!(other)
    trashed = file!(scope, %{status: "trashed"})
    system = file!(scope, %{system_managed: true})
    {:ok, view, _html} = open(conn, scope)
    reveal(view)

    for hidden <- [outside, trashed, system] do
      enter(view, hidden.uuid)
      assert error_text(view) == @no_file
    end

    refute_receive {:picked, _}, 100
  end

  test "a locked image picker refuses a PDF with a clear message",
       %{conn: conn, scope: scope, other: other} do
    pdf = pdf!(scope)
    pdf_elsewhere = pdf!(other)
    {:ok, view, _html} = open(conn, scope, lock: true)
    reveal(view)

    enter(view, pdf.uuid)
    assert error_text(view) == "That file is not an image."

    # Out of scope as well: no hint that it exists.
    enter(view, pdf_elsewhere.uuid)
    assert error_text(view) == @no_file

    refute_receive {:picked, _}, 100
  end

  test "an unlocked filter is only a starting point: any type in scope is taken",
       %{conn: conn, scope: scope} do
    pdf = pdf!(scope)
    {:ok, view, _html} = open(conn, scope)

    view |> reveal() |> enter(pdf.uuid)

    assert_receive {:picked, [picked]}
    assert picked == pdf.uuid
  end

  test "Cancel and Esc close the form without closing the picker",
       %{conn: conn, scope: scope} do
    {:ok, view, _html} = open(conn, scope)

    reveal(view)
    enter(view, "nope")
    view |> element("#picker-id-entry-cancel") |> render_click()
    refute has_element?(view, @form)

    # Reopened, it starts clean.
    reveal(view)
    assert error_text(view) == nil

    view |> element("#picker-id-entry-input") |> render_keydown(%{"key" => "Escape"})
    refute has_element?(view, @form)

    refute_receive :closed, 100
    refute_receive {:picked, _}, 50
    assert has_element?(view, ~s(button[phx-click="confirm_selection"]))
  end

  test "Esc and Cancel give focus back to the ⋮ that opened the form",
       %{conn: conn, scope: scope} do
    {:ok, view, _html} = open(conn, scope)
    reveal(view)

    trigger = "#picker-more-menu [data-row-menu-trigger]"
    assert has_element?(view, trigger)

    html = render(view)

    for selector <- ["#picker-id-entry-input", "#picker-id-entry-cancel"] do
      [js] =
        html
        |> LazyHTML.from_document()
        |> LazyHTML.query(selector)
        |> LazyHTML.attribute(if(selector =~ "input", do: "phx-keydown", else: "phx-click"))

      commands = Jason.decode!(js)
      assert ["push", %{"event" => "close_id_entry"}] = Enum.at(commands, 0)
      assert ["focus", %{"to" => ^trigger}] = Enum.at(commands, 1)
    end
  end

  test "allow_id_entry={false} hides the option and refuses its events",
       %{conn: conn, scope: scope} do
    inside = file!(scope)
    {:ok, view, _html} = open(conn, scope, allow: false)

    refute has_element?(view, ~s(button[phx-click="open_id_entry"]))

    target = with_target(view, "#media-selector-modal-backdrop-picker")
    render_hook(target, "open_id_entry", %{})
    refute has_element?(view, @form)

    render_hook(target, "submit_id_entry", %{"media_id" => %{"id" => inside.uuid}})
    refute_receive {:picked, _}, 100
  end

  test "a forged submit whose media_id is not a map is refused, not a crash",
       %{conn: conn, scope: scope} do
    {:ok, view, _html} = open(conn, scope)
    reveal(view)

    target = with_target(view, "#media-selector-modal-backdrop-picker")

    for media_id <- ["x", ["a"], 5, nil] do
      render_hook(target, "submit_id_entry", %{"media_id" => media_id})
      assert Process.alive?(view.pid)
      assert error_text(view) =~ "Enter a media ID."
    end

    refute_receive {:picked, _}, 100
  end
end
