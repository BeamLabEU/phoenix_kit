defmodule PhoenixKit.API.OAuth.ActorConnectionTest do
  @moduledoc """
  `PhoenixKit.API.Actor` says which connected application a call came through
  (`oauth_grant_uuid`, `oauth_client_uuid`), wherever an actor is built from a hidden key, and
  says nothing for every other caller.
  """
  use PhoenixKit.DataCase, async: false

  import PhoenixKit.API.KeyTestSupport
  import PhoenixKit.API.OAuthTestSupport

  alias PhoenixKit.API.Actor
  alias PhoenixKit.API.Confirm
  alias PhoenixKit.API.Keys
  alias PhoenixKit.API.Keys.Key
  alias PhoenixKit.API.OAuth.Tokens

  setup do
    register_fake_module!()
    start_key_cache!()
    {user, _role, scope} = oauth_holder(["media", "media.manage"])
    %{user: user, scope: scope, seed: seed_grant!(scope)}
  end

  test "a call with an access token carries its grant and its client", %{seed: seed} do
    assert {:ok, %Actor{kind: :key} = actor} = Tokens.verify(seed.access, "203.0.113.9")

    assert actor.oauth_grant_uuid == seed.grant.uuid
    assert actor.oauth_client_uuid == seed.client.uuid
  end

  test "a grant still waiting for approval names its connection too", %{scope: scope} do
    seed = seed_grant!(scope, approved?: false)

    assert {:ok, %Actor{} = actor} = Tokens.verify(seed.access, nil)

    assert actor.awaiting_approval
    assert actor.oauth_grant_uuid == seed.grant.uuid
    assert actor.oauth_client_uuid == seed.client.uuid
  end

  test "two connections of one person are told apart", %{scope: scope, seed: seed} do
    other = seed_grant!(scope)

    assert {:ok, first} = Tokens.verify(seed.access, nil)
    assert {:ok, second} = Tokens.verify(other.access, nil)

    assert first.user_uuid == second.user_uuid
    assert first.oauth_client_uuid == seed.client.uuid
    assert second.oauth_client_uuid == other.client.uuid
  end

  test "so does the actor an approved operation runs under later", %{seed: seed} do
    assert {:ok, %Actor{} = actor} = Confirm.live_actor(seed.key.uuid)

    assert actor.oauth_grant_uuid == seed.grant.uuid
    assert actor.oauth_client_uuid == seed.client.uuid
  end

  test "a grant that cannot be found leaves the key's own uuid and no client", %{seed: seed} do
    gone = Ecto.UUID.generate()

    {1, _} =
      Repo.update_all(from(k in Key, where: k.uuid == ^seed.key.uuid),
        set: [oauth_grant_uuid: gone]
      )

    assert {:ok, %Actor{} = actor} = Confirm.live_actor(seed.key.uuid)

    assert actor.oauth_grant_uuid == gone
    assert actor.oauth_client_uuid == nil
    assert actor.awaiting_approval
  end

  test "an ordinary key of the same person has neither, now or later", %{scope: scope} do
    {:ok, key, token} =
      Keys.create_personal_key(
        scope,
        %{
          name: "mine",
          scopes: [read_scope()],
          expires_at: DateTime.add(DateTime.utc_now(), 86_400, :second)
        },
        impersonated: false
      )

    assert {:ok, verified} = Keys.verify(token, nil)
    assert {:ok, live} = Confirm.live_actor(key.uuid)

    for actor <- [verified, live] do
      assert %Actor{kind: :key, oauth_grant_uuid: nil, oauth_client_uuid: nil} = actor
    end
  end
end
