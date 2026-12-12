defmodule PhoenixKit.Users.SessionLastUsedTest do
  @moduledoc """
  A session expires 60 days after its last use (`SessionValidity`, V239), not 60 days after
  sign-in: `Auth.touch_session_tokens/1` moves `last_used_at` forward, at most once a day, and
  never on a session that has already expired. `inserted_at` stays the sign-in.
  """
  use PhoenixKit.DataCase, async: false

  import Ecto.Query

  alias PhoenixKit.API.KeyTestSupport
  alias PhoenixKit.Settings
  alias PhoenixKit.Test.ManagedOrganizationFixtures, as: Fixtures
  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Users.Auth.{SessionValidity, UserToken}
  alias PhoenixKit.Users.Passkeys
  alias PhoenixKit.Users.Sessions
  alias PhoenixKitWeb.Users.MultiSession

  defp ago(seconds),
    do: DateTime.utc_now() |> DateTime.add(-seconds, :second) |> DateTime.truncate(:second)

  defp days_ago(days), do: ago(days * 86_400)

  defp row(token), do: Repo.get_by!(UserToken, token: token, context: "session")

  defp set!(token, fields) do
    {1, _} =
      Repo.update_all(from(t in UserToken, where: t.token == ^token and t.context == "session"),
        set: fields
      )

    :ok
  end

  # Time passing without use: the row's both times move back by `seconds`.
  defp pass_time!(token, seconds) do
    %{inserted_at: inserted_at, last_used_at: last_used_at} = row(token)

    set!(token,
      inserted_at: DateTime.add(inserted_at, -seconds, :second),
      last_used_at: DateTime.add(last_used_at, -seconds, :second)
    )
  end

  defp alive?(token), do: not is_nil(Auth.get_user_by_session_token(token))

  setup do
    user = KeyTestSupport.register_user!()
    %{user: user, token: Auth.generate_user_session_token(user)}
  end

  describe "a new session" do
    test "starts with its last use at its sign-in", %{token: token} do
      %{inserted_at: inserted_at, last_used_at: last_used_at} = row(token)
      assert last_used_at
      assert abs(DateTime.diff(last_used_at, inserted_at)) <= 1
    end
  end

  describe "the idle window" do
    test "a session used on day 59 is still valid on day 100", %{token: token} do
      set!(token, inserted_at: days_ago(59), last_used_at: days_ago(59))
      assert alive?(token)

      assert {:ok, [^token]} = Auth.touch_session_tokens([token])

      # Day 100: 41 more days, with no use in between.
      pass_time!(token, 41 * 86_400)
      assert DateTime.diff(DateTime.utc_now(), row(token).inserted_at, :day) >= 100
      assert alive?(token)
    end

    test "an unused session expires at day 60", %{token: token} do
      set!(token, inserted_at: ago(60 * 86_400 - 60), last_used_at: ago(60 * 86_400 - 60))
      assert alive?(token)

      set!(token, inserted_at: ago(60 * 86_400 + 1), last_used_at: ago(60 * 86_400 + 1))
      refute alive?(token)
      refute Auth.get_session_token_record(token)
    end

    test "a row without a last use (older code) counts from its sign-in", %{token: token} do
      set!(token, inserted_at: days_ago(30), last_used_at: nil)
      assert alive?(token)

      set!(token, inserted_at: days_ago(61), last_used_at: nil)
      refute alive?(token)
    end

    test "the validity period is defined once" do
      assert SessionValidity.days() == 60
      assert SessionValidity.seconds() == 60 * 86_400
      assert PhoenixKitWeb.Users.Auth.remember_me_max_age() == SessionValidity.seconds()
    end
  end

  describe "touch_session_tokens/1" do
    test "never revives an expired session", %{token: token} do
      old = days_ago(61)
      set!(token, inserted_at: old, last_used_at: old)

      assert {:ok, []} = Auth.touch_session_tokens([token])
      assert row(token).last_used_at == old
      refute alive?(token)
    end

    test "writes a row at most once a day", %{token: token} do
      two_days_ago = days_ago(2)
      set!(token, last_used_at: two_days_ago)

      assert {:ok, [^token]} = Auth.touch_session_tokens([token])
      first = row(token).last_used_at
      assert DateTime.compare(first, two_days_ago) == :gt

      # A second use inside the window writes nothing.
      assert {:ok, []} = Auth.touch_session_tokens([token])
      assert row(token).last_used_at == first

      # Nor does one just short of a day.
      set!(token, last_used_at: ago(SessionValidity.touch_interval_seconds() - 60))
      assert {:ok, []} = Auth.touch_session_tokens([token])
    end

    test "keeps inserted_at, the sign-in", %{token: token} do
      signed_in = days_ago(10)
      set!(token, inserted_at: signed_in, last_used_at: signed_in)

      assert {:ok, [^token]} = Auth.touch_session_tokens([token])
      assert row(token).inserted_at == signed_in
    end

    test "touches only the sessions it is given", %{user: user, token: token} do
      other = Auth.generate_user_session_token(user)
      two_days_ago = days_ago(2)
      set!(token, last_used_at: two_days_ago)
      set!(other, last_used_at: two_days_ago)

      assert {:ok, [^token]} = Auth.touch_session_tokens([token, nil, token])
      assert row(other).last_used_at == two_days_ago
    end

    test "nothing to touch is no query" do
      assert {:ok, []} = Auth.touch_session_tokens([])
      assert {:ok, []} = Auth.touch_session_tokens([nil])
    end

    test "an acting session renews the person's session it is bound to" do
      s = Fixtures.acting_session()
      set!(s.root_token, last_used_at: days_ago(59), inserted_at: days_ago(59))
      set!(s.token, last_used_at: days_ago(3))

      assert {:ok, refreshed} = Auth.touch_session_tokens([s.token])
      assert Enum.sort(refreshed) == Enum.sort([s.token, s.root_token])

      # The root would have expired at day 60 and taken the organization's session with it.
      pass_time!(s.root_token, 5 * 86_400)
      pass_time!(s.token, 5 * 86_400)
      assert Auth.get_user_by_session_token(s.token).uuid == s.organization.uuid
    end

    test "an expired acting session cannot renew the person's session" do
      s = Fixtures.acting_session()
      set!(s.root_token, inserted_at: days_ago(62), last_used_at: days_ago(59))
      set!(s.token, inserted_at: days_ago(61), last_used_at: days_ago(61))

      assert {:ok, []} = Auth.touch_session_tokens([s.token])
      pass_time!(s.root_token, 2 * 86_400)
      refute alive?(s.root_token)
    end

    test "an acting session dies with an unused person's session" do
      s = Fixtures.acting_session()
      set!(s.root_token, last_used_at: days_ago(61), inserted_at: days_ago(61))

      assert {:ok, refreshed} = Auth.touch_session_tokens([s.token])
      refute s.root_token in refreshed
      refute Auth.get_user_by_session_token(s.token)
    end
  end

  describe "MultiSession.tokens_in_use/1" do
    test "is the active account and the stack's root" do
      assert MultiSession.tokens_in_use(%{
               "user_token" => "b",
               "pk_session_accounts" => ~w(a b c)
             }) ==
               ~w(b a)

      assert MultiSession.tokens_in_use(%{"user_token" => "a", "pk_session_accounts" => ~w(a b)}) ==
               ~w(a)

      assert MultiSession.tokens_in_use(%{"user_token" => "a"}) == ~w(a)
      assert MultiSession.tokens_in_use(%{}) == []
    end
  end

  describe "the passkey window" do
    setup do
      {:ok, _} = Settings.update_setting("passkey_login_enabled", "true")
      on_exit(fn -> Settings.update_setting("passkey_login_enabled", "false") end)
    end

    test "still reads the sign-in: an old sign-in used a minute ago is stale", %{
      user: user,
      token: token
    } do
      signed_in = ago((Passkeys.fresh_session_minutes() + 30) * 60)
      set!(token, inserted_at: signed_in, last_used_at: ago(60))

      assert {:error, :stale_session} =
               Passkeys.check_may_add(user, impersonated: false, session_token: token)

      set!(token, last_used_at: days_ago(2))
      assert {:ok, [^token]} = Auth.touch_session_tokens([token])

      assert {:error, :stale_session} =
               Passkeys.check_may_add(user, impersonated: false, session_token: token)
    end
  end

  describe "the sessions lists" do
    test "show the sign-in as created, the last use, and the expiry from the last use", %{
      user: user,
      token: token
    } do
      signed_in = days_ago(80)
      used = days_ago(5)
      set!(token, inserted_at: signed_in, last_used_at: used)

      [session] = Sessions.list_user_sessions(user)
      assert session.created_at == signed_in
      assert session.last_used_at == used
      assert DateTime.diff(session.expires_at, used, :day) == 60
      assert session.age_in_days == 80
      refute session.is_expired

      assert Sessions.get_session_info(session.token_uuid).last_used_at == used
      assert [device_session] = Sessions.list_user_device_sessions(user, token)
      assert device_session.last_used_at == used
      assert device_session.last_active == used
    end

    test "count an old sign-in in use as active, and an unused one as expired", %{
      user: user,
      token: token
    } do
      stale = Auth.generate_user_session_token(user)
      set!(token, inserted_at: days_ago(80), last_used_at: days_ago(5))
      set!(stale, inserted_at: days_ago(61), last_used_at: days_ago(61))

      active = Sessions.list_active_sessions(:active) |> Enum.map(& &1.token_uuid)
      expired = Sessions.list_active_sessions(:expired) |> Enum.map(& &1.token_uuid)

      assert row(token).uuid in active
      refute row(stale).uuid in active
      assert row(stale).uuid in expired
    end
  end
end
