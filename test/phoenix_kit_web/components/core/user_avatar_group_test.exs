defmodule PhoenixKitWeb.Components.Core.UserAvatarGroupTest do
  @moduledoc """
  `<.user_avatar_group>`: several people as an overlapping stack of faces
  with "+N" for the rest. Spans only; users and `%{user:, name:, uuid:}`
  entries mixed; a person without an account shows their initials on a
  neutral circle; the names ride in a native title; `drawer` opens every
  person's card through `data-people`.
  """

  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias PhoenixKit.Users.Auth.Scope
  alias PhoenixKit.Users.Auth.User
  alias PhoenixKitWeb.Components.Core.UserInfo

  defp user(n, fields \\ %{}) do
    struct(
      User,
      Map.merge(
        %{
          uuid: "0198e004-2265-7000-8000-00000000000#{n}",
          first_name: "Person",
          last_name: "No#{n}",
          email: "p#{n}@example.com",
          custom_fields: %{}
        },
        fields
      )
    )
  end

  defp render_group(assigns), do: render_component(&UserInfo.user_avatar_group/1, assigns)

  defp faces(html), do: html |> Floki.parse_fragment!() |> Floki.find(".pk-avatar-group > span")

  test "one person: one face, spans only, their initials and name" do
    html = render_group(people: [user(1)])

    assert html =~ "pk-avatar-group"
    assert html =~ ">PN<"
    assert html =~ ~s(title="Person No1")
    assert html =~ ~s(aria-label="Person No1")
    assert html =~ "ring-2 ring-base-100"
    refute html =~ "<div"
    refute html =~ "+"
    assert length(faces(html)) == 1
  end

  test "several people overlap, every face ringed, no +N within max" do
    html = render_group(people: [user(1), user(2), user(3)])

    assert html =~ "-space-x-1.5"
    assert length(faces(html)) == 3
    assert length(Regex.scan(~r/ring-2 ring-base-100/, html)) == 3
    assert html =~ ~s(title="Person No1, Person No2, Person No3")
    refute html =~ "+"
  end

  test "more than max: the first max faces and a computed +N" do
    html = render_group(people: Enum.map(1..6, &user/1), max: 4)

    assert length(faces(html)) == 5
    assert html =~ ">+2<"
    assert html =~ ~s(title="Person No1, Person No2, Person No3, Person No4 and 2 others")
  end

  test "an explicit extra is the hidden count of a list the caller trimmed" do
    html = render_group(people: [user(1), user(2)], extra: 7)

    assert length(faces(html)) == 3
    assert html =~ ">+7<"
    assert html =~ "Person No1, Person No2 and 7 others"
  end

  test "the guide's trimmed example: trim to max, extra is the whole +N" do
    html = render_group(people: Enum.take(Enum.map(1..9, &user/1), 4), extra: 9 - 4)

    assert length(faces(html)) == 5
    assert html =~ ">+5<"

    # Showing five means raising max with the trim; nobody is dropped.
    html = render_group(people: Enum.map(1..5, &user/1), max: 5, extra: 9 - 5)
    assert length(faces(html)) == 6
    assert html =~ "Person No5 and 4 others"
    assert html =~ ">+4<"
  end

  test "the others count is plural-aware" do
    html = render_group(people: [user(1), user(2)], max: 1)

    assert html =~ ~s(aria-label="Person No1 and 1 other")
    assert html =~ ">+1<"
  end

  test "the others count follows the locale's plural forms" do
    previous = Gettext.get_locale(PhoenixKitWeb.Gettext)
    on_exit(fn -> Gettext.put_locale(PhoenixKitWeb.Gettext, previous) end)
    Gettext.put_locale(PhoenixKitWeb.Gettext, "ru")

    assert render_group(people: [user(1)], extra: 1) =~ "Person No1 и ещё 1 человек"
    assert render_group(people: [user(1)], extra: 3) =~ "Person No1 и ещё 3 человека"
    assert render_group(people: [user(1)], extra: 5) =~ "Person No1 и ещё 5 человек"

    Gettext.put_locale(PhoenixKitWeb.Gettext, "de")
    assert render_group(people: [user(1)], extra: 1) =~ "Person No1 und 1 weitere Person"
    assert render_group(people: [user(1)], extra: 2) =~ "Person No1 und 2 weitere Personen"
  end

  test "nobody named: the accessible name counts people, never empty" do
    html = render_group(people: [%{user: nil, name: nil}, %{user: nil, name: " "}])
    assert html =~ ~s(aria-label="2 people")
    assert html =~ ~s(role="img")
    refute html =~ ~s(aria-label="")

    assert render_group(people: [%{user: nil, name: nil}]) =~ ~s(aria-label="1 person")

    # Only a "+N" (max 0): still a count, not "+3".
    html = render_group(people: [%{user: nil, name: nil}], max: 0, extra: 3)
    assert html =~ ~s(aria-label="3 people")
  end

  test "unnamed faces count among the others" do
    html = render_group(people: [user(1), %{user: nil, name: nil}], extra: 2)

    assert html =~ ~s(aria-label="Person No1 and 3 others")
  end

  test "the same uuid twice: one face, counted once, as in data-people" do
    html =
      render_group(
        people: [
          user(1),
          %{user: nil, name: "Again", uuid: user(1).uuid},
          user(2),
          user(1),
          %{user: nil, name: "No id"},
          %{user: nil, name: "No id"}
        ],
        max: 3,
        drawer: true
      )

    # user1, user2, "No id", "No id": 3 faces and +1.
    assert length(faces(html)) == 4
    assert html =~ ">+1<"
    assert html =~ ~s(aria-label="Person No1, Person No2, No id and 1 other")
    refute html =~ "Again"
    assert html =~ ~s(data-people="#{user(1).uuid},#{user(2).uuid}")
  end

  test "extra 0 never shows a +N, even past max" do
    html = render_group(people: Enum.map(1..5, &user/1), max: 3, extra: 0)

    assert length(faces(html)) == 3
    refute html =~ "+"
  end

  test "a person without an account: initials of the name on a neutral circle" do
    html = render_group(people: [%{user: nil, name: "Mari Maasikas", uuid: nil}])

    assert html =~ ">MM<"
    assert html =~ "bg-base-300"
    refute html =~ "bg-gradient-to-br"
    refute html =~ "<img"
    assert html =~ ~s(title="Mari Maasikas")
  end

  test "entries and users mix; an entry's name wins over the display name" do
    html =
      render_group(
        people: [%{user: user(1), name: "Boss", uuid: nil}, user(2), %{user: nil, name: nil}]
      )

    assert html =~ ">B<"
    assert html =~ ">PN<"
    assert html =~ ">?<"
    # The unnamed face counts as one of the others.
    assert html =~ ~s(title="Boss, Person No2 and 1 other")
  end

  test "tooltip false leaves no title, the accessible name stays" do
    html = render_group(people: [user(1)], tooltip: false)

    refute html =~ "title="
    assert html =~ ~s(aria-label="Person No1")
  end

  test "drawer: data-people with every uuid given, a keyboard button" do
    html = render_group(people: Enum.map(1..5, &user/1), max: 2, drawer: true)

    uuids = Enum.map_join(1..5, ",", &user(&1).uuid)
    assert html =~ ~s(data-people="#{uuids}")
    assert html =~ ~s(role="button")
    assert html =~ ~s(tabindex="0")
    assert html =~ "cursor-pointer"
  end

  test "without drawer no data-people; an entry's own uuid is used" do
    refute render_group(people: [user(1)]) =~ "data-people"

    html = render_group(people: [%{user: nil, name: "Gone", uuid: "gone-1"}], drawer: true)
    assert html =~ ~s(data-people="gone-1")

    # Nobody to open: no drawer, no button.
    html = render_group(people: [%{user: nil, name: "Gone"}], drawer: true)
    refute html =~ "data-people"
    refute html =~ ~s(role="button")
  end

  test "sizes" do
    assert render_group(people: [user(1)]) =~ "w-6 h-6"
    assert render_group(people: [user(1), user(2)], size: "sm") =~ "w-8 h-8"
    assert render_group(people: [user(1), user(2)], size: "sm") =~ "-space-x-2"
    assert render_group(people: [user(1)], size: "md") =~ "w-10 h-10"
  end

  test "pictures follow user_avatar; Gravatar only with the users permission" do
    oauth = user(1, %{custom_fields: %{"oauth_avatar_url" => "https://lh3.example/a.png"}})
    html = render_group(people: [oauth])
    assert html =~ ~s(src="https://lh3.example/a.png")
    assert html =~ ~s(data-pk-img-error="remove")

    refute render_group(people: [user(2)]) =~ "gravatar"
    scope = %Scope{cached_permissions: MapSet.new(["users"])}
    assert render_group(people: [user(2)], scope: scope) =~ "gravatar.com/avatar/"
    assert render_group(people: [user(2)], gravatar: true) =~ "gravatar.com/avatar/"
    refute render_group(people: [user(2)], scope: scope, gravatar: false) =~ "gravatar"
  end

  test "nobody: nothing rendered; class and rest pass through" do
    assert render_group(people: []) == ""

    html = render_group(people: [user(1)], class: "ml-2", id: "editors")
    assert html =~ "ml-2"
    assert html =~ ~s(id="editors")
  end

  test "every core locale translates the plural 'others' label, no fuzzy" do
    for locale <- ~w(de es et fr it pl ru uk zh) do
      path = "priv/gettext/#{locale}/LC_MESSAGES/default.po"
      %Expo.Messages{messages: messages} = Expo.PO.parse_file!(path)

      message =
        Enum.find(messages, fn m ->
          match?(%Expo.Message.Plural{}, m) and
            IO.iodata_to_binary(m.msgid) == "%{names} and %{count} other" and
            IO.iodata_to_binary(m.msgid_plural) == "%{names} and %{count} others"
        end)

      assert message, "#{locale}: plural entry missing"
      refute Expo.Message.has_flag?(message, "fuzzy"), "#{locale}: fuzzy"

      forms = Map.values(message.msgstr) |> Enum.map(&IO.iodata_to_binary/1)

      assert forms != [] and Enum.all?(forms, &(&1 =~ "%{names}" and &1 =~ "%{count}")),
             "#{locale}: #{inspect(forms)}"
    end
  end

  test "is exported for feature detection" do
    assert function_exported?(UserInfo, :user_avatar_group, 1)
  end

  test "user_avatar's output is unchanged" do
    html = render_component(&UserInfo.user_avatar/1, user: user(1), gravatar: false)

    assert html =~ ~s(<div class="avatar placeholder">)
    assert html =~ "w-8 h-8 text-xs"
    assert html =~ "<span>PN</span>"
    refute html =~ "pk-avatar-group"
  end
end
