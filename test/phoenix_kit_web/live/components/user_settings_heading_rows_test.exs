defmodule PhoenixKitWeb.Live.Components.UserSettingsHeadingRowsTest do
  @moduledoc """
  The email, password, notifications and integrations sections put a button beside their
  heading. The button never breaks its label, and some languages need more than a phone's
  width for the two together, so the row has to wrap or the whole page scrolls sideways.
  """
  use PhoenixKitWeb.ConnCase, async: true

  alias PhoenixKit.Users.Auth
  alias PhoenixKitWeb.Live.Components.UserSettings

  @sections [:email, :password, :notifications, :integrations]

  test "a heading with a button beside it wraps" do
    {:ok, user} =
      Auth.register_user(%{
        "email" => "heading-rows-#{System.unique_integer([:positive])}@example.com",
        "password" => "ValidPassword123!"
      })

    classes =
      UserSettings
      |> render_component(id: "user-settings", user: user, sections: @sections)
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("div.flex.justify-between:has(> h2 + .btn)")
      |> LazyHTML.attribute("class")

    assert length(classes) == length(@sections),
           "expected one heading row for each section, got: #{inspect(classes)}"

    assert Enum.reject(classes, &("flex-wrap" in String.split(&1))) == []
  end
end
