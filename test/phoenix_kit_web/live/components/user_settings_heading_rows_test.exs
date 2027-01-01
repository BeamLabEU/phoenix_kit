defmodule PhoenixKitWeb.Live.Components.UserSettingsHeadingRowsTest do
  @moduledoc """
  The email, password and notifications sections put a button beside their heading. The
  button never breaks its label, and some languages need more than a phone's width for the
  two together, so the row has to wrap or the whole page scrolls sideways.
  """
  use PhoenixKitWeb.ConnCase, async: true

  alias PhoenixKit.Users.Auth
  alias PhoenixKitWeb.Live.Components.UserSettings

  @toggles ~w(toggle_email_form toggle_password_form toggle_notification_prefs)

  test "a heading with a button beside it wraps" do
    {:ok, user} =
      Auth.register_user(%{
        "email" => "heading-rows-#{System.unique_integer([:positive])}@example.com",
        "password" => "ValidPassword123!"
      })

    document =
      UserSettings
      |> render_component(
        id: "user-settings",
        user: user,
        sections: [:email, :password, :notifications]
      )
      |> LazyHTML.from_fragment()

    for event <- @toggles do
      row = LazyHTML.query(document, ~s{div.flex:has(> h2 + button[phx-click="#{event}"])})

      assert [class] = LazyHTML.attribute(row, "class"), "no heading row with #{event}"
      assert "flex-wrap" in String.split(class), "the row with #{event} does not wrap"
    end
  end
end
