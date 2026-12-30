defmodule PhoenixKitWeb.Live.Notifications.SettingsChannelsTest do
  @moduledoc """
  My Settings' notification matrix lists the channels of the modules that are
  enabled, and a channel that fails costs the page nothing.
  """
  use PhoenixKitWeb.ConnCase, async: false

  import ExUnit.CaptureLog
  import Phoenix.LiveViewTest

  alias PhoenixKit.ModuleRegistry
  alias PhoenixKit.Notifications.ChannelConfig
  alias PhoenixKit.Notifications.Prefs
  alias PhoenixKit.Test.ChannelsModule
  alias PhoenixKit.Test.RaisingChannel
  alias PhoenixKit.Test.SpecChannel
  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Utils.Routes

  @path "/admin/notifications/settings"

  setup do
    {user, _token} = create_admin_user()
    ModuleRegistry.register(ChannelsModule)

    on_exit(fn ->
      ModuleRegistry.unregister(ChannelsModule)
      Application.delete_env(:phoenix_kit, :test_channels_module)
    end)

    %{conn: log_in_user(build_conn(), user), user: user}
  end

  defp spec_toggle,
    do: ~s(input[type="checkbox"][name="notification_channel[spec][types][account]"])

  defp raising_toggle,
    do: ~s(input[type="checkbox"][name="notification_channel[raising][types][account]"])

  test "an enabled module's channel has a column", %{conn: conn} do
    Application.put_env(:phoenix_kit, :test_channels_module, channels: [SpecChannel])

    {:ok, view, html} = live(conn, Routes.path(@path))

    assert has_element?(view, spec_toggle())
    assert html =~ "Spec channel"
  end

  # On a phone there are no columns, so each switch carries its own name.
  test "every switch is labelled with its channel", %{conn: conn} do
    Application.put_env(:phoenix_kit, :test_channels_module, channels: [SpecChannel])

    {:ok, view, _html} = live(conn, Routes.path(@path))

    assert has_element?(view, "label:has(#{spec_toggle()}) span", "Spec channel")

    assert has_element?(
             view,
             ~s|label:has(input[type="checkbox"][name="notification_prefs[account]"]) span|,
             "In-app"
           )
  end

  test "a disabled module's channel has none", %{conn: conn} do
    Application.put_env(:phoenix_kit, :test_channels_module,
      enabled: false,
      channels: [SpecChannel]
    )

    {:ok, view, html} = live(conn, Routes.path(@path))

    refute has_element?(view, spec_toggle())
    refute html =~ "Spec channel"
  end

  test "a channel that fails is left out and the page shows the others", %{conn: conn} do
    Application.put_env(:phoenix_kit, :test_channels_module,
      channels: [RaisingChannel, SpecChannel]
    )

    capture_log(fn ->
      {:ok, view, _html} = live(conn, Routes.path(@path))

      assert has_element?(view, spec_toggle())
      refute has_element?(view, raising_toggle())
      refute has_element?(view, ~s([data-connect="raising"]))
      assert has_element?(view, ~s(input[name="notification_channel[email][types][account]"]))
    end)
  end

  test "a channel whose check fails keeps its column when a config is stored",
       %{conn: conn, user: user} do
    Application.put_env(:phoenix_kit, :test_channels_module,
      channels: [RaisingChannel, SpecChannel]
    )

    # The person had routed a type to the channel before its check started failing.
    {:ok, _user} = ChannelConfig.put(user, "raising", %{"types" => %{"account" => true}})

    capture_log(fn ->
      {:ok, view, _html} = live(conn, Routes.path(@path))

      # The column stays, so the failing channel can still be switched off.
      assert has_element?(view, raising_toggle())
      assert has_element?(view, spec_toggle())
    end)
  end

  test "a crafted event cannot write a disabled module's channel config",
       %{conn: conn, user: user} do
    Application.put_env(:phoenix_kit, :test_channels_module,
      enabled: false,
      channels: [SpecChannel]
    )

    {:ok, view, _html} = live(conn, Routes.path(@path))

    # The form offers no spec column; a hand-rolled event names one anyway.
    render_submit(view, "save_cadences", %{"cadence" => %{"spec" => %{"account" => "hourly"}}})

    render_change(view, "form_changed", %{
      "notification_channel" => %{"spec" => %{"types" => %{"account" => "true"}}}
    })

    fields = (Auth.get_user(user.uuid) || user).custom_fields || %{}
    refute Map.has_key?(fields, "notification_channel:spec")
  end

  test "a shown channel's config can still be written by an event", %{conn: conn, user: user} do
    Application.put_env(:phoenix_kit, :test_channels_module, channels: [SpecChannel])

    {:ok, view, _html} = live(conn, Routes.path(@path))

    render_submit(view, "save_cadences", %{"cadence" => %{"spec" => %{"account" => "hourly"}}})

    fields = (Auth.get_user(user.uuid) || user).custom_fields || %{}
    assert get_in(fields, ["notification_channel:spec", "cadences", "account"]) == "hourly"
  end

  test "a type's inbox switch turned off leaves its sub-types' channel cells editable",
       %{conn: conn, user: user} do
    Application.put_env(:phoenix_kit, :test_channels_module, channels: [SpecChannel])
    {:ok, _} = Prefs.merge(user, %{"comments" => false})

    {:ok, view, _html} = live(conn, Routes.path(@path))

    # External channels are independent of the inbox (routing never asks the
    # inbox switch), so their cells under it stay live and can be unticked.
    cell = ~s(input[type="checkbox"][name="notification_channel[spec][types][comments.replies]"])
    assert has_element?(view, cell)
    refute has_element?(view, cell <> "[disabled]")

    # The sub-type's own inbox toggle is still held by the switch.
    assert has_element?(
             view,
             ~s(input[type="checkbox"][name="notification_prefs[comments.replies]"][disabled])
           )
  end

  describe "a channel a permanent failure switched off" do
    setup %{user: user} do
      Application.put_env(:phoenix_kit, :test_channels_module, channels: [SpecChannel])

      {:ok, user} =
        ChannelConfig.put(user, "spec", %{
          "types" => %{"account" => true},
          "enabled" => false,
          "status" => "disabled",
          "disabled_reason" => ":bot_blocked"
        })

      %{user: user}
    end

    defp spec_config(user),
      do: ChannelConfig.for_channel(Auth.get_user(user.uuid), "spec")

    test "is shown as paused and can be turned back on", %{conn: conn, user: user} do
      {:ok, view, _html} = live(conn, Routes.path(@path))

      assert has_element?(view, "#reenable-channel-spec")
      view |> element("#reenable-channel-spec") |> render_click()

      refute has_element?(view, "#reenable-channel-spec")
      assert ChannelConfig.enabled?(spec_config(user))
      refute Map.has_key?(spec_config(user), "disabled_reason")
    end

    test "is turned back on by ticking one of its types", %{conn: conn, user: user} do
      {:ok, _} =
        ChannelConfig.update(Auth.get_user(user.uuid), "spec", fn config ->
          Map.put(config, "types", %{"account" => false})
        end)

      {:ok, view, _html} = live(conn, Routes.path(@path))

      render_change(view, "form_changed", %{
        "_target" => ["notification_channel", "spec", "types", "account"],
        "notification_channel" => %{"spec" => %{"types" => %{"account" => "true"}}}
      })

      assert ChannelConfig.enabled?(spec_config(user))
    end

    test "stays paused when one of its types is unticked", %{conn: conn, user: user} do
      {:ok, view, _html} = live(conn, Routes.path(@path))

      render_change(view, "form_changed", %{
        "_target" => ["notification_channel", "spec", "types", "account"],
        "notification_channel" => %{"spec" => %{"types" => %{"account" => "false"}}}
      })

      config = spec_config(user)
      refute ChannelConfig.enabled?(config)
      assert config["disabled_reason"] == ":bot_blocked"
      assert config["types"]["account"] == false
      assert has_element?(view, "#reenable-channel-spec")
    end

    test "stays paused on a whole-form save that ticks nothing new", %{conn: conn, user: user} do
      {:ok, view, _html} = live(conn, Routes.path(@path))

      render_submit(view, "save", %{
        "notification_channel" => %{"spec" => %{"types" => %{"account" => "true"}}}
      })

      refute ChannelConfig.enabled?(spec_config(user))
      assert has_element?(view, "#reenable-channel-spec")
    end

    test "malformed params do not crash and reenable_channel ignores an unconfigured channel", %{
      conn: conn,
      user: user
    } do
      {:ok, view, _html} = live(conn, Routes.path(@path))

      assert render_change(view, "form_changed", %{
               "_target" => ["notification_prefs", "account"],
               "notification_prefs" => "not-a-map"
             })

      assert render_change(view, "form_changed", %{
               "_target" => ["notification_channel", "spec", "types", "account"],
               "notification_channel" => "not-a-map"
             })

      assert render_submit(view, "save", %{"notification_prefs" => "not-a-map"})

      # Re-enabling an unconfigured channel (email has no stored config entry) must not
      # write an empty config map into custom_fields.
      assert render_click(view, "reenable_channel", %{"channel" => "email"})
      reloaded = Auth.get_user(user.uuid)
      refute Map.has_key?(reloaded.custom_fields || %{}, "notification_channel:email")
    end
  end
end
