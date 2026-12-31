defmodule PhoenixKit.Integration.Mentions.HandlerVisibilityTest do
  @moduledoc """
  Core's own comment resource handlers ("file", "user", "integration")
  answer `visible_resource_uuids/2`, so a mention in a comment on one of
  them reaches only people who may open it, and only they get the quote.
  Without the callback core could not tell: everyone mentioned was pinged
  (bell and email), and nobody was ever quoted.
  """
  use PhoenixKit.DataCase, async: false

  @moduletag :capture_log

  import Ecto.Query

  alias PhoenixKit.Activity.Entry
  alias PhoenixKit.Annotations
  alias PhoenixKit.Integrations
  alias PhoenixKit.Integrations.ResourceLinks, as: IntegrationLinks
  alias PhoenixKit.Mentions
  alias PhoenixKit.Modules.Storage.File, as: StorageFile
  alias PhoenixKit.Modules.Storage.Library
  alias PhoenixKit.Settings
  alias PhoenixKit.Users.{Auth, CommentResources, Permissions, Roles}

  defp user_with(keys) do
    {:ok, user} =
      Auth.register_user(%{
        email: "vis_#{System.unique_integer([:positive])}@example.com",
        password: "ValidPassword123!"
      })

    if keys != [] do
      {:ok, role} = Roles.create_role(%{name: "Vis #{System.unique_integer([:positive])}"})
      for key <- keys, do: {:ok, _} = Permissions.grant_permission(role.uuid, key)
      {:ok, _} = Roles.assign_role(user, role.name)
    end

    user
  end

  defp grant!(role, key), do: {:ok, _} = Permissions.grant_permission(role.uuid, key)

  defp file!(owner, attrs \\ %{}) do
    n = System.unique_integer([:positive])

    Repo.insert!(
      struct(
        %StorageFile{
          original_file_name: "f_#{n}.jpg",
          file_name: "f_#{n}.jpg",
          mime_type: "image/jpeg",
          file_type: "image",
          ext: "jpg",
          file_checksum: "sha256:vis-#{n}",
          user_file_checksum: "user-sha256:vis-#{n}",
          size: 10,
          status: "active",
          user_uuid: owner.uuid
        },
        attrs
      )
    )
  end

  defp seen(mod, uuids, user), do: mod.visible_resource_uuids(uuids, user_uuid: user.uuid)

  describe "file" do
    test "media.view_all sees everyone's files; media alone only its own uploads" do
      uploader = user_with(["media"])
      file = file!(uploader)

      assert seen(Annotations, [file.uuid], uploader) == [file.uuid]
      assert seen(Annotations, [file.uuid], user_with(["media", "media.view_all"])) == [file.uuid]
      assert seen(Annotations, [file.uuid], user_with(["media"])) == []
    end

    test "no media key, no file — not even one's own upload" do
      user = user_with([])
      assert seen(Annotations, [file!(user).uuid], user) == []
    end

    test "a system-managed file is never shown" do
      viewer = user_with(["media", "media.view_all"])
      file = file!(viewer, %{system_managed: true})
      assert seen(Annotations, [file.uuid], viewer) == []
    end

    test "a file in a public user library is visible to its owner without admin media access" do
      owner = user_with([])
      n = System.unique_integer([:positive])

      library =
        Repo.insert!(%Library{
          name: "Public #{n}",
          slug: "public-#{n}",
          key_prefix: "pub_#{n}",
          kind: "user",
          visibility: "site",
          owner_uuid: owner.uuid
        })

      file = file!(owner, %{library_uuid: library.uuid})
      assert seen(Annotations, [file.uuid], owner) == [file.uuid]
    end
  end

  test "user: only holders of the users key" do
    person = user_with([])

    assert seen(CommentResources, [person.uuid], user_with(["users"])) == [person.uuid]
    assert seen(CommentResources, [person.uuid], user_with([])) == []
  end

  test "integration: site connections, for holders of integrations_system" do
    {:ok, %{uuid: uuid}} =
      Integrations.add_connection("openrouter", "vis-#{System.unique_integer([:positive])}")

    admin = user_with(["integrations_system"])
    assert seen(IntegrationLinks, [uuid], admin) == [uuid]
    assert seen(IntegrationLinks, ["not-a-uuid", uuid], admin) == [uuid]
    assert seen(IntegrationLinks, [uuid], user_with(["integrations"])) == []
  end

  test "no person or an unknown one sees nothing" do
    file = file!(user_with(["media"]))

    for mod <- [Annotations, CommentResources, IntegrationLinks] do
      assert mod.visible_resource_uuids([file.uuid], []) == []
      assert mod.visible_resource_uuids([file.uuid], user_uuid: Ecto.UUID.generate()) == []
    end
  end

  test "a person is judged on every role they hold, not on their default one" do
    {:ok, _} = Settings.update_boolean_setting("role_switcher_enabled", true)
    file = file!(user_with([]))

    # Either order of the two roles: only one of them is the default.
    for keys <- [["media", "media.view_all"], ["users"]] do
      viewer = user_with(keys)
      {:ok, other} = Roles.create_role(%{name: "Vis #{System.unique_integer([:positive])}"})
      for key <- ["media", "media.view_all", "users"] -- keys, do: grant!(other, key)
      {:ok, _} = Roles.assign_role(viewer, other.name)

      assert seen(Annotations, [file.uuid], viewer) == [file.uuid]
      assert seen(CommentResources, [viewer.uuid], viewer) == [viewer.uuid]
    end
  end

  test "a deactivated account sees nothing" do
    viewer = user_with(["media", "media.view_all"])
    file = file!(viewer)
    assert seen(Annotations, [file.uuid], viewer) == [file.uuid]

    viewer |> Ecto.Changeset.change(is_active: false) |> Repo.update!()
    assert seen(Annotations, [file.uuid], viewer) == []
  end

  describe "a mention in a comment on a file" do
    defp ping(author, target, file) do
      comment = Ecto.UUID.generate()
      text = "Look @[user:#{target.uuid}|Ada]"

      {:ok, new} =
        Mentions.sync("comment", comment, text, field: "content", actor_uuid: author.uuid)

      Mentions.notify(new, source_type: "file", source_uuid: file.uuid, preview: text)
    end

    defp pings(user) do
      from(e in Entry, where: e.action == "mention.created" and e.target_uuid == ^user.uuid)
      |> Repo.all()
    end

    test "reaches someone who may open the file, with the quote; not someone who may not" do
      author = user_with(["media", "media.view_all"])
      file = file!(author)
      reader = user_with(["media", "media.view_all"])
      outsider = user_with([])

      ping(author, reader, file)
      ping(author, outsider, file)

      assert [%{metadata: meta}] = pings(reader)
      assert meta["preview"] =~ "Look"
      assert pings(outsider) == []
    end
  end
end
