defmodule PhoenixKitWeb.Live.Settings.NotificationMessagesTest do
  @moduledoc """
  Settings → Notification messages (item 20): who may open it, the editor
  starting from the default, a live preview, Save, the stale-copy guard and
  Reset.
  """

  use PhoenixKitWeb.ConnCase, async: false

  alias PhoenixKit.Modules.Languages
  alias PhoenixKit.Notifications.Messages
  alias PhoenixKit.Notifications.Push
  alias PhoenixKit.Notifications.Types
  alias PhoenixKit.Settings
  alias PhoenixKit.Test.TypedModule
  alias PhoenixKit.Users.{Auth, Permissions}
  alias PhoenixKit.Users.Auth.Scope
  alias PhoenixKit.Users.Auth.User
  alias PhoenixKit.Utils.Routes

  @path Routes.path("/admin/settings/notification-messages")

  defp role!(keys) do
    {:ok, role} = Roles.create_role(%{name: "Msg perms #{System.unique_integer([:positive])}"})
    for key <- keys, do: {:ok, _} = Permissions.grant_permission(role.uuid, key)
    role
  end

  defp user_with(keys) do
    role = role!(keys)

    {:ok, user} =
      Auth.register_user(%{
        email: "msg-perms-#{System.unique_integer([:positive])}@example.com",
        password: "TestPassword123!"
      })

    {:ok, user} = Auth.admin_confirm_user(user)
    {:ok, _} = Roles.assign_role(user, role.name)
    Repo.get!(Auth.User, user.uuid)
  end

  defp editor(conn), do: log_in_user(conn, user_with(["settings", "settings.messages"]))

  test "a type the host hides is not listed", %{conn: conn} do
    Application.put_env(:phoenix_kit, :hidden_notification_types, ["posts", "comments.reactions"])
    on_exit(fn -> Application.delete_env(:phoenix_kit, :hidden_notification_types) end)

    {:ok, view, _html} = conn |> editor() |> live(@path)
    refute has_element?(view, ~s([id^="notification-messages-type-posts"]))
    refute has_element?(view, ~s([id="notification-messages-type-comments.reactions"]))
    assert has_element?(view, ~s([id="notification-messages-type-comments.replies"]))
  end

  test "the types follow the host's order", %{conn: conn} do
    Application.put_env(:phoenix_kit, :notification_type_order, ["mentions", :rest, "account"])
    on_exit(fn -> Application.delete_env(:phoenix_kit, :notification_type_order) end)

    {:ok, _view, html} = conn |> editor() |> live(@path)

    ids =
      ~r/id="notification-messages-type-([a-z]+)"/
      |> Regex.scan(html, capture: :all_but_first)
      |> List.flatten()

    assert ["mentions" | _] = ids -- [Messages.all_types()]
    assert List.last(ids) == "account"
  end

  test "a type with an email of its own says what the wording is used for", %{conn: conn} do
    TypedModule.register()
    on_exit(&TypedModule.unregister/0)
    conn = editor(conn)
    note = "#notification-messages-own-email"

    for {type, channel, shown?} <- [
          {"orders", "email", true},
          {"orders.confirmed", "email", true},
          {"orders", "telegram", false},
          {"stock", "email", false}
        ] do
      {:ok, view, _html} = live(conn, @path <> "?type=#{type}&channel=#{channel}")
      assert has_element?(view, note) == shown?, "#{type} by #{channel}"
    end
  end

  test "without settings.messages the page is refused", %{conn: conn} do
    conn = log_in_user(conn, user_with(["settings"]))

    assert {:error, {_kind, %{to: to}}} = live(conn, @path)
    refute to =~ "notification-messages"
  end

  test "browser push settings save together and stay on the notifications module", %{conn: conn} do
    on_exit(fn ->
      Settings.update_boolean_setting("push_enabled", true)
      Settings.update_boolean_setting("push_show_line", false)
      Settings.update_setting("push_group_seconds", "30")
    end)

    {:ok, view, _html} = live(editor(conn), @path)

    view
    |> form("#notification-messages-push", %{
      "push" => %{"enabled" => "false", "show_line" => "true", "group_seconds" => "45"}
    })
    |> render_submit()

    assert render(view) =~ "Saved."
    refute Push.enabled?()
    assert Push.show_line?()
    assert Push.group_seconds() == 45

    for key <- ~w(push_enabled push_show_line push_group_seconds) do
      assert Repo.get_by!(Settings.Setting, key: key).module == "notifications"
    end
  end

  test "opens on every notification's email, starting from the default", %{conn: conn} do
    {:ok, view, html} = live(editor(conn), @path)

    assert html =~ "Every notification"
    assert has_element?(view, "#notification-messages-subject[value='{{subject}}']")
    assert has_element?(view, "#notification-messages-markdown", "{{text}}")
    assert has_element?(view, "#notification-messages-variables", "{{quote}}")
    assert has_element?(view, "#notification-messages-preview-html")
    assert html =~ "Every language uses the default."
  end

  test "typing previews; Save keeps the wording; a stale copy is refused; Reset removes it",
       %{conn: conn} do
    {:ok, view, _html} = live(editor(conn), @path <> "?type=*&channel=email&lang=en")

    view
    |> form("#notification-messages-form",
      message: %{"subject" => "News: {{subject}}", "markdown" => "{{text}}\n\n{{quote}}"}
    )
    |> render_change()

    assert has_element?(
             view,
             "#notification-messages-preview-subject",
             "News: ACME-12 can be started"
           )

    view
    |> form("#notification-messages-form",
      message: %{"subject" => "News: {{subject}}", "markdown" => "{{text}}\n\n{{quote}}"}
    )
    |> render_submit(%{"version" => "0"})

    assert %{"subject" => "News: {{subject}}", "version" => version} =
             Messages.entry("*", "email", "en")

    assert is_integer(version)

    # An older copy (version 0 again) is refused, nothing overwritten.
    html =
      render_submit(view, "save", %{
        "version" => "0",
        "message" => %{"subject" => "Other", "markdown" => "{{text}}"}
      })

    assert html =~ "Someone else saved this message meanwhile."
    assert Messages.entry("*", "email", "en")["subject"] == "News: {{subject}}"

    # Clearing every part is also a write from this submitted version.
    html =
      render_submit(view, "save", %{
        "version" => "0",
        "message" => %{"subject" => "", "markdown" => ""}
      })

    assert html =~ "Someone else saved this message meanwhile."
    assert Messages.entry("*", "email", "en")["version"] == version

    view |> element("#notification-messages-reset") |> render_click()
    assert Messages.entry("*", "email", "en") == nil
  end

  @tag :tmp_dir
  test "preview retains host files until the operator overrides that part", %{
    conn: conn,
    tmp_dir: root
  } do
    dir = Path.join(root, "notification")
    File.mkdir_p!(dir)
    File.write!(Path.join(dir, "subject.txt"), "Host subject")
    File.write!(Path.join(dir, "text.txt"), "Host body")
    previous = Application.fetch_env(:phoenix_kit, :template_paths)
    Application.put_env(:phoenix_kit, :template_paths, [root])

    on_exit(fn ->
      case previous do
        {:ok, paths} -> Application.put_env(:phoenix_kit, :template_paths, paths)
        :error -> Application.delete_env(:phoenix_kit, :template_paths)
      end
    end)

    {:ok, view, _} = live(editor(conn), @path)
    assert has_element?(view, "#notification-messages-preview-subject", "Host subject")
    assert has_element?(view, "#notification-messages-preview-text", "Host body")
    render_change(view, "change", %{"message" => %{"subject" => "New subject"}})
    assert has_element?(view, "#notification-messages-preview-subject", "New subject")
    assert has_element?(view, "#notification-messages-preview-text", "Host body")
  end

  test "an unknown variable is refused and named", %{conn: conn} do
    {:ok, view, _html} = live(editor(conn), @path)

    html =
      render_submit(view, "save", %{
        "version" => "0",
        "message" => %{"subject" => "{{password}}", "markdown" => "{{text}}"}
      })

    assert html =~ "Unknown variables: {{password}}"
    assert Messages.entry("*", "email", "en") == nil
  end

  test "Telegram is one plain text with the button kept", %{conn: conn} do
    {:ok, view, _html} = live(editor(conn), @path <> "?type=*&channel=telegram&lang=en")

    assert has_element?(view, "#notification-messages-text")
    refute has_element?(view, "#notification-messages-subject")
    assert has_element?(view, "#notification-messages-preview-text", "Fit the doors (ACME-12)")
  end

  test "a type shows what it inherits, and a save keeps only what was changed", %{conn: conn} do
    owner = %Scope{
      user: %User{uuid: Ecto.UUID.generate()},
      authenticated?: true,
      cached_roles: ["Owner"],
      cached_permissions: MapSet.new()
    }

    {:ok, _} =
      Messages.save(owner, "*", "email", "en", %{
        "subject" => "Operations notice",
        "markdown" => "{{text}}"
      })

    [type | _] = Types.all_pref_keys()
    {:ok, view, _html} = live(editor(conn), @path <> "?type=#{type}&channel=email&lang=en")

    assert has_element?(view, "#notification-messages-subject[value='Operations notice']")
    assert has_element?(view, "#notification-messages-inherited")

    # Only the body changed: the subject goes on inheriting.
    render_submit(view, "save", %{
      "version" => "0",
      "message" => %{"subject" => "Operations notice", "markdown" => "{{text}} (own)"}
    })

    entry = Messages.entry(type, "email", "en")
    assert entry["markdown"] == "{{text}} (own)"
    assert entry["subject"] == ""
  end

  test "clearing a type's last own part is the same as a reset", %{conn: conn} do
    owner = %Scope{
      user: %User{uuid: Ecto.UUID.generate()},
      authenticated?: true,
      cached_roles: ["Owner"],
      cached_permissions: MapSet.new()
    }

    [type | _] = Types.all_pref_keys()
    {:ok, _} = Messages.save(owner, type, "email", "en", %{"subject" => "Own", "markdown" => ""})

    {:ok, view, _html} = live(editor(conn), @path <> "?type=#{type}&channel=email&lang=en")
    version = Messages.entry(type, "email", "en")["version"]

    # The body is the default, untouched (sent with Windows line endings).
    default_body = Messages.default_parts("email", "en")["markdown"]

    render_submit(view, "save", %{
      "version" => to_string(version),
      "message" => %{"subject" => "", "markdown" => String.replace(default_body, "\n", "\r\n")}
    })

    assert Messages.entry(type, "email", "en") == nil
  end

  @tag :tmp_dir
  test "the preview's <style> has the page's nonce, after a language switch too", %{
    conn: conn,
    tmp_dir: root
  } do
    nonce = "n0nceForThisPage"
    dir = Path.join(root, "notification")
    File.mkdir_p!(dir)
    File.write!(Path.join(dir, "html.en.html"), "<style>.english{}</style><p>x</p>")
    File.write!(Path.join(dir, "html.es.html"), "<style>.spanish{}</style><p>y</p>")
    previous = Application.fetch_env(:phoenix_kit, :template_paths)
    Application.put_env(:phoenix_kit, :template_paths, [root])
    Application.put_env(:phoenix_kit, :csp_nonce_assign_key, :csp_nonce)

    on_exit(fn ->
      Application.delete_env(:phoenix_kit, :csp_nonce_assign_key)

      case previous do
        {:ok, paths} -> Application.put_env(:phoenix_kit, :template_paths, paths)
        :error -> Application.delete_env(:phoenix_kit, :template_paths)
      end
    end)

    {:ok, _} = Languages.enable_system()
    {:ok, _} = Languages.add_language("es-ES")
    _ = Languages.enable_language("es-ES")

    conn = conn |> editor() |> Plug.Conn.assign(:csp_nonce, nonce)
    {:ok, view, _} = live(conn, @path <> "?type=*&channel=email&lang=en")

    nonced = fn class ->
      ~s|iframe#notification-messages-preview-html[srcdoc*='<style nonce="#{nonce}">.#{class}{}']|
    end

    assert has_element?(view, nonced.("english"))

    render_patch(view, @path <> "?type=*&channel=email&lang=es-ES")
    assert has_element?(view, nonced.("spanish"))

    # Only the rendered attribute carries the nonce, never the previewed message.
    %{preview: preview} = :sys.get_state(view.pid).socket.assigns
    assert preview.html =~ "<style>.spanish{}</style>"
    refute preview.html =~ nonce
  end
end
