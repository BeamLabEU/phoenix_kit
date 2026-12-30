defmodule PhoenixKitWeb.Live.Notifications.SettingsTypeOptionsTest do
  @moduledoc """
  The settings screens with a host's own types: a switch that is on before
  anything is stored, lines shown to some, core types the host hides.
  """
  use PhoenixKitWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias PhoenixKit.Notifications.ChannelConfig
  alias PhoenixKit.Notifications.Prefs
  alias PhoenixKit.Test.TypedModule
  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Utils.Routes

  @path "/admin/notifications/settings"

  setup do
    {user, _token} = create_admin_user()
    TypedModule.register()
    on_exit(&TypedModule.unregister/0)
    %{conn: log_in_user(build_conn(), user), user: user}
  end

  defp email_switch(key),
    do: ~s(input[type="checkbox"][name="notification_channel[email][types][#{key}]"])

  defp flip(view, key, value) do
    view
    |> element("#notification-settings-form")
    |> render_change(%{
      "_target" => ["notification_channel", "email", "types", key],
      "notification_channel" => %{"email" => %{"types" => %{key => value}}}
    })
  end

  defp email_config(user), do: ChannelConfig.for_channel(Auth.get_user(user.uuid), "email")

  test "a type on by default shows on with nothing stored, and off once switched off", ctx do
    {:ok, view, _html} = live(ctx.conn, Routes.path(@path))

    assert email_config(ctx.user) == %{}
    assert has_element?(view, email_switch("orders.confirmed") <> "[checked]")
    refute has_element?(view, email_switch("orders.late") <> "[checked]")
    refute has_element?(view, email_switch("stock") <> "[checked]")

    flip(view, "orders.confirmed", "false")
    refute has_element?(view, email_switch("orders.confirmed") <> "[checked]")
    assert email_config(ctx.user)["types"] == %{"orders.confirmed" => false}

    flip(view, "orders.confirmed", "true")
    assert has_element?(view, email_switch("orders.confirmed") <> "[checked]")
  end

  test "the host's defaults for core's types show before anything is saved", ctx do
    on_exit(fn -> Application.delete_env(:phoenix_kit, :notification_type_defaults) end)

    Application.put_env(:phoenix_kit, :notification_type_defaults, %{
      "security" => %{"inapp" => false, "email" => true}
    })

    inbox = &~s(input[type="checkbox"][name="notification_prefs[#{&1}]"][checked])
    {:ok, view, _html} = live(ctx.conn, Routes.path(@path))

    refute has_element?(view, inbox.("security"))
    assert has_element?(view, email_switch("security") <> "[checked]")
    assert has_element?(view, inbox.("account"))
    refute has_element?(view, email_switch("account") <> "[checked]")

    # Core's own security emails do not follow the switch, and the line says so.
    assert has_element?(view, "#notif-security [data-email-note]")
    refute has_element?(view, "#notif-account [data-email-note]")

    flip(view, "security", "false")
    refute has_element?(view, email_switch("security") <> "[checked]")
  end

  test "the heading has a switch only when it sends something itself", ctx do
    {:ok, view, _html} = live(ctx.conn, Routes.path(@path))
    refute has_element?(view, email_switch("orders"))

    TypedModule.types()
    |> hd()
    |> Map.put(:actions, ["order.placed"])
    |> List.wrap()
    |> TypedModule.put()

    {:ok, view, _html} = live(ctx.conn, Routes.path(@path))
    assert has_element?(view, email_switch("orders") <> "[checked]")
    assert has_element?(view, ~s(select[name="cadence[email][orders]"]))
  end

  test "saving a default-on type again does not wake a paused channel; ticking an off one does",
       ctx do
    {:ok, _} = ChannelConfig.put(ctx.user, "email", %{"enabled" => false, "status" => "disabled"})
    {:ok, view, _html} = live(ctx.conn, Routes.path(@path))

    flip(view, "orders.confirmed", "true")
    assert email_config(ctx.user)["enabled"] == false

    flip(view, "stock", "true")
    assert email_config(ctx.user)["enabled"] == true
  end

  test "a type is on the page only for those its shown_to accepts", ctx do
    show = fn fun ->
      TypedModule.types()
      |> hd()
      |> Map.put(:shown_to, {TypedModule, fun})
      |> List.wrap()
      |> TypedModule.put()

      {:ok, view, _html} = live(ctx.conn, Routes.path(@path))
      view
    end

    view = show.(:not_late)
    assert has_element?(view, ~s([id="notif-orders.confirmed"]))
    refute has_element?(view, ~s([id="notif-orders.late"]))

    # What the page does not show it does not save either.
    flip(view, "orders.late", "true")
    refute Map.has_key?(email_config(ctx.user)["types"] || %{}, "orders.late")

    refute has_element?(show.(:buyers_only), "#notif-orders")
  end

  test "a hidden type is on no settings screen, and what was stored for it stays", ctx do
    {:ok, user} = Prefs.merge(ctx.user, %{"posts.likes" => false})

    {:ok, user} =
      ChannelConfig.put(user, "email", %{"types" => %{"posts.likes" => true}})

    Application.put_env(:phoenix_kit, :hidden_notification_types, ["posts", "comments.reactions"])

    {:ok, view, _html} = live(ctx.conn, Routes.path(@path))
    refute has_element?(view, "#notif-posts")
    refute has_element?(view, ~s([id="notif-comments.reactions"]))
    assert has_element?(view, ~s([id="notif-comments.replies"]))
    flip(view, "stock", "true")

    {:ok, _view, html} = live(ctx.conn, Routes.path("/profile/settings/notifications"))
    refute html =~ "notification_prefs[posts]"

    assert Prefs.get(Auth.get_user(user.uuid))["posts.likes"] == false
    assert email_config(user)["types"] == %{"posts.likes" => true, "stock" => true}
  end
end
