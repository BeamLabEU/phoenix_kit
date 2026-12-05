defmodule PhoenixKitWeb.Live.AdminHeaderPhoneNotificationsTest do
  @moduledoc """
  On phones (below `sm`) the admin header gives the notifications bell's room to the
  breadcrumb trail: the bell is hidden, its unread count shows as a badge on the account
  avatar, and the account menu has a "Notifications" row to the inbox with the same count.

  The bell stays the one sticky nested LiveView that knows the count. It writes it on its
  root (`data-pk-notifications-unread`) and pushes it (`pk-notifications-count`) whenever it
  refreshes; the badge and the row carry the `PkNotificationsCount` hook, which reads the
  first and follows the second (test/js/notifications_count.test.cjs).
  """
  use PhoenixKitWeb.ConnCase, async: false

  alias PhoenixKit.Activity
  alias PhoenixKit.Settings
  alias PhoenixKit.Users.Auth

  @path "/phoenix_kit/admin/__test/admin-edit-probe"

  setup do
    Settings.update_boolean_setting("notifications_enabled", true)
    :ok
  end

  defp admin_live(conn) do
    {admin, _} = create_admin_user()
    {:ok, view, html} = live(log_in_user(conn, admin), @path)
    {admin, view, html}
  end

  defp notify(target) do
    {actor, _} = create_admin_user()

    Activity.log(%{
      action: "demo.notification",
      module: "demo",
      mode: "manual",
      actor_uuid: actor.uuid,
      resource_type: "demo",
      target_uuid: target.uuid,
      metadata: %{"notification_text" => "hello"}
    })
  end

  defp doc(html), do: LazyHTML.from_document(html)

  defp classes(doc, selector) do
    case doc |> LazyHTML.query(selector) |> LazyHTML.attribute("class") do
      [class | _] -> String.split(class)
      [] -> []
    end
  end

  describe "a recipient who can open the inbox" do
    test "the bell is hidden below sm; desktop keeps it", %{conn: conn} do
      {_admin, _view, html} = admin_live(conn)
      doc = doc(html)

      # The nested LiveView's own container, so no empty flex item is left
      # to add a gap in the phone header.
      assert "max-sm:hidden" in classes(doc, "#pk-notifications-bell")

      # And its root: a Phoenix 1.8 host makes `[data-phx-session]` containers
      # `display: contents` in unlayered CSS, which beats the utility there.
      assert "max-sm:hidden" in classes(
               doc,
               "#pk-notifications-bell [data-pk-notifications-unread]"
             )
    end

    test "the avatar carries a phone-only count badge, empty until the hook fills it",
         %{conn: conn} do
      {_admin, _view, html} = admin_live(conn)
      badge = html |> doc() |> LazyHTML.query("#pk-admin-avatar-notifications")

      assert Enum.count(badge) == 1
      assert LazyHTML.attribute(badge, "phx-hook") == ["PkNotificationsCount"]
      # LiveView must not undo what the hook wrote when it patches the menu.
      assert LazyHTML.attribute(badge, "phx-update") == ["ignore"]
      assert LazyHTML.attribute(badge, "hidden") == [""]
      assert "sm:hidden" in classes(doc(html), "#pk-admin-avatar-notifications")
    end

    test "the account menu has a Notifications row to the inbox, phone only", %{conn: conn} do
      {_admin, _view, html} = admin_live(conn)
      doc = doc(html)

      row =
        LazyHTML.query(doc, "#pk-admin-account-menu > li:has(#pk-admin-menu-notifications-count)")

      assert LazyHTML.attribute(row, "class") == ["sm:hidden"]

      link = LazyHTML.query(row, "a")
      assert LazyHTML.attribute(link, "href") == ["/phoenix_kit/admin/notifications"]
      assert LazyHTML.text(link) =~ "Notifications"

      count = LazyHTML.query(row, "#pk-admin-menu-notifications-count")
      assert LazyHTML.attribute(count, "phx-hook") == ["PkNotificationsCount"]
      assert LazyHTML.attribute(count, "phx-update") == ["ignore"]
    end

    test "a new notification updates the bell's count on its root and pushes it",
         %{conn: conn} do
      {admin, view, _html} = admin_live(conn)
      bell = find_live_child(view, "pk-notifications-bell")

      assert render(bell) =~ ~s(data-pk-notifications-unread="0")

      notify(admin)

      assert_push_event(bell, "pk-notifications-count", %{count: 1})
      assert render(bell) =~ ~s(data-pk-notifications-unread="1")
    end
  end

  describe "a recipient who cannot open the inbox" do
    # The row would link to a page that turns them away; they keep the bell,
    # which still shows them their own notifications.
    test "keeps the bell on phones and gets neither badge nor row", %{conn: conn} do
      {:ok, user} =
        Auth.register_user(%{
          email: "phone_#{System.unique_integer([:positive])}@example.com",
          password: "TestPassword123!"
        })

      {:ok, user} = Auth.admin_confirm_user(user)
      {:ok, _view, html} = live(log_in_user(conn, user), "/phoenix_kit/admin")
      doc = doc(html)

      assert LazyHTML.query(doc, "#pk-notifications-bell") |> Enum.any?()
      refute "max-sm:hidden" in classes(doc, "#pk-notifications-bell")

      refute "max-sm:hidden" in classes(
               doc,
               "#pk-notifications-bell [data-pk-notifications-unread]"
             )

      refute html =~ "pk-admin-avatar-notifications"
      refute html =~ "pk-admin-menu-notifications-count"
    end
  end

  describe "with notifications off" do
    test "no bell, no badge, no row", %{conn: conn} do
      Settings.update_boolean_setting("notifications_enabled", false)
      {_admin, _view, html} = admin_live(conn)

      refute html =~ "pk-notifications-bell"
      refute html =~ "pk-admin-avatar-notifications"
      refute html =~ "pk-admin-menu-notifications-count"
    end
  end
end
