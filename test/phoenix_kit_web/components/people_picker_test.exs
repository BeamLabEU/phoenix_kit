defmodule PhoenixKitWeb.Components.PeoplePickerTest do
  @moduledoc """
  Core's people picker, in a host LiveView: picks reach the parent as the
  whole new list, a forged key picks nothing, a source can ask before a
  pick, `max: 1` replaces, and adding from a browsed or searched list
  leaves that list where it was (the boss, 2026-11-18: adding a person
  threw the list back to the top).
  """
  use PhoenixKitWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias PhoenixKit.Users.Auth
  alias PhoenixKitWeb.Components.PeoplePicker
  alias PhoenixKitWeb.Components.PeoplePicker.UserSource

  defmodule FakeSource do
    @moduledoc false
    @behaviour PhoenixKitWeb.Components.PeoplePicker.Source

    @people for n <- 1..12,
                do: %{kind: "person", uuid: "p#{n}", label: "Person #{n}", sublabel: "p#{n}@x"}
    # The team's members, drawn as a stack: four, of which the row shows three.
    @faces for n <- 1..4,
               do: %{uuid: "f#{n}", first_name: "Face", last_name: "No#{n}", custom_fields: %{}}
    @teams [
      %{kind: "team", uuid: "t1", label: "Kitchen", icon: "hero-user-group", faces: @faces}
    ]

    # p1 also sits under the team as a member row, with its own id.
    @team_members [
      %{
        kind: "person",
        uuid: "p1",
        label: "Person 1",
        sublabel: "p1@x",
        member?: true,
        id: "team-t1-person-p1"
      }
    ]

    @impl true
    def groups(_ctx), do: [%{key: "team", label: "Teams"}, %{key: "person", label: "People"}]

    @impl true
    def page({:group, "person"}, cursor, limit, _ctx), do: slice(@people, cursor, limit)

    def page({:group, "team"}, cursor, limit, _ctx),
      do: slice(@teams ++ @team_members, cursor, limit)

    # One person under two teams: two rows of one key, each with its own id.
    def page({:search, "Twice"}, _cursor, _limit, _ctx),
      do:
        {[
           %{kind: "person", uuid: "p5", label: "Twice in Kitchen", id: "team-t1-person-p5"},
           %{kind: "person", uuid: "p5", label: "Twice in Garden", id: "team-t2-person-p5"}
         ], nil}

    # One person with an email and no picture of their own: the Gravatar
    # gate's subject (a Gravatar URL carries a hash of the email).
    def page({:search, "Mail"}, _cursor, _limit, _ctx),
      do:
        {[
           %{
             kind: "person",
             uuid: "mail1",
             label: "Mail Person",
             user: %{
               uuid: "mail1",
               email: "mail@example.com",
               first_name: "Mail",
               last_name: "Person"
             }
           }
         ], nil}

    def page({:search, text}, cursor, limit, _ctx),
      do: slice(Enum.filter(@people ++ @teams, &String.contains?(&1.label, text)), cursor, limit)

    @impl true
    def describe({"person", "ghost"}, _ctx), do: nil

    def describe({kind, uuid}, _ctx),
      do: Enum.find(@people ++ @teams, &(&1.kind == kind and &1.uuid == uuid))

    # p12 has no staff record yet: asks first, then picks p11 as "the record made".
    @impl true
    def pick({"person", "p12"}, _ctx),
      do: {:confirm, %{title: "Create a record?", text: "Person 12 has none.", confirm: "Create"}}

    def pick({"person", "p10"}, _ctx), do: {:error, "Their record is in the trash."}
    def pick(key, _ctx), do: {:ok, key}

    @impl true
    def confirm({"person", "p12"}, _ctx), do: {:ok, {"person", "p11"}}

    @impl true
    def me(_ctx), do: {"person", "p1"}

    defp slice(rows, cursor, limit) do
      offset = cursor || 0
      page = rows |> Enum.drop(offset) |> Enum.take(limit)
      {page, if(offset + limit < length(rows), do: offset + limit)}
    end
  end

  defmodule Host do
    @moduledoc false
    use Phoenix.LiveView

    def mount(_params, session, socket) do
      {:ok,
       Phoenix.Component.assign(socket,
         keys: session["keys"] || [],
         can_edit: Map.get(session, "can_edit", true),
         can_remove: session["can_remove"] || false,
         max: session["max"],
         stacked: session["stacked"] || false,
         scope:
           if(session["scope_users"],
             do: struct(PhoenixKit.Users.Auth.Scope, cached_permissions: MapSet.new(["users"]))
           ),
         changes: 0,
         tags: %{{"person", "p1"} => ["You", %{label: "Project owner", tone: :info}]}
       )}
    end

    def render(assigns) do
      ~H"""
      <div id="parent-keys">{Enum.map_join(@keys, ",", fn {k, u} -> "#{k}:#{u}" end)}</div>
      <div id="parent-changes">{@changes}</div>
      <form id="parent-form" phx-change="parent_changed">
        <.live_component
          module={PhoenixKitWeb.Components.PeoplePicker}
          id="pp"
          selected={@keys}
          source={PhoenixKitWeb.Components.PeoplePickerTest.FakeSource}
          name="thing[people][]"
          max={@max}
          can_edit={@can_edit}
          can_remove={@can_remove}
          tags={@tags}
          stacked={@stacked}
          scope={@scope}
          viewer_uuid="viewer"
        />
      </form>
      """
    end

    def handle_event("parent_changed", _params, socket),
      do: {:noreply, Phoenix.Component.update(socket, :changes, &(&1 + 1))}

    def handle_info({PhoenixKitWeb.Components.PeoplePicker, "pp", {:changed, keys}}, socket),
      do: {:noreply, Phoenix.Component.assign(socket, :keys, keys)}
  end

  defp open(conn, session \\ %{}), do: live_isolated(conn, Host, session: session)

  defp keys(view),
    do: view |> element("#parent-keys") |> render() |> Floki.parse_fragment!() |> Floki.text()

  defp focus(view), do: view |> element("#pp-q") |> render_focus()

  test "opening shows each group's first rows; a press adds, and the parent gets the list", %{
    conn: conn
  } do
    {:ok, view, _html} = open(conn)
    focus(view)

    assert has_element?(view, "#pp-group-team", "Kitchen")
    assert has_element?(view, "#pp-group-person", "Person 1")
    refute has_element?(view, "#pp-group-person", "Person 6")
    assert has_element?(view, "#pp-group-person-more")

    view |> element(~s([data-pick="person:p2"])) |> render_click()
    view |> element(~s([data-pick="team:t1"])) |> render_click()

    assert keys(view) == "person:p2,team:t1"
    assert has_element?(view, "#pp-chip-person-p2", "Person 2")
    assert has_element?(view, ~s(input[type="hidden"][name="thing[people][]"][value="team:t1"]))
  end

  test "a team row shows three of its members' faces, and no +N", %{conn: conn} do
    {:ok, view, _html} = open(conn)
    focus(view)

    html = view |> element(~s([data-pick="team:t1"])) |> render()
    assert html =~ "pk-avatar-group"
    assert length(Regex.scan(~r/>FN</, html)) == 3
    refute html =~ "+1"
    refute html =~ ~s(title="Face)
  end

  test "with can_remove, a chip can be taken off but nobody added", %{conn: conn} do
    {:ok, view, _html} =
      open(conn, %{
        "keys" => [{"person", "p2"}, {"person", "p3"}],
        "can_edit" => false,
        "can_remove" => true
      })

    refute has_element?(view, "#pp-q")
    view |> element("#pp-remove-person-p2") |> render_click()
    assert keys(view) == "person:p3"

    # A crafted add is refused all the same.
    view |> with_target("#pp") |> render_click("toggle", %{"kind" => "person", "uuid" => "p4"})
    assert keys(view) == "person:p3"
  end

  # Max, 2026-11-27: a dialog's recipients sat two to a row, each as wide
  # as its text; `stacked` gives one full-width card per person.
  test "stacked: one full-width card per row", %{conn: conn} do
    {:ok, view, _html} = open(conn, %{"keys" => [{"person", "p1"}, {"person", "p2"}]})
    assert has_element?(view, "#pp-chips.flex-wrap")
    refute has_element?(view, "#pp-chip-person-p1.w-full")

    {:ok, view, _html} =
      open(conn, %{"keys" => [{"person", "p1"}, {"person", "p2"}], "stacked" => true})

    assert has_element?(view, "#pp-chips.flex-col")
    assert has_element?(view, "#pp-chip-person-p1.w-full")
    assert has_element?(view, "#pp-chip-person-p2.w-full")
  end

  test "without can_edit or can_remove, a chip has no ×", %{conn: conn} do
    {:ok, view, _html} = open(conn, %{"keys" => [{"person", "p2"}], "can_edit" => false})

    refute has_element?(view, "#pp-remove-person-p2")
  end

  test "selecting or clearing either search row updates both teams", %{conn: conn} do
    {:ok, view, _html} = open(conn)
    focus(view)
    view |> element("#pp-q") |> render_keyup(%{"value" => "Twice"})

    kitchen = "Twice in Kitchen"
    garden = "Twice in Garden"

    view |> element("#pp-options button", kitchen) |> render_click()
    assert keys(view) == "person:p5"
    assert has_element?(view, "#pp-options [aria-selected=true]", kitchen)
    assert has_element?(view, "#pp-options [aria-selected=true]", garden)

    view |> element("#pp-options button", garden) |> render_click()
    assert keys(view) == ""
    assert has_element?(view, "#pp-options [aria-selected=false]", kitchen)
    assert has_element?(view, "#pp-options [aria-selected=false]", garden)
  end

  test "a row with its own id keeps it in the home list too", %{conn: conn} do
    {:ok, view, _html} = open(conn)
    focus(view)

    # p1 is under the team as a member row with its own id and in People:
    # two <li>s, two ids.
    member_id = Base.url_encode64("team-t1-person-p1", padding: false)

    assert has_element?(view, "#pp-group-team li#pp-home-row-#{member_id}", "Person 1")
    assert has_element?(view, "#pp-group-person li#pp-home-person-p1", "Person 1")
  end

  test "× and a second press take a pick off", %{conn: conn} do
    {:ok, view, _html} = open(conn)
    focus(view)
    view |> element(~s([data-pick="person:p2"])) |> render_click()
    view |> element(~s([data-pick="person:p3"])) |> render_click()

    view |> element("#pp-remove-person-p2") |> render_click()
    assert keys(view) == "person:p3"

    view |> element(~s([data-pick="person:p3"])) |> render_click()
    assert keys(view) == ""
  end

  test "adding from a browsed list keeps that list where it was", %{conn: conn} do
    {:ok, view, _html} = open(conn)
    focus(view)
    view |> element("#pp-group-person-more") |> render_click()

    # The second page is loaded (scrolled down), then a person on it is added.
    view |> with_target("#pp") |> render_hook("more", %{})
    assert has_element?(view, ~s(#pp-options [data-pick="person:p12"]))

    view |> element(~s(#pp-options [data-pick="person:p9"])) |> render_click()

    # Still the browsed list, both pages, the pick ticked in place.
    assert has_element?(view, "#pp-back")
    assert has_element?(view, ~s(#pp-options [data-pick="person:p1"]))
    assert has_element?(view, ~s(#pp-options [data-pick="person:p12"]))
    assert has_element?(view, ~s(#pp-options [data-pick="person:p9"][aria-selected="true"]))
  end

  test "typing searches, and never reaches the surrounding form", %{conn: conn} do
    {:ok, view, html} = open(conn)
    assert html =~ ~s(form="pp-no-form")

    view |> element("#pp-q") |> render_keyup(%{"value" => "Kitch"})
    assert has_element?(view, ~s(#pp-options [data-pick="team:t1"]))
    refute has_element?(view, ~s(#pp-options [data-pick="person:p1"]))
    assert view |> element("#parent-changes") |> render() =~ ">0<"
  end

  test "faces show no Gravatar to a viewer without the users permission", %{conn: conn} do
    {:ok, view, _html} = open(conn)
    view |> element("#pp-q") |> render_keyup(%{"value" => "Mail"})

    assert has_element?(view, ~s(#pp-options [data-pick="person:mail1"]))
    refute render(view) =~ "gravatar.com"
  end

  test "faces show Gravatar to a viewer holding the users permission", %{conn: conn} do
    {:ok, view, _html} = open(conn, %{"scope_users" => "true"})
    view |> element("#pp-q") |> render_keyup(%{"value" => "Mail"})

    assert has_element?(view, ~s(#pp-options [data-pick="person:mail1"]))
    assert render(view) =~ "gravatar.com/avatar/"
  end

  test "a key the source cannot describe picks nothing", %{conn: conn} do
    {:ok, view, _html} = open(conn)
    view |> with_target("#pp") |> render_click("toggle", %{"kind" => "person", "uuid" => "ghost"})
    assert keys(view) == ""
  end

  test "a source can ask first, and refuse with a line", %{conn: conn} do
    {:ok, view, _html} = open(conn)
    view |> element("#pp-q") |> render_keyup(%{"value" => "Person 12"})
    view |> element(~s([data-pick="person:p12"])) |> render_click()

    assert has_element?(view, "#pp-confirm", "Person 12 has none.")
    assert keys(view) == ""

    view |> element("#pp-confirm-yes") |> render_click()
    assert keys(view) == "person:p11"
    refute has_element?(view, "#pp-confirm")

    view |> element("#pp-q") |> render_keyup(%{"value" => "Person 10"})
    view |> element(~s([data-pick="person:p10"])) |> render_click()
    assert has_element?(view, "#pp-notice", "Their record is in the trash.")
    assert keys(view) == "person:p11"
  end

  test "max 1 replaces the pick", %{conn: conn} do
    {:ok, view, _html} = open(conn, %{"max" => 1})
    focus(view)
    view |> element(~s([data-pick="person:p2"])) |> render_click()
    view |> element(~s([data-pick="person:p3"])) |> render_click()
    assert keys(view) == "person:p3"
  end

  test "Add me picks the viewer, and a chip carries its tags", %{conn: conn} do
    {:ok, view, _html} = open(conn)
    view |> element("#pp-me") |> render_click()

    assert keys(view) == "person:p1"
    assert has_element?(view, "#pp-chip-person-p1 [data-tags]", "You")
    assert has_element?(view, "#pp-chip-person-p1 [data-tags] .badge-info", "Project owner")
    refute has_element?(view, "#pp-me")
  end

  describe "UserSource" do
    setup do
      {user, _} = create_admin_user()

      {:ok, user} =
        Auth.update_user_profile(user, %{"first_name" => "Zelda", "last_name" => "Quill"})

      %{user: user}
    end

    test "finds an account by name, labelled with its display name", %{user: user} do
      {rows, _next} = UserSource.page({:search, "Zelda Q"}, nil, 10, %{viewer_uuid: nil})
      assert [%{kind: "user", label: "Zelda Quill", user: %{uuid: uuid}}] = rows
      assert uuid == user.uuid
    end

    test "remembers a viewer's picks for Recent", %{user: user} do
      ctx = %{viewer_uuid: user.uuid}
      :ok = UserSource.remember({"user", user.uuid}, ctx)
      assert [%{uuid: uuid}] = UserSource.recent(5, ctx)
      assert uuid == user.uuid
    end

    test "describes only active accounts", %{user: user} do
      assert %{label: "Zelda Quill"} = UserSource.describe({"user", user.uuid}, %{})
      assert UserSource.describe({"user", "not-a-uuid"}, %{}) == nil
      assert UserSource.describe({"team", user.uuid}, %{}) == nil
    end
  end

  test "is exported for modules" do
    # Loaded first: `function_exported?/3` is false for a module not loaded
    # yet, which made this depend on which test ran before it.
    assert Code.ensure_loaded?(PeoplePicker)
    assert function_exported?(PeoplePicker, :render, 1)
  end
end
