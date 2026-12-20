defmodule PhoenixKit.OfflineFoundationTest do
  @moduledoc """
  The offline foundation's server side: the offline mode setting and its
  config fallback (`config :phoenix_kit, :offline`), the outbox caps, the
  logout handshake and the marker a page renders for the browser outbox.
  Etcher's part (`enabled?/0`) is covered by `MediaCanvasViewerOfflineTest`;
  its config key must not move this one, while the saved setting moves both.

  `async: false`: the switches are application env, global to the VM.
  """
  use ExUnit.Case, async: false

  import Phoenix.LiveViewTest, only: [render_component: 2]
  import Plug.Test, only: [conn: 3, put_req_cookie: 3]

  alias Ecto.Adapters.SQL.Sandbox
  alias PhoenixKit.Offline
  alias PhoenixKit.Users.Auth.{Scope, User}
  alias PhoenixKitWeb.Components.Core.OfflineMarker
  alias PhoenixKitWeb.Components.Core.PhoenixKitGlobals

  setup do
    saved =
      for key <- [:offline, :offline_annotations],
          do: {key, Application.fetch_env(:phoenix_kit, key)}

    on_exit(fn ->
      Enum.each(saved, fn
        {key, {:ok, value}} -> Application.put_env(:phoenix_kit, key, value)
        {key, :error} -> Application.delete_env(:phoenix_kit, key)
      end)
    end)

    Application.delete_env(:phoenix_kit, :offline)
    Application.delete_env(:phoenix_kit, :offline_annotations)
    :ok
  end

  describe "available?/0" do
    test "off by default; only a literal enabled: true turns it on" do
      refute Offline.available?()

      for bad <- [
            true,
            "true",
            %{enabled: true},
            [enabled: "true"],
            [{"enabled", true}],
            [:enabled]
          ] do
        Application.put_env(:phoenix_kit, :offline, bad)
        refute Offline.available?(), inspect(bad)
      end

      Application.put_env(:phoenix_kit, :offline, enabled: true)
      assert Offline.available?()
    end

    test "independent of Etcher's offline annotating, both ways" do
      Application.put_env(:phoenix_kit, :offline_annotations, true)
      assert Offline.enabled?()
      refute Offline.available?()

      Application.put_env(:phoenix_kit, :offline_annotations, false)
      Application.put_env(:phoenix_kit, :offline, enabled: true)
      assert Offline.available?()
      refute Offline.enabled?()
    end
  end

  describe "the offline mode setting (Settings → General → Features)" do
    # A primed settings cache is read before the database-less short-circuit,
    # so the setting is read as a live install would (see
    # `safe_destination_settings_test.exs`). With a database reachable, a miss
    # would be a query from a process with no sandbox connection: check out.
    setup do
      if Application.get_env(:phoenix_kit, :test_repo_available, false) do
        :ok = Sandbox.checkout(PhoenixKit.Test.Repo)
      end

      start_supervised!({PhoenixKit.Cache.Registry, []})
      start_supervised!({PhoenixKit.Cache, name: :settings})
      :ok
    end

    defp put_mode(value), do: PhoenixKit.Cache.put(:settings, Offline.setting_key(), value)

    test "unsaved: off, and each part follows its own config key" do
      refute Offline.mode_enabled?()
      refute Offline.default_mode?()
      refute Offline.enabled?()
      refute Offline.available?()

      Application.put_env(:phoenix_kit, :offline_annotations, true)
      assert Offline.mode_enabled?()
      assert Offline.enabled?()
      refute Offline.available?()
    end

    test "saved on, it turns on both parts whatever the config says" do
      put_mode("true")

      assert Offline.mode_enabled?()
      assert Offline.enabled?()
      assert Offline.available?()
      assert render_marker(%{scope: scope("u-1")}) =~ ~s(data-pk-offline-user="u-1")
    end

    test "saved off, it turns off both parts whatever the config says" do
      Application.put_env(:phoenix_kit, :offline_annotations, true)
      Application.put_env(:phoenix_kit, :offline, enabled: true)
      put_mode("false")

      refute Offline.mode_enabled?()
      refute Offline.enabled?()
      refute Offline.available?()

      refute render_marker(%{scope: scope("u-1")}) =~ "data-pk-offline"
    end

    test "who gets it: everyone by default, else only people acting in a chosen role" do
      put_mode("true")
      editor = %Scope{user: %User{uuid: "u-2"}, authenticated?: true, cached_roles: ["Editor"]}
      plain = %Scope{user: %User{uuid: "u-3"}, authenticated?: true, cached_roles: ["User"]}

      assert Offline.allowed_roles() == :all
      assert Offline.enabled_for?(plain) and Offline.available_for?(plain)
      assert render_marker(%{scope: nil, anonymous: true}) =~ ~s(data-pk-offline-user="anon")

      PhoenixKit.Cache.put(:settings, Offline.roles_setting_key(), "Editor\nAdmin\n")
      assert Offline.allowed_roles() == ["Editor", "Admin"]

      assert Offline.enabled_for?(editor) and Offline.available_for?(editor)
      refute Offline.enabled_for?(plain)
      refute Offline.available_for?(plain)
      # A signed-out visitor holds no role: no anonymous partition either.
      refute Offline.allowed?(nil)
      refute render_marker(%{scope: nil, anonymous: true}) =~ "data-pk-offline"
      refute render_marker(%{scope: plain}) =~ "data-pk-offline"
      assert render_marker(%{scope: editor}) =~ ~s(data-pk-offline-user="u-2")

      # The site switch still comes first.
      put_mode("false")
      refute Offline.enabled_for?(editor)
      refute render_marker(%{scope: editor}) =~ "data-pk-offline"
    end

    test "a blank role list is nobody, never everyone" do
      put_mode("true")
      PhoenixKit.Cache.put(:settings, Offline.roles_setting_key(), Offline.encode_roles([""]))
      owner = %Scope{user: %User{uuid: "u-1"}, authenticated?: true, cached_roles: ["Owner"]}

      assert Offline.allowed_roles() == []
      refute Offline.enabled_for?(owner)
      refute Offline.allowed_user?(%User{uuid: "u-1"})

      # Stored "nobody" is not empty: a settings save writes the default
      # (everyone) over an empty value.
      assert Offline.encode_roles([]) == ":none"

      assert Offline.encode_roles([" Editor ", "Editor", ":all", "a\nb", "Admin"]) ==
               "Editor\nAdmin"

      assert Offline.parse_roles(" :all ") == :all
      assert Offline.parse_roles(nil) == :all
      assert Offline.parse_roles(":none") == []
      assert Offline.parse_roles("all") == ["all"]
      assert Offline.parse_roles(" \n \r\n") == []
      assert Offline.parse_roles(:garbage) == []
    end

    test "the settings default is off unless the config turned a part on" do
      assert PhoenixKit.Settings.get_defaults()["offline_mode_enabled"] == "false"

      Application.put_env(:phoenix_kit, :offline, enabled: true)
      assert PhoenixKit.Settings.get_defaults()["offline_mode_enabled"] == "true"
      assert "offline_mode_enabled" in PhoenixKit.Settings.public_setting_keys()
    end
  end

  describe "limits/0" do
    test "defaults, overrides, and a default for anything that is not a positive integer" do
      assert Offline.limits() == %{max_entries: 500, max_entry_bytes: 1_000_000, max_age_days: 30}

      Application.put_env(:phoenix_kit, :offline,
        enabled: true,
        max_entries: 20,
        max_entry_bytes: 0,
        max_age_days: "7"
      )

      assert Offline.limits() == %{max_entries: 20, max_entry_bytes: 1_000_000, max_age_days: 30}
    end
  end

  describe "after_logout/1" do
    test "a browser that never used the outbox gets no new cookie" do
      conn = conn(:get, "/users/log-out", %{}) |> Offline.after_logout()
      assert conn.resp_cookies == %{}
    end

    test "a browser that used it is told to wipe it, and the used mark goes" do
      conn =
        conn(:get, "/users/log-out", %{})
        |> put_req_cookie(Offline.used_cookie(), "1")
        |> Offline.after_logout()

      wipe = conn.resp_cookies[Offline.wipe_cookie()]
      assert wipe.value == "1"
      assert wipe.path == "/"
      assert wipe.http_only == false
      assert wipe.same_site == "Lax"
      assert wipe.max_age > 0
      refute Map.get(wipe, :secure)

      used = conn.resp_cookies[Offline.used_cookie()]
      assert used.max_age == 0
      assert used.path == "/"
    end

    test "on https the wipe cookie is Secure" do
      conn =
        conn(:get, "https://example.com/users/log-out", %{})
        |> put_req_cookie(Offline.used_cookie(), "1")
        |> Offline.after_logout()

      assert conn.resp_cookies[Offline.wipe_cookie()].secure == true
    end

    test "with offline annotating on, every logout asks for the wipe (Etcher keeps no cookie)" do
      Application.put_env(:phoenix_kit, :offline_annotations, true)
      conn = conn(:get, "/users/log-out", %{}) |> Offline.after_logout()
      assert conn.resp_cookies[Offline.wipe_cookie()].value == "1"
    end

    test "with offline annotating off and no outbox, nothing (only a literal true counts)" do
      Application.put_env(:phoenix_kit, :offline_annotations, "true")
      conn = conn(:get, "/users/log-out", %{}) |> Offline.after_logout()
      assert conn.resp_cookies == %{}
    end

    test "runs whatever the switch says (what was stored while on is still wiped)" do
      refute Offline.available?()

      conn =
        conn(:get, "/", %{})
        |> put_req_cookie(Offline.used_cookie(), "1")
        |> Offline.after_logout()

      assert conn.resp_cookies[Offline.wipe_cookie()]
    end
  end

  describe "offline_marker/1" do
    defp scope(uuid) do
      %Scope{user: %User{uuid: uuid}, authenticated?: true}
    end

    defp render_marker(assigns) do
      render_component(&OfflineMarker.offline_marker/1, assigns)
    end

    test "renders nothing while the foundation is off, signed in or not" do
      assert render_marker(%{scope: scope("u-1")}) =~ ~r/^\s*$/
      Application.put_env(:phoenix_kit, :offline_annotations, true)
      refute render_marker(%{scope: scope("u-1")}) =~ "data-pk-offline"
    end

    test "on: the person's uuid and the caps" do
      Application.put_env(:phoenix_kit, :offline, enabled: true, max_entries: 9)
      html = render_marker(%{scope: scope("u-1")})
      assert html =~ ~s(data-pk-offline-user="u-1")
      assert html =~ ~s(data-pk-offline-max-entries="9")
      assert html =~ ~s(data-pk-offline-max-bytes="1000000")
      assert html =~ ~s(data-pk-offline-max-age-days="30")
      assert html =~ "hidden"
    end

    test "on: names the offline service worker, which the foundation alone serves" do
      Application.put_env(:phoenix_kit, :offline, enabled: true)
      html = render_marker(%{scope: scope("u-1")})
      assert html =~ ~s(data-pk-offline-sw="#{Offline.worker_url()}")
      refute html =~ "data-pk-offline-build"
    end

    test "the layout, marker and HTML response share the optional host build id" do
      id = "release 42 / ü"
      Application.put_env(:phoenix_kit, :offline, enabled: true, build_id: id)
      encoded = Base.url_encode64(id, padding: false)
      attr = ~s(data-pk-offline-build="#{encoded}")
      assert render_marker(%{scope: scope("u-1")}) =~ attr
      assert render_component(&PhoenixKitGlobals.phoenix_kit_globals/1, %{}) =~ attr

      headers = fn type ->
        conn(:get, "/", %{})
        |> Offline.stamp_identity()
        |> Plug.Conn.put_resp_content_type(type)
        |> Plug.Conn.send_resp(200, "")
        |> Plug.Conn.get_resp_header("x-pk-build")
      end

      assert headers.("text/html") == [encoded]
      assert headers.("application/json") == []

      for empty <- [nil, "", false] do
        Application.put_env(:phoenix_kit, :offline, enabled: true, build_id: empty)
        refute render_marker(%{scope: scope("u-1")}) =~ "data-pk-offline-build"
        assert headers.("text/html") == []
      end
    end

    test "on: nothing for a signed-out visitor unless anonymous" do
      Application.put_env(:phoenix_kit, :offline, enabled: true)
      refute render_marker(%{scope: nil}) =~ "data-pk-offline"

      refute render_marker(%{scope: %Scope{user: nil, authenticated?: false}}) =~
               "data-pk-offline"

      assert render_marker(%{scope: nil, anonymous: true}) =~ ~s(data-pk-offline-user="anon")

      assert render_marker(%{scope: scope("u-2"), anonymous: true}) =~
               ~s(data-pk-offline-user="u-2")
    end

    test "owner_matches?/2: an entry is applied only for the person who wrote it" do
      assert OfflineMarker.owner_matches?(scope("u-1"), "u-1")
      refute OfflineMarker.owner_matches?(scope("u-1"), "u-2")
      refute OfflineMarker.owner_matches?(scope("u-1"), "anon")
      assert OfflineMarker.owner_matches?(nil, "anon")
      refute OfflineMarker.owner_matches?(nil, "u-1")
      refute OfflineMarker.owner_matches?(scope("u-1"), nil)
      refute OfflineMarker.owner_matches?(scope("u-1"), 123)
    end
  end
end
