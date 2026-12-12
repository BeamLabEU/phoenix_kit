defmodule PhoenixKit.Integration.Integrations.WatchersTest do
  @moduledoc """
  Who is told when a connection stops working, and when.

  The refresh is driven through `Integrations.refresh_access_token/1` with the
  token endpoint answered by a `Req.Test` plug set as Req's default, which is
  global — hence `async: false`.
  """

  use PhoenixKit.DataCase, async: false

  import ExUnit.CaptureLog

  alias PhoenixKit.Integrations
  alias PhoenixKit.Integrations.Watchers
  alias PhoenixKit.ModuleRegistry
  alias PhoenixKit.Notifications
  alias PhoenixKit.Notifications.Prefs
  alias PhoenixKit.Settings
  alias PhoenixKit.Settings.History
  alias PhoenixKit.Settings.Setting
  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Users.Permissions
  alias PhoenixKit.Users.RoleAssignment
  alias PhoenixKit.Users.Roles
  alias PhoenixKit.Utils.Routes

  @stub __MODULE__.TokenEndpoint
  @api_url "https://api.example.com/files"

  # Failure during channel discovery must not cost anyone an inbox row.
  defmodule DeadChannel do
    def key do
      if Process.delete(__MODULE__) == :armed, do: exit(:noproc), else: "dead_channel"
    end

    def configured?(_user_uuid, _config), do: false
  end

  defmodule DeadChannelModule do
    def enabled?, do: true
    def notification_channels, do: [DeadChannel]
  end

  setup :demote_seed_owner

  setup do
    previous = Req.default_options()
    on_exit(fn -> Application.put_env(:req, :default_options, previous) end)
    Req.default_options(plug: {Req.Test, @stub}, retry: false)
    Req.Test.set_req_test_to_shared(%{})
    token_endpoint(:ok)

    # The first account of an empty site becomes its Owner.
    %{owner: user(), uuid: connected_google("Google Drive")}
  end

  # Re-read, so that role checks see the stored roles.
  defp user do
    unique = System.unique_integer([:positive])

    {:ok, user} =
      Auth.register_user(%{
        email: "watcher_#{unique}@example.com",
        password: "TestPassword123!"
      })

    Repo.get!(Auth.User, user.uuid)
  end

  # Someone who may be chosen and is told: an Admin, with `integrations_system`
  # granted to Admin. A chosen person without it is passed over.
  defp watcher do
    user = user()
    {:ok, _} = Roles.assign_role(user, "Admin")

    {:ok, _} =
      Permissions.grant_permission(Roles.get_role_by_name("Admin").uuid, "integrations_system")

    Repo.get!(Auth.User, user.uuid)
  end

  # `Roles.assign_role/4` refuses the Owner role, so the row is written directly.
  defp second_owner do
    user = user()
    role = Roles.get_role_by_name("Owner")

    {:ok, _} =
      %RoleAssignment{}
      |> RoleAssignment.changeset(%{user_uuid: user.uuid, role_uuid: role.uuid})
      |> Repo.insert()

    Repo.get!(Auth.User, user.uuid)
  end

  defp connected_google(name) do
    {:ok, %{uuid: uuid}} = Integrations.add_connection("google", name)

    {:ok, _} =
      Integrations.save_setup(uuid, %{
        "client_id" => "client",
        "client_secret" => "secret",
        "access_token" => "old-token",
        "refresh_token" => "refresh-token"
      })

    :ok = Integrations.record_validation(uuid, :ok)
    uuid
  end

  defp token_endpoint(:ok) do
    Req.Test.stub(@stub, fn conn ->
      Req.Test.json(conn, %{"access_token" => "new-token", "expires_in" => 3600})
    end)
  end

  defp token_endpoint(:unreachable) do
    Req.Test.stub(@stub, &Req.Test.transport_error(&1, :econnrefused))
  end

  defp token_endpoint(status) when is_integer(status) do
    Req.Test.stub(@stub, fn conn ->
      conn |> Plug.Conn.put_status(status) |> Req.Test.json(%{"error" => "nope"})
    end)
  end

  defp token_endpoint(:revoked) do
    Req.Test.stub(@stub, fn conn ->
      conn
      |> Plug.Conn.put_status(400)
      |> Req.Test.json(%{"error" => "invalid_grant", "error_description" => "SECRET-BODY"})
    end)
  end

  defp fail_channel_lookup_once do
    :ok = ModuleRegistry.register(DeadChannelModule)
    on_exit(fn -> ModuleRegistry.unregister(DeadChannelModule) end)
    Process.put(DeadChannel, :armed)
  end

  defp notice_counts(users), do: users |> Enum.map(&length(notices(&1))) |> Enum.sort()

  # By default the provider refuses the refresh token for good.
  defp fail_refresh(uuid, how \\ :revoked) do
    token_endpoint(how)
    assert {:error, _} = Integrations.refresh_access_token(uuid)
  end

  defp recover(uuid) do
    token_endpoint(:ok)
    assert {:ok, _} = Integrations.refresh_access_token(uuid)
  end

  # An OAuth connection that works but was given no refresh token.
  defp without_refresh_token(name) do
    {:ok, %{uuid: uuid}} = Integrations.add_connection("google", name)

    {:ok, _} =
      Integrations.save_setup(uuid, %{
        "client_id" => "client",
        "client_secret" => "secret",
        "access_token" => "old-token"
      })

    :ok = Integrations.record_validation(uuid, :ok)
    uuid
  end

  # The service itself answers 401 to whatever is asked of it.
  defp api_refuses, do: token_endpoint(401)

  defp request(key), do: Integrations.authenticated_request(key, :get, @api_url)

  # While this refresh waits for its answer, another one succeeds and is given a
  # new refresh token; this one, sent with the old token, is then refused. The
  # winner has saved by then: the other order is not covered, and may tell once.
  defp rotated_while_asked(uuid) do
    Req.Test.stub(@stub, fn conn ->
      Req.Test.stub(
        @stub,
        &Req.Test.json(&1, %{"access_token" => "newer", "refresh_token" => "rotated"})
      )

      {:ok, _} = Integrations.refresh_access_token(uuid)
      conn |> Plug.Conn.put_status(400) |> Req.Test.json(%{"error" => "invalid_grant"})
    end)
  end

  defp stored_row(uuid), do: from(s in Setting, where: s.uuid == ^uuid)

  # A row every save of is refused by its changeset, with no database error.
  defp unsaveable(uuid), do: Repo.update_all(stored_row(uuid), set: [value: "stray"])

  # How many times the connection's row has been written.
  defp writes(uuid), do: length(History.list(Repo.one!(stored_row(uuid)).key))

  # Any write that would leave a row in error fails in the database.
  defp break_error_writes do
    Repo.query!("""
    ALTER TABLE phoenix_kit_settings ADD CONSTRAINT no_error_status
    CHECK (value_json->>'status' IS DISTINCT FROM 'error') NOT VALID
    """)
  end

  defp status(uuid), do: stored(uuid)["status"]

  defp alert_sent_at(uuid), do: stored(uuid)["alert_sent_at"]

  defp stored(uuid) do
    {:ok, %{data: data}} = Integrations.get_integration_by_uuid(uuid)
    data
  end

  defp notices(user) do
    {rows, _total} = Notifications.list_for_user(user.uuid, per_page: 50)
    Enum.filter(rows, &(&1.metadata["notification_icon"] == "hero-exclamation-triangle"))
  end

  describe "when the watchers are told" do
    test "a refresh that fails tells them, with a link to the connection and nothing secret",
         %{owner: owner, uuid: uuid} do
      fail_refresh(uuid)

      assert [notice] = notices(owner)

      assert notice.metadata["notification_text"] ==
               "The connection “Google Drive” stopped working. Connect it again."

      assert notice.metadata["notification_link"] ==
               Routes.path("/admin/settings/integrations/#{uuid}", locale: "en")

      refute inspect(notice.metadata) =~ "SECRET-BODY"
      refute inspect(notice.metadata) =~ "refresh-token"
    end

    test "further failures of a connection already in error tell nobody", %{
      owner: owner,
      uuid: uuid
    } do
      fail_refresh(uuid)
      fail_refresh(uuid)
      fail_refresh(uuid)

      assert [_only_one] = notices(owner)
    end

    test "recovery sends nothing, and a break after it tells them again", %{
      owner: owner,
      uuid: uuid
    } do
      fail_refresh(uuid)

      token_endpoint(:ok)
      assert {:ok, "new-token"} = Integrations.refresh_access_token(uuid)

      assert {:ok, %{data: %{"status" => "connected"}}} =
               Integrations.get_integration_by_uuid(uuid)

      assert [_the_break] = notices(owner)

      fail_refresh(uuid)

      assert [_, _] = notices(owner)
    end

    test "a successful refresh tells nobody", %{owner: owner, uuid: uuid} do
      assert {:ok, _} = Integrations.refresh_access_token(uuid)

      assert notices(owner) == []
    end

    test "a person disconnecting tells nobody, nor does a refresh tried after it", %{
      owner: owner,
      uuid: uuid
    } do
      :ok = Integrations.disconnect(uuid, owner.uuid)
      assert notices(owner) == []

      assert {:error, :no_refresh_token} = Integrations.refresh_access_token(uuid)
      assert {:error, :no_refresh_token} = Integrations.refresh_access_token(uuid)

      assert status(uuid) == "disconnected"
      assert notices(owner) == []
    end

    test "the refresh answers and records the error as before", %{uuid: uuid} do
      token_endpoint(:revoked)

      assert {:error, {:refresh_failed, 400}} = Integrations.refresh_access_token(uuid)

      assert {:ok, %{data: %{"status" => "error"}}} = Integrations.get_integration_by_uuid(uuid)
    end
  end

  describe "only a refusal that will not pass is told" do
    test "a network error, a 5xx and a 429 mark the error and tell nobody", %{
      owner: owner,
      uuid: uuid
    } do
      for how <- [:unreachable, 500, 503, 429] do
        recover(uuid)
        fail_refresh(uuid, how)

        assert status(uuid) == "error", "after #{inspect(how)}"
        assert notices(owner) == [], "after #{inspect(how)}"
      end
    end

    test "a 401 tells them, as a 400 does", %{owner: owner, uuid: uuid} do
      fail_refresh(uuid, 401)

      assert [_] = notices(owner)
    end

    test "a working connection with no refresh token tells them", %{owner: owner} do
      {:ok, %{uuid: uuid}} = Integrations.add_connection("google", "No refresh token")

      {:ok, _} =
        Integrations.save_setup(uuid, %{
          "client_id" => "client",
          "client_secret" => "secret",
          "access_token" => "old-token"
        })

      :ok = Integrations.record_validation(uuid, :ok)

      assert {:error, :no_refresh_token} = Integrations.refresh_access_token(uuid)

      assert [_] = notices(owner)
    end

    test "a refusal after errors that could have passed tells them, once", %{
      owner: owner,
      uuid: uuid
    } do
      fail_refresh(uuid, :unreachable)
      fail_refresh(uuid, 503)
      assert notices(owner) == []

      fail_refresh(uuid)
      assert [_] = notices(owner)

      fail_refresh(uuid, 503)
      fail_refresh(uuid)
      assert [_still_one] = notices(owner)
    end

    test "after a recovery, a passing error and a refusal tell them again", %{
      owner: owner,
      uuid: uuid
    } do
      fail_refresh(uuid)
      recover(uuid)
      fail_refresh(uuid, 503)
      fail_refresh(uuid)

      assert [_, _] = notices(owner)
    end

    test "a refusal after a failed Test tells them once, and again only after it worked", %{
      owner: owner,
      uuid: uuid
    } do
      :ok = Integrations.record_validation(uuid, {:error, "HTTP 401"})
      assert notices(owner) == []

      fail_refresh(uuid)
      assert [_] = notices(owner)

      fail_refresh(uuid)
      :ok = Integrations.record_validation(uuid, {:error, "HTTP 401"})
      fail_refresh(uuid)
      assert [_still_one] = notices(owner)

      recover(uuid)
      fail_refresh(uuid)
      assert [_, _] = notices(owner)
    end

    test "a Test that succeeds ends the break", %{owner: owner, uuid: uuid} do
      fail_refresh(uuid)

      :ok = Integrations.record_validation(uuid, :ok)
      assert alert_sent_at(uuid) == nil

      fail_refresh(uuid)
      assert [_, _] = notices(owner)
    end

    test "a Test that could check nothing does not end the break", %{owner: owner, uuid: uuid} do
      fail_refresh(uuid)

      :ok = Integrations.record_validation(uuid, :unverified)
      assert alert_sent_at(uuid)

      fail_refresh(uuid)
      assert [_still_one] = notices(owner)
    end

    test "connecting again ends the break", %{owner: owner, uuid: uuid} do
      fail_refresh(uuid)

      token_endpoint(:ok)
      {:ok, _} = Integrations.exchange_code(uuid, "code", "https://example.com/callback")
      assert alert_sent_at(uuid) == nil

      fail_refresh(uuid)
      assert [_, _] = notices(owner)
    end

    test "the connection keeps when they were told, and only when they were", %{uuid: uuid} do
      fail_refresh(uuid, 503)
      assert alert_sent_at(uuid) == nil

      fail_refresh(uuid)
      assert {:ok, _, 0} = DateTime.from_iso8601(alert_sent_at(uuid))
    end

    test "an API key connection has no sign-in to lose, so tells nobody", %{owner: owner} do
      {:ok, %{uuid: uuid}} = Integrations.add_connection("openrouter", "Key")
      {:ok, _} = Integrations.save_setup(uuid, %{"api_key" => "sk-test"})
      :ok = Integrations.record_validation(uuid, :ok)

      assert {:error, :no_refresh_token} = Integrations.refresh_access_token(uuid)

      assert status(uuid) == "connected"
      assert notices(owner) == []
      assert alert_sent_at(uuid) == nil
    end

    test "a connection that was never connected tells nobody", %{owner: owner} do
      {:ok, %{uuid: uuid}} = Integrations.add_connection("google", "Never connected")

      {:ok, _} =
        Integrations.save_setup(uuid, %{"client_id" => "client", "client_secret" => "secret"})

      assert {:error, :no_refresh_token} = Integrations.refresh_access_token(uuid)
      assert {:error, :no_refresh_token} = Integrations.refresh_access_token(uuid)

      assert notices(owner) == []
    end
  end

  describe "a request refused with no refresh token to renew" do
    test "tells them, once", %{owner: owner} do
      uuid = without_refresh_token("Drive without one")
      api_refuses()

      assert {:error, :unauthorized} = request(uuid)
      assert status(uuid) == "error"
      assert stored(uuid)["validation_status"] == "error: No refresh token"
      assert [_] = notices(owner)

      assert {:error, :unauthorized} = request(uuid)
      assert [_still_one] = notices(owner)
    end

    test "tells them when the connection is asked for by provider and name", %{owner: owner} do
      without_refresh_token("by-name")
      api_refuses()

      assert {:error, :unauthorized} = request("google:by-name")

      assert [_] = notices(owner)
    end

    test "tells them when the stored refresh token cannot be read", %{owner: owner, uuid: uuid} do
      row = Repo.one!(stored_row(uuid))
      unreadable = "enc:v1:" <> Base.encode64(:crypto.strong_rand_bytes(60))
      value_json = Map.put(row.value_json, "refresh_token", unreadable)
      Repo.update_all(stored_row(uuid), set: [value_json: value_json])
      api_refuses()

      assert {:error, :unauthorized} = request(uuid)

      assert [_] = notices(owner)
    end

    test "leaves a connection that never signed in as it was", %{owner: owner} do
      {:ok, %{uuid: uuid}} = Integrations.add_connection("google", "Never connected")

      {:ok, _} =
        Integrations.save_setup(uuid, %{"client_id" => "client", "client_secret" => "secret"})

      # A check that verified nothing leaves it "configured", which lets a
      # request out.
      :ok = Integrations.record_validation(uuid, :unverified)
      api_refuses()

      assert {:error, :unauthorized} = request(uuid)

      assert status(uuid) == "configured"
      assert notices(owner) == []
    end

    test "answers as ever when the refusal cannot be written", %{owner: owner} do
      uuid = without_refresh_token("Unwritable")
      break_error_writes()
      api_refuses()

      assert {:error, :unauthorized} = request(uuid)

      assert notices(owner) == []
    end

    test "says nothing of an API key", %{owner: owner} do
      {:ok, %{uuid: uuid}} = Integrations.add_connection("openrouter", "Key")
      {:ok, _} = Integrations.save_setup(uuid, %{"api_key" => "sk-test"})
      :ok = Integrations.record_validation(uuid, :ok)
      api_refuses()

      assert {:error, :unauthorized} = request(uuid)

      assert status(uuid) == "connected"
      assert notices(owner) == []
    end
  end

  describe "a refusal that is not news" do
    test "of a refresh token another refresh has replaced", %{owner: owner, uuid: uuid} do
      rotated_while_asked(uuid)

      assert {:error, {:refresh_failed, 400}} = Integrations.refresh_access_token(uuid)
      assert status(uuid) == "connected"
      assert notices(owner) == []
      assert alert_sent_at(uuid) == nil

      fail_refresh(uuid)
      assert [_] = notices(owner)
    end

    test "a refresh keeps a rename made while waiting for the provider", %{uuid: uuid} do
      Req.Test.stub(@stub, fn conn ->
        {:ok, _} = Integrations.rename_connection(uuid, "Renamed")
        Req.Test.json(conn, %{"access_token" => "fresh"})
      end)

      assert {:ok, "fresh"} = Integrations.refresh_access_token(uuid)
      assert stored(uuid)["name"] == "Renamed"
    end

    test "a late success cannot reconnect a disconnected account", %{uuid: uuid} do
      Req.Test.stub(@stub, fn conn ->
        :ok = Integrations.disconnect(uuid)
        Req.Test.json(conn, %{"access_token" => "late"})
      end)

      assert {:error, :connection_changed} = Integrations.refresh_access_token(uuid)
      assert status(uuid) == "disconnected"
      refute stored(uuid)["access_token"]
    end

    test "a late 401 without a refresh token cannot invalidate new credentials", %{owner: owner} do
      uuid = without_refresh_token("Reconnected")

      Req.Test.stub(@stub, fn conn ->
        {:ok, _} = Integrations.save_setup(uuid, %{"access_token" => "replaced"})
        :ok = Integrations.record_validation(uuid, :ok)
        conn |> Plug.Conn.put_status(401) |> Req.Test.json(%{})
      end)

      assert {:error, :unauthorized} = request(uuid)
      assert status(uuid) == "connected"
      assert notices(owner) == []
    end

    test "two refreshes of one expired token both answer with the stored token", %{uuid: uuid} do
      # Both were sent the same credentials and the provider answered both.
      # The one that saves second finds the first one's token in the row.
      Req.Test.stub(@stub, fn conn ->
        Req.Test.stub(@stub, &Req.Test.json(&1, %{"access_token" => "first"}))
        {:ok, "first"} = Integrations.refresh_access_token(uuid)
        Req.Test.json(conn, %{"access_token" => "second"})
      end)

      assert {:ok, "first"} = Integrations.refresh_access_token(uuid)
      assert stored(uuid)["access_token"] == "first"
      assert status(uuid) == "connected"
    end

    test "a request whose refresh lost to another one is still sent", %{uuid: uuid} do
      asked = :counters.new(1, [])

      Req.Test.stub(@stub, fn conn ->
        case Plug.Conn.get_req_header(conn, "authorization") do
          ["Bearer first"] ->
            Req.Test.json(conn, %{"ok" => true})

          ["Bearer " <> _] ->
            conn |> Plug.Conn.put_status(401) |> Req.Test.json(%{})

          _ ->
            :counters.add(asked, 1, 1)

            if :counters.get(asked, 1) == 1 do
              {:ok, "first"} = Integrations.refresh_access_token(uuid)
              Req.Test.json(conn, %{"access_token" => "second"})
            else
              Req.Test.json(conn, %{"access_token" => "first"})
            end
        end
      end)

      assert {:ok, %{status: 200, body: %{"ok" => true}}} = request(uuid)
      assert stored(uuid)["access_token"] == "first"
    end

    test "a request by provider and name refreshes the same connection", %{uuid: uuid} do
      Req.Test.stub(@stub, fn conn ->
        case Plug.Conn.get_req_header(conn, "authorization") do
          ["Bearer old-token"] -> conn |> Plug.Conn.put_status(401) |> Req.Test.json(%{})
          ["Bearer new-token"] -> Req.Test.json(conn, %{"ok" => true})
          _ -> Req.Test.json(conn, %{"access_token" => "new-token"})
        end
      end)

      assert {:ok, %{body: %{"ok" => true}}} = request("google:Google Drive")
      assert status(uuid) == "connected"
    end

    test "when its status cannot be stored: the refresh answers as ever", %{
      owner: owner,
      uuid: uuid
    } do
      unsaveable(uuid)
      token_endpoint(:revoked)

      assert {:error, {:refresh_failed, 400}} = Integrations.refresh_access_token(uuid)
      assert notices(owner) == []
    end

    test "disconnecting a broken connection forgets that it was told", %{uuid: uuid} do
      fail_refresh(uuid)

      :ok = Integrations.disconnect(uuid)

      assert alert_sent_at(uuid) == nil
    end
  end

  describe "a refusal nobody can be told of is not marked as told" do
    test "while notifications are off", %{owner: owner, uuid: uuid} do
      {:ok, _} = Settings.update_setting("notifications_enabled", "false")
      fail_refresh(uuid)
      assert alert_sent_at(uuid) == nil

      {:ok, _} = Settings.update_setting("notifications_enabled", "true")
      fail_refresh(uuid)
      assert [_] = notices(owner)
      assert alert_sent_at(uuid)
    end

    test "with notifications off the row is not even claimed", %{uuid: uuid} do
      {:ok, _} = Settings.update_setting("notifications_enabled", "false")
      before = writes(uuid)

      fail_refresh(uuid)

      # The error status, and nothing taken and given back.
      assert writes(uuid) == before + 1
    end

    test "while every watcher has this kind switched off", %{uuid: uuid} do
      watcher = watcher()
      {:ok, muted} = Prefs.update(watcher, %{"integrations" => false})
      {:ok, _} = Watchers.put([watcher.uuid])
      fail_refresh(uuid)
      assert alert_sent_at(uuid) == nil

      {:ok, _} = Prefs.update(muted, %{"integrations" => true})
      fail_refresh(uuid)
      assert [_] = notices(watcher)
      assert alert_sent_at(uuid)
    end

    test "while there is nobody to tell", %{uuid: uuid} do
      role = Roles.get_role_by_name("Owner")
      Repo.delete_all(from(a in RoleAssignment, where: a.role_uuid == ^role.uuid))
      fail_refresh(uuid)
      assert alert_sent_at(uuid) == nil

      # With no Owner left, the next account becomes one.
      owner = user()
      fail_refresh(uuid)
      assert [_] = notices(owner)
    end
  end

  describe "who is told" do
    test "every Owner when nobody is chosen, and nobody else", %{owner: owner, uuid: uuid} do
      other = user()
      another_owner = second_owner()

      fail_refresh(uuid)

      assert [_] = notices(owner)
      assert [_] = notices(another_owner)
      assert notices(other) == []
    end

    test "the chosen watchers instead of the Owners", %{owner: owner, uuid: uuid} do
      watcher = watcher()
      {:ok, _} = Watchers.put([watcher.uuid])

      fail_refresh(uuid)

      assert [_] = notices(watcher)
      assert notices(owner) == []
    end

    test "a watcher who switched this kind of notification off is skipped", %{uuid: uuid} do
      muted = watcher()
      listening = watcher()
      {:ok, _} = Prefs.update(muted, %{"integrations" => false})
      {:ok, _} = Watchers.put([muted.uuid, listening.uuid])

      fail_refresh(uuid)

      assert notices(muted) == []
      assert [_] = notices(listening)
    end

    test "the Owners when every chosen watcher is deactivated", %{owner: owner, uuid: uuid} do
      watcher = watcher()
      {:ok, _} = Watchers.put([watcher.uuid])
      {:ok, _} = Auth.update_user_status(watcher, %{"is_active" => false})

      fail_refresh(uuid)

      assert [_] = notices(owner)
      assert notices(watcher) == []
    end

    test "the Owners when the chosen watcher may no longer manage integrations", %{
      owner: owner,
      uuid: uuid
    } do
      # Chosen while allowed; the notice would link to a page they cannot open.
      nobody = user()
      {:ok, _} = Watchers.put([nobody.uuid])

      fail_refresh(uuid)

      assert [_] = notices(owner)
      assert notices(nobody) == []
      assert Watchers.chosen_recipients() == []
    end

    test "a channel key lookup exiting does not cost a watcher their notice", %{uuid: uuid} do
      watchers = [watcher(), watcher(), watcher()]
      {:ok, _} = Watchers.put(Enum.map(watchers, & &1.uuid))
      fail_channel_lookup_once()

      log = capture_log(fn -> fail_refresh(uuid) end)
      assert log =~ "DeadChannel.key/0 failed"
      assert notice_counts(watchers) == [1, 1, 1]
      assert alert_sent_at(uuid)

      fail_refresh(uuid)
      assert notice_counts(watchers) == [1, 1, 1]
    end

    test "only those who were told are counted", %{uuid: uuid} do
      [muted | _] = watchers = [watcher(), watcher(), watcher()]
      {:ok, _} = Prefs.update(muted, %{"integrations" => false})
      {:ok, _} = Watchers.put(Enum.map(watchers, & &1.uuid))

      assert Watchers.notify_broken(uuid, "google", "Google Drive") == 2
      assert notice_counts(watchers) == [0, 1, 1]
    end

    test "each in their own language", %{uuid: uuid} do
      english = watcher()
      estonian = watcher()
      {:ok, estonian} = Auth.update_user_locale_preference(estonian, "et")
      {:ok, _} = Watchers.put([english.uuid, estonian.uuid])

      fail_refresh(uuid)

      assert [%{metadata: %{"notification_text" => en}}] = notices(english)
      assert [%{metadata: %{"notification_text" => et}}] = notices(estonian)
      assert en =~ "stopped working"
      assert et =~ "Google Drive"
      refute et =~ "stopped working"
      assert Gettext.get_locale(PhoenixKitWeb.Gettext) == "en"
    end
  end

  describe "the setting" do
    test "holds uuids once each, and refuses anything else" do
      one = user()

      assert {:ok, _} = Watchers.put([one.uuid, one.uuid])
      assert Watchers.chosen() == [one.uuid]

      assert {:error, :invalid_uuid} = Watchers.put([one.uuid, "nobody"])
      assert Watchers.chosen() == [one.uuid]
    end

    test "of another shape reads as nobody chosen" do
      {:ok, _} = Settings.update_json_setting("integration_alert_watchers", %{"uuids" => [42]})

      assert Watchers.chosen() == []
    end

    test "is not taken for a connection", %{owner: owner} do
      before = Integrations.list_integrations()
      {:ok, _} = Watchers.put([owner.uuid])

      assert Integrations.list_integrations() == before
    end

    test "loses a user who is deleted", %{owner: owner} do
      leaving = user()
      staying = user()
      {:ok, _} = Watchers.put([leaving.uuid, staying.uuid])

      assert {:ok, _} = Auth.delete_user(leaving, %{current_user: owner})

      assert Watchers.chosen() == [staying.uuid]
    end

    test "removing someone who is not in it writes nothing" do
      assert {:ok, :unchanged} = Watchers.remove(Ecto.UUID.generate())
      assert Settings.get_json_setting("integration_alert_watchers") == nil
    end

    test "candidates are the Owners, who may manage integrations, and the chosen", %{
      owner: owner
    } do
      manager = user()
      {:ok, _} = Roles.assign_role(manager, "Admin")
      admin_role = Roles.get_role_by_name("Admin")
      {:ok, _} = Permissions.grant_permission(admin_role.uuid, "integrations_system")
      chosen = user()
      {:ok, _} = Watchers.put([chosen.uuid])
      stranger = user()

      uuids = Enum.map(Watchers.candidates(), & &1.uuid)

      assert owner.uuid in uuids
      assert manager.uuid in uuids
      assert chosen.uuid in uuids
      refute stranger.uuid in uuids
    end
  end
end
