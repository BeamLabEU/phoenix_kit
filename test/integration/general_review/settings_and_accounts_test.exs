defmodule PhoenixKit.Integration.GeneralReview.SettingsAndAccountsTest do
  @moduledoc """
  Context-level fixes from the 2026-12-25 general review: cached settings with
  a NULL value, switching one OAuth provider off, admin notes edited from a
  stale page, invitations whose address differs only in case, the invite-only
  janitor and API service users, activity ids from a URL, and the files core
  itself references.
  """
  use PhoenixKit.DataCase, async: false

  import Ecto.Query

  alias PhoenixKit.Activity
  alias PhoenixKit.Modules.Storage
  alias PhoenixKit.Modules.Storage.Folder
  alias PhoenixKit.Modules.Storage.VariantSets
  alias PhoenixKit.Settings
  alias PhoenixKit.Test.ManagedOrganizationFixtures, as: Fixtures
  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Users.Auth.User
  alias PhoenixKit.Users.Invitations
  alias PhoenixKit.Users.Referrals
  alias PhoenixKit.Workers.OAuthConfigLoader

  defp register(attrs \\ %{}) do
    email = "general-#{System.unique_integer([:positive])}@example.com"

    {:ok, user} =
      Auth.register_user(Map.merge(%{email: email, password: "ValidPassword123!"}, attrs))

    user
  end

  describe "a setting whose value is NULL" do
    setup do
      # A running cache, or every read takes the uncached fallback and the
      # second read below is not a cache hit at all.
      start_supervised!({PhoenixKit.Cache.Registry, []})
      start_supervised!({PhoenixKit.Cache, name: :settings})
      :ok
    end

    test "reads as the default on a cache hit too, not only on the miss" do
      key = "general_review_null_#{System.unique_integer([:positive])}"
      {:ok, _} = Settings.update_setting(key, "7")
      # A blank value on an existing row is stored as NULL.
      {:ok, _} = Settings.update_setting(key, "")

      assert Repo.one(from(s in "phoenix_kit_settings", where: s.key == ^key, select: s.value)) ==
               nil

      assert Settings.get_setting_cached(key, "0") == "0"
      assert Settings.get_setting_cached(key, "0") == "0"
    end

    test "has no JSON either, and says so with the default on every read" do
      key = "general_review_null_json_#{System.unique_integer([:positive])}"
      {:ok, _} = Settings.update_setting(key, "7")
      {:ok, _} = Settings.update_setting(key, "")

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          assert Settings.get_json_setting_cached(key, %{"a" => 1}) == %{"a" => 1}
          assert Settings.get_json_setting_cached(key, %{"a" => 1}) == %{"a" => 1}
        end)

      refute log =~ "CaseClauseError"
    end
  end

  describe "an OAuth provider with stored credentials" do
    test "stays off when it is saved switched off" do
      {:ok, _} = Settings.update_setting("oauth_google_enabled", "true")

      # What the Authorization form posts: the unticked box is "false", and
      # the hidden credential fields still carry their stored values.
      params =
        Map.merge(Settings.get_defaults(), %{
          "oauth_google_enabled" => "false",
          "oauth_google_client_id" => "client-id",
          "oauth_google_client_secret" => "client-secret"
        })

      assert {:ok, _} = Settings.update_settings(params)
      assert Settings.get_setting("oauth_google_enabled") == "false"
    end

    test "is still switched on by a save that says nothing about the switch" do
      params =
        Settings.get_defaults()
        |> Map.delete("oauth_github_enabled")
        |> Map.merge(%{
          "oauth_github_client_id" => "client-id",
          "oauth_github_client_secret" => "client-secret"
        })

      assert {:ok, _} = Settings.update_settings(params)
      assert Settings.get_setting("oauth_github_enabled") == "true"
    end
  end

  describe "a settings save with one key that cannot be written" do
    test "writes none of the keys" do
      {:ok, _} = Settings.update_setting("allow_registration", "true")

      # "allow_registration" sorts before the failing key, so a save that
      # wrote key by key would already have committed it.
      params =
        Map.merge(Settings.get_defaults(), %{
          "allow_registration" => "false",
          "oauth_google_client_id" => String.duplicate("a", 1_100)
        })

      assert {:error, _} = Settings.update_settings(params)
      assert Settings.get_setting("allow_registration") == "true"
    end
  end

  describe "a deleted setting" do
    test "leaves a history entry naming who removed it, and a second delete finds nothing" do
      actor = register()
      key = "general_review_deleted_#{System.unique_integer([:positive])}"
      {:ok, _} = Settings.update_setting(key, "kept value")

      assert {:ok, _} = Settings.delete_setting(key, actor_uuid: actor.uuid, source: "settings")
      assert {:error, :not_found} = Settings.delete_setting(key)

      entry =
        Repo.one(
          from(e in Activity.Entry,
            where:
              e.action == "setting.changed" and fragment("?->>'key' = ?", e.metadata, ^key) and
                fragment("(?->>'deleted')::boolean", e.metadata),
            limit: 1
          )
        )

      assert entry.actor_uuid == actor.uuid
      assert entry.metadata["from"] == "kept value"
      assert entry.metadata["to"] == nil
      assert Settings.History.value_at(key, DateTime.utc_now()) == nil
    end
  end

  describe "an admin note deleted elsewhere" do
    setup do
      {_actor, admin} = Fixtures.admin_actor()
      user = register()
      {:ok, note} = Auth.create_admin_note(user, admin, %{"content" => "first"})
      {:ok, _} = Auth.delete_admin_note(note, admin)
      %{note: note, admin: admin}
    end

    test "deleting it again is not found, not a raise", %{note: note, admin: admin} do
      assert {:error, :not_found} = Auth.delete_admin_note(note, admin)
    end

    test "saving an edit of it is not found, not a raise", %{note: note, admin: admin} do
      assert {:error, :not_found} = Auth.update_admin_note(note, %{"content" => "edited"}, admin)
    end
  end

  test "an edited admin note is in the activity log" do
    {_actor, admin} = Fixtures.admin_actor()
    user = register()
    {:ok, note} = Auth.create_admin_note(user, admin, %{"content" => "first"})

    assert {:ok, updated} = Auth.update_admin_note(note, %{"content" => "second"}, admin)
    assert updated.content == "second"

    assert Repo.exists?(
             from(e in Activity.Entry,
               where:
                 e.action == "user.note_updated" and e.resource_uuid == ^user.uuid and
                   e.actor_uuid == ^admin.uuid
             )
           )
  end

  describe "list_pending_for_email/1" do
    test "finds an invitation whose address differs only in case" do
      org = register(%{account_type: "organization", organization_name: "Acme"})
      {_actor, inviter} = Fixtures.admin_actor()
      local = "Anna#{System.unique_integer([:positive])}"
      {:ok, _} = Auth.admin_confirm_user(register(%{email: "#{local}@Example.com"}))

      {:ok, invitation, _token} =
        Invitations.create_invitation(org, String.downcase("#{local}@example.com"), inviter)

      assert [found] = Invitations.list_pending_for_email("#{local}@Example.com")
      assert found.uuid == invitation.uuid
    end
  end

  describe "the invite-only janitor" do
    test "never lists an API service user" do
      person = register()
      service = register()

      old =
        DateTime.utc_now() |> DateTime.add(-10 * 86_400, :second) |> DateTime.truncate(:second)

      Repo.update_all(from(u in User, where: u.uuid in ^[person.uuid, service.uuid]),
        set: [inserted_at: old]
      )

      Repo.update_all(from(u in User, where: u.uuid == ^service.uuid), set: [api_only: true])
      {:ok, _} = Settings.update_setting("referral_grandfather_existing", "false")

      uuids = Enum.map(Referrals.prune_candidates(5), & &1.uuid)

      assert person.uuid in uuids
      refute service.uuid in uuids
    end
  end

  describe "the OAuth config loader's reload" do
    test "builds its state, so a state without :reason is not a KeyError" do
      # After a failed start the state carries the reason; a reload that
      # works leaves a plain loaded state, and one that fails answers the
      # error (the strict map update used to raise on a loaded state).
      state = %{status: :not_loaded, reason: :repo_not_available}

      assert {:reply, reply, new_state} =
               OAuthConfigLoader.handle_call(:reload_config, self(), state)

      case reply do
        :ok -> assert new_state == %{status: :loaded}
        {:error, reason} -> assert new_state == %{status: :not_loaded, reason: reason}
      end

      assert {:reply, _reply, %{status: _}} =
               OAuthConfigLoader.handle_call(
                 :reload_config,
                 self(),
                 %{status: :loaded}
               )
    end
  end

  describe "Activity.get_entry/1" do
    test "is nil for an id that is not a uuid" do
      assert Activity.get_entry("not-a-uuid") == nil
      assert Activity.get_entry(Ecto.UUID.generate()) == nil
    end
  end

  describe "orphaned files" do
    defp make_file(owner_uuid) do
      checksum = "gr_#{System.unique_integer([:positive])}"

      {:ok, file} =
        Storage.create_file(%{
          original_file_name: "photo.jpg",
          file_name: "photo.jpg",
          mime_type: "image/jpeg",
          file_type: "image",
          ext: "jpg",
          file_checksum: checksum,
          user_file_checksum: "u_#{checksum}",
          size: 1234,
          status: "active",
          user_uuid: owner_uuid
        })

      file
    end

    test "a file named by one of core's file settings is in use" do
      owner = register()

      for key <- Storage.file_uuid_setting_keys() do
        file = make_file(owner.uuid)
        assert Storage.file_orphaned?(file.uuid), "#{key}: expected an orphan before the setting"

        {:ok, _} = Settings.update_setting(key, file.uuid)
        refute Storage.file_orphaned?(file.uuid), "#{key} names the file, so it is in use"
      end
    end

    test "the settings core knows as file references are the ones it defines" do
      assert Enum.sort(Storage.file_uuid_setting_keys()) ==
               Enum.sort(~w(site_icon_file_uuid auth_logo_file_uuid
                    auth_background_image_file_uuid auth_background_image_mobile_file_uuid))

      for key <- Storage.file_uuid_setting_keys() do
        assert Map.has_key?(Settings.get_defaults(), key), "#{key} is not a core setting"
      end
    end

    test "a folder's cover and logo, and a variant set's watermark logo, are in use" do
      owner = register()
      cover = make_file(owner.uuid)
      logo = make_file(owner.uuid)
      watermark = make_file(owner.uuid)

      {:ok, folder} =
        Storage.create_folder(%{name: "Covers #{System.unique_integer([:positive])}"})

      Repo.update_all(
        from(f in Folder, where: f.uuid == ^folder.uuid),
        set: [cover_file_uuid: cover.uuid, logo_file_uuid: logo.uuid]
      )

      # The Default set is seeded by the migrations. Written as the stored
      # JSON, which is what the orphan check reads.
      Repo.query!(
        "UPDATE phoenix_kit_variant_sets SET watermark = $1 WHERE uuid = $2",
        [
          %{"logo_file_uuid" => watermark.uuid},
          Ecto.UUID.dump!(VariantSets.default_uuid())
        ]
      )

      assert VariantSets.default_variant_set() != nil

      refute Storage.file_orphaned?(cover.uuid)
      refute Storage.file_orphaned?(logo.uuid)
      refute Storage.file_orphaned?(watermark.uuid)
      assert Storage.file_orphaned?(make_file(owner.uuid).uuid)
    end

    test "re-uploaded bytes that were trashed come back out of the trash" do
      file = make_file(register().uuid)
      {:ok, trashed} = Storage.trash_file(file)
      assert trashed.status == "trashed"

      revived = Storage.revive_duplicate(trashed)

      assert revived.uuid == file.uuid
      assert Storage.get_file(file.uuid).status != "trashed"
      # A row that is not trashed is handed back as it is.
      assert Storage.revive_duplicate(revived).uuid == file.uuid
    end
  end
end
