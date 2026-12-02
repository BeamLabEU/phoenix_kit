defmodule PhoenixKitWeb.Live.Settings.NotificationMessagesChannelsTest do
  @moduledoc """
  Settings → Notification messages for a channel a module contributes: it gets
  a tab with its own label, the limit of its parts, the note and the preview
  its channel gives; a channel that fails takes nothing else down.
  """

  use PhoenixKitWeb.ConnCase, async: false

  alias PhoenixKit.ModuleRegistry
  alias PhoenixKit.Notifications.Messages
  alias PhoenixKit.Test.ChannelsModule
  alias PhoenixKit.Test.RaisingChannel
  alias PhoenixKit.Test.SpecChannel
  alias PhoenixKit.Users.{Auth, Permissions}
  alias PhoenixKit.Utils.Routes

  @path Routes.path("/admin/settings/notification-messages")

  setup do
    ModuleRegistry.register(ChannelsModule)

    Application.put_env(:phoenix_kit, :test_channels_module,
      channels: [RaisingChannel, SpecChannel]
    )

    on_exit(fn ->
      ModuleRegistry.unregister(ChannelsModule)
      Application.delete_env(:phoenix_kit, :test_channels_module)
    end)

    :ok
  end

  defp editor(conn) do
    {:ok, role} = Roles.create_role(%{name: "Msg perms #{System.unique_integer([:positive])}"})

    for key <- ["settings", "settings.messages"],
        do: {:ok, _} = Permissions.grant_permission(role.uuid, key)

    {:ok, user} =
      Auth.register_user(%{
        email: "msg-chan-#{System.unique_integer([:positive])}@example.com",
        password: "TestPassword123!"
      })

    {:ok, user} = Auth.admin_confirm_user(user)
    {:ok, _} = Roles.assign_role(user, role.name)
    log_in_user(conn, Repo.get!(Auth.User, user.uuid))
  end

  test "the channel has a tab with its own label; the failing one has none", %{conn: conn} do
    {:ok, view, _html} = live(editor(conn), @path)

    assert has_element?(view, "#notification-messages-channel-email")
    assert has_element?(view, "#notification-messages-channel-telegram")
    assert has_element?(view, "#notification-messages-channel-spec", "Spec channel")
    refute has_element?(view, "#notification-messages-channel-raising")
  end

  test "the editor offers the channel's part with its limit, note and preview", %{conn: conn} do
    {:ok, view, _html} = live(editor(conn), @path <> "?type=*&channel=spec&lang=en")

    assert has_element?(view, "#notification-messages-text[maxlength='480']")
    assert has_element?(view, "#notification-messages-text", "{{title}}: {{text}} {{url}}")
    assert has_element?(view, "#notification-messages-variables", "{{url}}")
    refute has_element?(view, "#notification-messages-variables", "{{quote}}")
    assert has_element?(view, "#notification-messages-note", "NOTE")
    assert has_element?(view, "#notification-messages-preview-text", "PREVIEW")
    refute has_element?(view, "#notification-messages-preview-html")
  end

  test "typing recomputes the note and the preview; Save keeps the wording", %{conn: conn} do
    {:ok, view, _html} = live(editor(conn), @path <> "?type=*&channel=spec&lang=en")

    view
    |> form("#notification-messages-form", message: %{"text" => "Hi {{text}}"})
    |> render_change()

    assert has_element?(view, "#notification-messages-note", "NOTE 11 characters")
    assert has_element?(view, "#notification-messages-preview-text", "PREVIEW Hi {{text}}")

    view
    |> form("#notification-messages-form", message: %{"text" => "Hi {{text}}"})
    |> render_submit(%{"version" => "0"})

    assert %{"text" => "Hi {{text}}"} = Messages.entry("*", "spec", "en")
  end

  test "a text over the limit is refused with a notice", %{conn: conn} do
    {:ok, view, _html} = live(editor(conn), @path <> "?type=*&channel=spec&lang=en")

    render_submit(view, "save", %{
      "version" => "0",
      "message" => %{"text" => String.duplicate("a", 481)}
    })

    assert has_element?(view, "#notification-messages-notice")
    assert Messages.entry("*", "spec", "en") == nil
  end

  test "e-mail and Telegram are as before", %{conn: conn} do
    {:ok, view, _html} = live(editor(conn), @path <> "?type=*&channel=telegram&lang=en")

    assert has_element?(view, "#notification-messages-text")
    refute has_element?(view, "#notification-messages-text[maxlength]")
    refute has_element?(view, "#notification-messages-note")
    assert has_element?(view, "#notification-messages-preview-text")

    {:ok, view, _html} = live(editor(conn), @path <> "?type=*&channel=email&lang=en")
    assert has_element?(view, "#notification-messages-subject[maxlength='200']")
    assert has_element?(view, "#notification-messages-preview-html")
  end

  test "a disabled module's tab is gone, and its address falls back to e-mail", %{conn: conn} do
    Application.put_env(:phoenix_kit, :test_channels_module,
      enabled: false,
      channels: [SpecChannel]
    )

    {:ok, view, _html} = live(editor(conn), @path <> "?type=*&channel=spec&lang=en")

    refute has_element?(view, "#notification-messages-channel-spec")
    assert has_element?(view, "#notification-messages-channel-email.tab-active")
    assert has_element?(view, "#notification-messages-subject")
  end
end
