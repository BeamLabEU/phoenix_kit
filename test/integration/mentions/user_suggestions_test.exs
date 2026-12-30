defmodule PhoenixKit.Mentions.UserSuggestionsTest do
  @moduledoc """
  The `@` list's people (Max, 2026-11-25): a face, the name and the
  @username for everyone; the email only for a searcher who manages users
  (the person card's rule). The face is the person's picture by the rule
  of every face (`UserInfo.avatar_brief/2`), over their initials.
  """

  use PhoenixKitWeb.ConnCase, async: false

  alias PhoenixKit.Mentions
  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Users.Auth.Scope
  alias PhoenixKit.Users.Permissions
  alias PhoenixKit.Users.Roles

  setup do
    # The first account of a fresh database becomes Owner.
    _owner = create_admin_user()

    {anna, _} = create_admin_user("anna-#{System.unique_integer([:positive])}@example.com")

    {:ok, anna} =
      Auth.update_user_profile(anna, %{
        "first_name" => "Anna",
        "last_name" => "Kask",
        "username" => "anna_k#{System.unique_integer([:positive])}"
      })

    %{anna: anna}
  end

  defp row(results, uuid), do: Enum.find(results, &(&1.uuid == uuid))

  # Only the `User` role: no permission of their own.
  defp plain_user do
    {:ok, user} =
      Auth.register_user(%{
        email: "plain-#{System.unique_integer([:positive])}@example.com",
        password: "ValidPassword123!"
      })

    {:ok, user} = Auth.admin_confirm_user(user)
    Repo.get!(Auth.User, user.uuid)
  end

  # Reaches the admin area through one permission, not `users`.
  defp narrow_scope do
    {:ok, viewer} =
      Auth.register_user(%{
        email: "narrow-#{System.unique_integer([:positive])}@example.com",
        password: "ValidPassword123!"
      })

    {:ok, viewer} = Auth.admin_confirm_user(viewer)
    {:ok, role} = Roles.create_role(%{name: "Narrow #{System.unique_integer([:positive])}"})
    {:ok, _} = Permissions.grant_permission(role.uuid, "media")
    {:ok, _} = Roles.assign_role(viewer, role.name)
    Scope.for_user(Repo.get!(Auth.User, viewer.uuid))
  end

  test "a user manager sees the face, the name, the @username and the email", %{anna: anna} do
    {admin, _} = create_admin_user()
    scope = Scope.for_user(admin)

    r = row(Mentions.search(:user, "Anna", scope: scope, user_uuid: admin.uuid), anna.uuid)

    assert row(Mentions.search(:user, anna.email, scope: scope), anna.uuid)
    assert r.title == "Anna Kask"
    assert r.subtitle == "@#{anna.username} · #{anna.email}"
    assert r.avatar.initials == "AK"
    assert is_binary(r.avatar.gradient)
    # No stored picture: Gravatar (transparent when there is none, so the
    # initials show), as everywhere else the person is shown.
    assert r.avatar.url =~ "gravatar.com/avatar/"
    assert r.avatar.style == nil
  end

  test "anyone else sees the @username but never the email", %{anna: anna} do
    scope = narrow_scope()
    refute row(Mentions.search(:user, anna.email, scope: scope), anna.uuid)
    r = row(Mentions.search(:user, "Anna", scope: scope), anna.uuid)

    assert r.subtitle == "@#{anna.username}"
    assert is_nil(r.avatar.url)
    refute r.subtitle =~ "@example.com"
  end

  test "no scope at all shows no email either", %{anna: anna} do
    r = row(Mentions.search(:user, "Anna", []), anna.uuid)
    assert is_nil(r.avatar.url)
    refute (r.subtitle || "") =~ "@example.com"
  end

  describe "a list of the only people to offer" do
    setup do
      {boris, _} = create_admin_user()
      {admin, _} = create_admin_user()
      %{boris: boris, opts: [scope: Scope.for_user(admin), user_uuid: admin.uuid]}
    end

    test "nobody else is found, by an empty query or a typed one", ctx do
      only = [only: [ctx.anna.uuid]] ++ ctx.opts
      assert [%{uuid: uuid}] = Mentions.search(:user, "", only)
      assert uuid == ctx.anna.uuid
      assert row(Mentions.search(:user, ctx.boris.email, ctx.opts), ctx.boris.uuid)
      assert [] = Mentions.search(:user, ctx.boris.email, only)
    end

    test "an empty, broken or malformed list offers nobody", ctx do
      for only <- [[], nil, "all", ["not-a-uuid"]] do
        assert [] = Mentions.search(:user, "", [only: only] ++ ctx.opts)
      end

      assert [_ | _] = Mentions.search(:user, "", [only: :all] ++ ctx.opts)
    end

    test "`people` offers those listed whatever their roles, and nobody else", ctx do
      clerk = plain_user()
      people = [people: [clerk.uuid]] ++ ctx.opts

      assert [%{uuid: uuid}] = Mentions.search(:user, "", people)
      assert uuid == clerk.uuid
      assert [] = Mentions.search(:user, "Anna", people)

      # Without it, and under `only`, the admin-area rule stands.
      refute row(Mentions.search(:user, clerk.username, ctx.opts), clerk.uuid)
      assert [] = Mentions.search(:user, "", [only: [clerk.uuid]] ++ ctx.opts)

      # Both lists: those on both.
      both = [people: [clerk.uuid, ctx.anna.uuid], only: [ctx.anna.uuid]] ++ ctx.opts
      assert [%{title: "Anna Kask"}] = Mentions.search(:user, "", both)
    end

    test "`people` leaves out an account that is inactive, unconfirmed or API only", ctx do
      for change <- [%{is_active: false}, %{confirmed_at: nil}, %{api_only: true}] do
        user = plain_user() |> Ecto.Changeset.change(change) |> Repo.update!()
        assert [] = Mentions.search(:user, "", [people: [user.uuid]] ++ ctx.opts)
      end
    end

    test "a broken `people` list offers nobody", ctx do
      for people <- [[], nil, "all", ["not-a-uuid"]] do
        assert [] = Mentions.search(:user, "", [people: people] ++ ctx.opts)
      end
    end

    test "a component's answer holds to the list and to the kinds it offers", ctx do
      opts = [only: [ctx.anna.uuid], kinds: [:user]] ++ ctx.opts
      params = %{"kind" => "user", "query" => "", "seq" => 7}

      assert %{seq: 7, results: [%{token: token}]} = Mentions.Live.answer(params, opts)
      assert token == "@[user:#{ctx.anna.uuid}|Anna Kask]"
      assert %{results: []} = Mentions.Live.answer(%{params | "kind" => "resource"}, opts)
    end
  end
end
