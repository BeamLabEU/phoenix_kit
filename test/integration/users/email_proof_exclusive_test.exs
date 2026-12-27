defmodule PhoenixKit.Integration.Users.EmailProofExclusiveTest do
  @moduledoc """
  The `"exclusive"` mark of `users.email_proof`: it may be true only when nobody but the
  holder of the address can still sign into the account. Every act that sets it is run
  against an account somebody else holds a way into, one of each kind.
  """
  use PhoenixKitWeb.ConnCase, async: true

  alias PhoenixKit.Activity.Entry
  alias PhoenixKit.Admin.Events
  alias PhoenixKit.API.Keys
  alias PhoenixKit.API.Keys.Key
  alias PhoenixKit.API.Keys.Token
  alias PhoenixKit.Test.ManagedOrganizationFixtures, as: Orgs
  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Users.Auth.Passkey
  alias PhoenixKit.Users.Auth.User
  alias PhoenixKit.Users.Auth.UserToken
  alias PhoenixKit.Users.MagicLink
  alias PhoenixKit.Users.MagicLinkRegistration
  alias PhoenixKit.Users.OAuth
  alias PhoenixKit.Users.OAuthProvider
  alias PhoenixKit.Utils.Routes

  @stranger_password "StrangerPassword123!"
  @new_password "BrandNewPassword456!"

  defp unique_email, do: "excl_#{System.unique_integer([:positive])}@example.com"
  defp unique, do: "#{System.unique_integer([:positive])}"
  defp reload(user), do: Repo.get!(User, user.uuid)
  defp proof(user), do: user |> reload() |> Auth.email_proof()
  defp proven?(user, opts \\ []), do: user |> reload() |> Auth.email_proven?(opts)

  defp register(email \\ unique_email()) do
    {:ok, user} = Auth.register_user(%{email: email, password: @stranger_password})
    user
  end

  defp operator_confirmed(email \\ unique_email()) do
    {:ok, user} = email |> register() |> Auth.admin_confirm_user()
    user
  end

  defp magic_in(user) do
    {:ok, _user, token} = MagicLink.generate_magic_link(reload(user).email)
    {:ok, signed_in} = MagicLink.verify_magic_link(token)
    signed_in
  end

  defp email_token(user, context, sent_to \\ nil) do
    {token, row} = UserToken.build_email_token(%{user | email: sent_to || user.email}, context)
    Repo.insert!(row)
    token
  end

  defp reset(user, opts \\ [proves_address: true]) do
    Auth.reset_user_password(
      user,
      %{password: @new_password, password_confirmation: @new_password},
      opts
    )
  end

  defp google(email, uid \\ nil) do
    %Ueberauth.Auth{
      provider: :google,
      uid: uid || "g" <> unique(),
      info: %Ueberauth.Auth.Info{email: email, first_name: "Test", last_name: "User"},
      credentials: %Ueberauth.Auth.Credentials{token: "at"},
      extra: %Ueberauth.Auth.Extra{
        raw_info: %{token: "t", user: %{"email" => email, "email_verified" => true}}
      }
    }
  end

  # ── The ways in ────────────────────────────────────────────────────

  defp add_door(user, :session) do
    {:session, Auth.generate_user_session_token(user)}
  end

  defp add_door(user, :passkey) do
    %{
      user_uuid: user.uuid,
      credential_id: :crypto.strong_rand_bytes(16),
      public_key: :crypto.strong_rand_bytes(32),
      rp_id: "localhost",
      name: "Key " <> unique()
    }
    |> Passkey.create_changeset()
    |> Repo.insert!()

    {:passkey, nil}
  end

  defp add_door(user, :oauth_link) do
    uid = "stranger" <> unique()

    %OAuthProvider{}
    |> OAuthProvider.changeset(%{user_uuid: user.uuid, provider: "github", provider_uid: uid})
    |> Repo.insert!()

    {:oauth_link, uid}
  end

  defp add_door(user, kind) when kind in [:personal_key, :own_key] do
    {prefix, _token, secret_hash} = Token.generate()

    key =
      Repo.insert!(%Key{
        name: "Key " <> unique(),
        prefix: prefix,
        secret_hash: secret_hash,
        scopes: [],
        personal: kind == :personal_key,
        user_uuid: user.uuid,
        created_by_uuid: user.uuid
      })

    {kind, key.uuid}
  end

  defp add_door(user, :linked_chat) do
    {:ok, _} =
      Auth.merge_user_custom_fields(user, %{
        "notification_channel:telegram" => %{"site_chat_id" => "100" <> unique()}
      })

    {:linked_chat, nil}
  end

  defp open?(user, {:session, token}),
    do: match?(%User{uuid: uuid} when uuid == user.uuid, Auth.get_user_by_session_token(token))

  defp open?(user, {:passkey, _}),
    do: Repo.exists?(from(p in Passkey, where: p.user_uuid == ^user.uuid))

  defp open?(_user, {:oauth_link, uid}),
    do: Repo.exists?(from(p in OAuthProvider, where: p.provider_uid == ^uid))

  defp open?(_user, {kind, uuid}) when kind in [:personal_key, :own_key],
    do: is_nil(Repo.get!(Key, uuid).revoked_at)

  defp open?(user, {:linked_chat, _}),
    do:
      get_in(reload(user).custom_fields, ["notification_channel:telegram", "site_chat_id"]) != nil

  defp open?(user, {:password, _}),
    do:
      match?(
        {:ok, %User{}},
        Auth.get_user_by_email_and_password(reload(user).email, @stranger_password)
      )

  # What a rotation ends. A key in the account's own name (`:own_key`) is not among them.
  @every_door [:session, :passkey, :oauth_link, :personal_key, :linked_chat]

  # An account with every way in open: the stranger's password and one of each other kind.
  defp with_doors(user, kinds \\ @every_door) do
    doors = [{:password, nil} | Enum.map(kinds, &add_door(user, &1))]
    assert Enum.filter(doors, &open?(user, &1)) == doors
    doors
  end

  defp still_open(user, doors), do: for({kind, _} = door <- doors, open?(user, door), do: kind)

  setup do
    # The first account of an empty site is its Owner; spend that on a seed.
    operator_confirmed()
    :ok
  end

  describe "an act that sets exclusive closes every way in" do
    test "an unconfirmed account confirmed by a magic link" do
      user = register()
      doors = with_doors(user)

      magic_in(user)

      assert still_open(user, doors) == []
      assert %{method: "magic_link", exclusive: true} = proof(user)
      assert proven?(user)
    end

    test "an unconfirmed account confirmed by an OAuth sign-in: only that sign-in's link is left" do
      user = register()
      doors = with_doors(user)
      Events.subscribe_to_users()

      assert {:ok, _} = OAuth.handle_oauth_callback(google(user.email))

      assert still_open(user, doors) == []

      assert [%{provider: "google"}] =
               Repo.all(from(p in OAuthProvider, where: p.user_uuid == ^user.uuid))

      assert %{method: "oauth", exclusive: true} = proof(user)
      assert proven?(user)

      uuid = user.uuid
      assert_receive {:email_proven, %{uuid: ^uuid}, %{method: "oauth"}}
      refute_receive {:email_proven, %{uuid: ^uuid}, _}
    end

    test "reset_credentials: true on a confirmed account" do
      user = operator_confirmed()
      doors = with_doors(user)

      assert {:ok, returned} =
               Auth.confirm_user_from_external_proof(reload(user), reset_credentials: true)

      assert still_open(user, doors) == []
      assert %{method: "external_proof", exclusive: true} = proof(user)
      assert returned.email_proof == reload(user).email_proof
      assert proven?(user)
    end

    test "a key in the account's own name is kept, and then the proof is not exclusive" do
      for user <- [register(), operator_confirmed()] do
        doors = with_doors(user, [:own_key, :personal_key])

        assert {:ok, _} =
                 Auth.confirm_user_from_external_proof(reload(user), reset_credentials: true)

        assert still_open(user, doors) == [:own_key]
        assert %{method: "external_proof", exclusive: false} = proof(user)
        refute proven?(user)
      end
    end

    test "reset_credentials: true with method: nil ends every way in and records nothing" do
      user = operator_confirmed()
      doors = with_doors(user)

      assert {:ok, _} =
               Auth.confirm_user_from_external_proof(reload(user),
                 reset_credentials: true,
                 method: nil
               )

      assert still_open(user, doors) == []
      assert proof(user) == nil
    end

    test "a mailed password reset, when it leaves no other way in" do
      user = operator_confirmed()
      doors = with_doors(user, [:session, :linked_chat])

      assert {:ok, returned} = reset(user)

      assert still_open(user, doors) == []
      assert %{method: "password_reset", exclusive: true} = proof(user)
      assert returned.email_proof == reload(user).email_proof
      assert proven?(user)
    end

    for kind <- [:passkey, :oauth_link, :personal_key, :own_key] do
      test "a mailed password reset that leaves a #{kind} removes nothing and is not exclusive" do
        user = operator_confirmed()
        doors = with_doors(user, [unquote(kind)])

        assert {:ok, _} = reset(user)

        assert still_open(user, doors) == [unquote(kind)]
        assert %{method: "password_reset", exclusive: false} = proof(user)
        refute proven?(user)
        assert proven?(user, exclusive: false)
      end
    end

    test "a mailed reset of an unconfirmed account counts once the account is confirmed" do
      user = register()

      assert {:ok, _} = reset(user)
      assert %{method: "password_reset", exclusive: true} = proof(user)
      refute proven?(user)

      {:ok, _} = Auth.admin_confirm_user(reload(user))
      assert proven?(user)
    end

    test "the reset page marks its reset as mailed", %{conn: conn} do
      user = operator_confirmed()
      token = email_token(user, "reset_password")
      {:ok, view, _html} = live(conn, Routes.path("/users/reset-password/#{token}"))

      view
      |> form("#reset_password_form", %{
        "user" => %{"password" => @new_password, "password_confirmation" => @new_password}
      })
      |> render_submit()

      assert %{method: "password_reset", exclusive: true} = proof(user)
    end

    test "a reset that is not a mailed one records nothing" do
      user = operator_confirmed()

      assert {:ok, _} = reset(user, [])
      assert proof(user) == nil
    end

    test "a reset whose link went to another address than the row has records nothing" do
      user = operator_confirmed()
      {:ok, _} = Auth.update_user_profile(user, %{email: unique_email()})

      # `user` still names the address the link was mailed to.
      assert {:ok, _} = reset(user)
      assert proof(user) == nil
    end

    test "magic-link registration and a new OAuth account" do
      email = unique_email()
      {:ok, _email, token} = MagicLinkRegistration.send_registration_link(email)

      {:ok, registered} =
        MagicLinkRegistration.complete_registration(token, %{"password" => @new_password})

      assert %{method: "magic_link_registration", exclusive: true} = proof(registered)

      assert {:ok, oauth_user} = OAuth.handle_oauth_callback(google(unique_email()))
      assert %{method: "oauth", exclusive: true} = proof(oauth_user)
      assert proven?(oauth_user)
    end
  end

  describe "an account somebody else made and somebody else confirmed" do
    test "the holder's magic link is recorded, but the stranger can still enter" do
      user = register()
      {:ok, _} = Auth.confirm_user(email_token(user, "confirm"))
      doors = with_doors(user, [:session])

      magic_in(user)

      assert still_open(user, doors) == [:password, :session]
      assert %{method: "magic_link", exclusive: false} = proof(user)
      refute proven?(user)
      assert proven?(user, exclusive: false)
    end

    test "the holder's OAuth sign-in is not exclusive either" do
      user = operator_confirmed()

      assert {:ok, _} = OAuth.handle_oauth_callback(google(user.email))

      assert %{method: "oauth", exclusive: false} = proof(user)
      refute proven?(user)
    end

    test "an email change ends nothing, so it is not exclusive" do
      user = operator_confirmed()
      magic_in(user)
      doors = with_doors(reload(user), [:session])
      new_email = unique_email()
      current = reload(user)
      token = email_token(current, "change:#{current.email}", new_email)

      assert :ok = Auth.update_user_email(current, token)

      assert still_open(user, doors) == [:password, :session]
      assert %{method: "email_change", email: ^new_email, exclusive: false} = proof(user)
      refute proven?(user)
    end

    test "after the holder's mailed reset it is exclusive, and later proofs keep it" do
      user = operator_confirmed()
      magic_in(user)
      refute proven?(user)

      assert {:ok, _} = reset(reload(user))
      magic_in(user)
      assert %{method: "magic_link", exclusive: true} = proof(user)

      # A way in the holder adds afterwards does not take it away.
      add_door(reload(user), :passkey)
      magic_in(user)
      assert %{exclusive: true} = proof(user)

      current = reload(user)
      new_email = unique_email()
      token = email_token(current, "change:#{current.email}", new_email)
      assert :ok = Auth.update_user_email(current, token)
      assert %{method: "email_change", exclusive: true} = proof(user)
      assert proven?(user)
    end
  end

  @reset_if_exclusive [reset_credentials: true, only_if_exclusive: true]

  describe "reset_credentials_blockers/1" do
    test "nothing the reset ends is a blocker, and the reset then bears that out" do
      for user <- [register(), operator_confirmed()] do
        doors = with_doors(user)

        assert Auth.reset_credentials_blockers(reload(user)) == []
        # Asking changes nothing.
        assert still_open(user, doors) == Enum.map(doors, &elem(&1, 0))

        assert {:ok, _} =
                 Auth.confirm_user_from_external_proof(reload(user), reset_credentials: true)

        assert proven?(user)
      end
    end

    test "a live key in the account's own name is one, and the reset bears that out" do
      user = operator_confirmed()
      add_door(user, :own_key)

      assert Auth.reset_credentials_blockers(user) == [:settings_api_key]

      assert {:ok, _} = Auth.confirm_user_from_external_proof(user, reset_credentials: true)
      refute proven?(user)
    end

    test "such a key counts while it is live: not revoked, not expired" do
      past = DateTime.add(DateTime.utc_now(), -3600) |> DateTime.truncate(:second)
      future = DateTime.add(DateTime.utc_now(), 3600) |> DateTime.truncate(:second)

      for {change, expected} <- [
            {[revoked_at: past], []},
            {[expires_at: past], []},
            # The grace period of a rotation.
            {[revoked_at: future], [:settings_api_key]},
            {[expires_at: future], [:settings_api_key]}
          ] do
        user = operator_confirmed()
        {:own_key, key_uuid} = add_door(user, :own_key)
        Repo.update_all(from(k in Key, where: k.uuid == ^key_uuid), set: change)

        assert Auth.reset_credentials_blockers(user) == expected, inspect(change)
      end
    end

    test "a proof that is already exclusive stays so, whatever the reset keeps" do
      user = register()
      stale = reload(user)
      magic_in(user)
      add_door(user, :own_key)

      # Read from the row, not from a struct that predates the proof.
      assert Auth.reset_credentials_blockers(stale) == []

      assert {:ok, _} =
               Auth.confirm_user_from_external_proof(reload(user), reset_credentials: true)

      assert proven?(user)
    end

    test "an account that is never proven, or a struct with another address" do
      service = register()

      Repo.update_all(from(u in User, where: u.uuid == ^service.uuid), set: [api_only: true])

      assert Auth.reset_credentials_blockers(service) == [:api_only_account]

      managed = Orgs.organization()
      assert Auth.reset_credentials_blockers(managed) == [:managed_organization]

      user = operator_confirmed()
      stale = %{user | email: unique_email()}
      assert Auth.reset_credentials_blockers(stale) == [:email_changed]
    end

    test "an account that is gone is a blocker, not a raise" do
      for user <- [register(), operator_confirmed()] do
        Repo.delete!(reload(user))

        assert Auth.reset_credentials_blockers(user) == [:no_account]

        assert Auth.confirm_user_from_external_proof(user, @reset_if_exclusive) ==
                 {:error, :no_account}
      end
    end
  end

  describe "only_if_exclusive: true" do
    @only_if_exclusive [reset_credentials: true, only_if_exclusive: true]

    test "refuses while a key in the account's own name is live, and changes nothing" do
      Events.subscribe_to_users()

      for user <- [register(), operator_confirmed()] do
        doors = with_doors(user, @every_door ++ [:own_key])
        before = reload(user)

        assert Auth.confirm_user_from_external_proof(before, @only_if_exclusive) ==
                 {:error, {:not_exclusive, [:settings_api_key]}}

        assert still_open(user, doors) == Enum.map(doors, &elem(&1, 0))
        assert reload(user) == before
        assert logged(user) == []

        uuid = user.uuid

        refute Repo.exists?(
                 from(e in Entry,
                   where: e.action == "user.credentials_ended" and e.resource_uuid == ^uuid
                 )
               )

        refute_received {:email_proven, %{uuid: ^uuid}, _}
      end
    end

    test "otherwise it is the reset" do
      for user <- [register(), operator_confirmed()] do
        doors = with_doors(user)

        assert {:ok, returned} =
                 Auth.confirm_user_from_external_proof(reload(user), @only_if_exclusive)

        assert still_open(user, doors) == []
        assert returned.email_proof == reload(user).email_proof
        assert proven?(user)
      end
    end

    test "false is the reset as without the option" do
      user = operator_confirmed()
      doors = with_doors(user, [:session, :own_key])

      assert {:ok, _} =
               Auth.confirm_user_from_external_proof(reload(user),
                 reset_credentials: true,
                 only_if_exclusive: false
               )

      assert still_open(user, doors) == [:own_key]
      refute proven?(user)
    end

    test "an account that is never proven is refused with its own reason" do
      service = register()

      Repo.update_all(from(u in User, where: u.uuid == ^service.uuid), set: [api_only: true])
      service = reload(service)

      # Unconfirmed: without the option it would be confirmed, with no proof.
      assert Auth.confirm_user_from_external_proof(service, @only_if_exclusive) ==
               {:error, :api_only_account}

      assert reload(service) == service

      managed = Orgs.organization()

      assert Auth.confirm_user_from_external_proof(managed, @only_if_exclusive) ==
               {:error, :managed_organization}

      user = register()
      stale = %{user | email: unique_email()}

      assert Auth.confirm_user_from_external_proof(stale, @only_if_exclusive) ==
               {:error, :email_changed}

      assert is_nil(reload(user).confirmed_at)
    end

    test "raises without reset_credentials: true, a method, or a boolean" do
      for user <- [register(), operator_confirmed()],
          opts <- [
            [only_if_exclusive: true],
            [only_if_exclusive: true, reset_credentials: false],
            [only_if_exclusive: "true", reset_credentials: true],
            # No proof would be recorded, so nothing could end up exclusive.
            [only_if_exclusive: true, reset_credentials: true, method: nil]
          ] do
        before = reload(user)

        assert_raise ArgumentError, ~r/only_if_exclusive/, fn ->
          Auth.confirm_user_from_external_proof(before, opts)
        end

        assert reload(user) == before
      end
    end
  end

  describe "reset_credentials:" do
    test "raises on a value that is no boolean, whatever the account, and changes nothing" do
      for user <- [register(), operator_confirmed()], value <- ["true", 1, nil] do
        before = reload(user)

        assert_raise ArgumentError, ~r/reset_credentials takes a boolean/, fn ->
          Auth.confirm_user_from_external_proof(before, reset_credentials: value)
        end

        assert reload(user) == before
      end
    end
  end

  describe "exclusivity is read from the row, not from the caller's struct" do
    test "a struct that predates it does not take it away" do
      user = register()
      before = reload(operator_confirmed())
      assert {:ok, _} = reset(before)

      assert {:ok, _} = Auth.confirm_user_from_external_proof(before)
      assert %{method: "external_proof", exclusive: true} = proof(before)
      refute proof(user)
    end

    test "a struct that still shows it does not bring it back" do
      user = register()
      {:ok, held} = Auth.confirm_user_from_external_proof(user)
      assert Auth.email_proven?(held)

      from(u in User, where: u.uuid == ^user.uuid) |> Repo.update_all(set: [email_proof: nil])

      assert {:ok, _} = Auth.confirm_user_from_external_proof(held)
      assert %{exclusive: false} = proof(user)
    end
  end

  describe "a proof goes with the address and the confirmation" do
    test "an unconfirmed account is never proven, and unconfirming drops the proof" do
      user = register()
      {:ok, confirmed} = Auth.confirm_user_from_external_proof(user)
      assert Auth.email_proven?(confirmed)
      refute Auth.email_proven?(%{confirmed | confirmed_at: nil})

      assert {:ok, _} = Auth.admin_unconfirm_user(confirmed)
      assert proof(user) == nil

      {:ok, _} = Auth.admin_confirm_user(reload(user))
      refute proven?(user, exclusive: false, methods: Auth.email_proof_methods())
    end

    test "an operator changing the address and back does not revive it" do
      user = register()
      {:ok, confirmed} = Auth.confirm_user_from_external_proof(user)
      old_email = confirmed.email

      {:ok, moved} = Auth.update_user_profile(confirmed, %{email: unique_email()})
      assert moved.email_proof == nil
      assert proof(user) == nil

      {:ok, _} = Auth.update_user_profile(moved, %{email: old_email})
      assert proof(user) == nil
      refute proven?(user, exclusive: false, methods: Auth.email_proof_methods())
    end

    test "a change of address made through a struct that shows no proof still drops it" do
      user = register()
      {:ok, _} = Auth.confirm_user_from_external_proof(user)

      {:ok, _} = Auth.update_user_profile(user, %{email: unique_email()})
      assert proof(user) == nil
    end

    test "a profile save that keeps the address keeps the proof" do
      user = register()
      {:ok, confirmed} = Auth.confirm_user_from_external_proof(user)

      {:ok, _} =
        Auth.update_user_profile(confirmed, %{first_name: "New", email: confirmed.email})

      assert %{exclusive: true} = proof(user)
    end

    test "an old confirmation link never replaces a trusted proof" do
      user = register()
      token = email_token(user, "confirm")
      {:ok, _} = Auth.admin_confirm_user(user)
      magic_in(user)
      Events.subscribe_to_users()

      assert {:ok, _} = Auth.confirm_user(token)

      assert %{method: "magic_link"} = proof(user)
      uuid = user.uuid
      refute_receive {:email_proven, %{uuid: ^uuid}, _}
    end
  end

  describe "email_changeset/3" do
    test "drops the proof itself, whatever the struct shows" do
      stored = %{"email" => "old@example.com", "method" => "magic_link", "at" => "x"}

      for proof <- [stored, nil] do
        user = %User{email: "old@example.com", email_proof: proof}
        changeset = User.email_changeset(user, %{email: unique_email()})

        assert Ecto.Changeset.fetch_change(changeset, :email_proof) == {:ok, nil}
      end
    end
  end

  describe "refusals" do
    test "an unknown method raises, whatever the account" do
      for user <- [register(), operator_confirmed()] do
        assert_raise ArgumentError, fn ->
          Auth.confirm_user_from_external_proof(user, method: "somewhere_else")
        end

        assert proof(user) == nil
      end
    end

    test "a misspelled option raises instead of widening what is accepted" do
      user = register()

      assert_raise ArgumentError, fn -> Auth.email_proven?(user, afer: DateTime.utc_now()) end

      assert_raise ArgumentError, fn ->
        Auth.confirm_user_from_external_proof(user, reset_credential: true)
      end
    end

    test "only a literal exclusive: false relaxes it" do
      user = operator_confirmed()
      magic_in(user)

      refute proven?(user, exclusive: nil)
      refute proven?(user, exclusive: "false")
      assert proven?(user, exclusive: false)
    end

    test "a service user gets no proof and keeps its keys" do
      user = operator_confirmed()
      from(u in User, where: u.uuid == ^user.uuid) |> Repo.update_all(set: [api_only: true])
      service = reload(user)
      add_door(service, :own_key)

      assert {:ok, _} = Auth.confirm_user_from_external_proof(service)
      assert proof(user) == nil

      assert {:error, :api_only_account} =
               Auth.confirm_user_from_external_proof(service, reset_credentials: true)

      assert Keys.any_live_key?(user.uuid)
      assert reload(user).hashed_password == service.hashed_password
    end

    test "an unconfirmed service user is confirmed without a proof and keeps its keys" do
      user = register()
      from(u in User, where: u.uuid == ^user.uuid) |> Repo.update_all(set: [api_only: true])
      service = reload(user)
      add_door(service, :own_key)

      assert {:ok, _} = Auth.confirm_user_from_external_proof(service)

      assert proof(user) == nil
      assert Keys.any_live_key?(user.uuid)
    end

    test "a managed organization is refused" do
      org =
        Orgs.person(%{account_type: "organization", organization_name: "Refused Co"})

      from(u in User, where: u.uuid == ^org.uuid)
      |> Repo.update_all(set: [managed_by_members: true])

      assert {:error, :managed_organization} =
               Auth.confirm_user_from_external_proof(reload(org), reset_credentials: true)

      assert reload(org).email_proof == nil
    end

    test "a struct naming another address than the row is refused" do
      user = operator_confirmed()
      {:ok, _} = Auth.update_user_profile(user, %{email: unique_email()})
      doors = with_doors(user, [:session])

      assert {:error, :email_changed} =
               Auth.confirm_user_from_external_proof(user, reset_credentials: true)

      assert :session in still_open(user, doors)
    end

    test "an unconfirmed struct whose address changed meanwhile is refused without confirming" do
      user = register()
      {:ok, _} = Auth.update_user_profile(user, %{email: unique_email()})

      assert {:error, :email_changed} =
               Auth.confirm_user_from_external_proof(user, method: "magic_link")

      assert reload(user).confirmed_at == nil
      assert proof(user) == nil
    end

    test "an unconfirmed service user is refused when reset_credentials: true is asked" do
      user = register()
      from(u in User, where: u.uuid == ^user.uuid) |> Repo.update_all(set: [api_only: true])
      service = reload(user)

      assert {:error, :api_only_account} =
               Auth.confirm_user_from_external_proof(service, reset_credentials: true)

      assert reload(user).confirmed_at == nil
    end

    test "a deleted user returns {:error, :no_account} instead of raising" do
      user = operator_confirmed()
      Repo.delete_all(from(u in User, where: u.uuid == ^user.uuid))

      assert {:error, :no_account} =
               Auth.confirm_user_from_external_proof(user, reset_credentials: true)
    end
  end

  describe "the record of it" do
    defp logged(user) do
      from(e in Entry,
        where: e.action == "user.email_proven" and e.resource_uuid == ^user.uuid,
        select: e.metadata
      )
      |> Repo.all()
    end

    test "the first trusted proof of a confirmed account is logged once, without the address" do
      user = operator_confirmed()

      magic_in(user)
      magic_in(user)

      assert [%{"method" => "magic_link"} = metadata] = logged(user)
      refute inspect(metadata) =~ reload(user).email
    end

    test "a reset_credentials or a mailed reset that is the first proof is logged too" do
      rotated = operator_confirmed()

      {:ok, _} =
        Auth.confirm_user_from_external_proof(rotated, reset_credentials: true)

      assert [%{"method" => "external_proof"}] = logged(rotated)

      resetting = operator_confirmed()
      {:ok, _} = reset(resetting)
      assert [%{"method" => "password_reset"}] = logged(resetting)
    end

    test "a new proof is announced on the account's own topic" do
      user = operator_confirmed()
      Events.subscribe_to_email_proof(user.uuid)

      magic_in(user)

      uuid = user.uuid
      assert_receive {:email_proven, %{uuid: ^uuid}, %{method: "magic_link", at: %DateTime{}}}
    end
  end
end

defmodule PhoenixKit.Integration.Users.EmailProofWaitingModules do
  @moduledoc """
  Two modules whose `sign_in_credentials/2` says that it has started and then waits to be
  let go, to see which calls run at the same time. The test is the last of `$callers`.
  """

  alias PhoenixKit.Integration.Users.EmailProofWaitingModules

  defmodule First do
    def sign_in_credentials(_uuid, action),
      do: EmailProofWaitingModules.wait(__MODULE__, action, 1)
  end

  defmodule Second do
    def sign_in_credentials(_uuid, action),
      do: EmailProofWaitingModules.wait(__MODULE__, action, 2)
  end

  def wait(module, action, count) do
    send(List.last(Process.get(:"$callers")), {:started, module, action, self()})

    receive do
      :go -> count
    end
  end
end

defmodule PhoenixKit.Integration.Users.EmailProofModuleWaysInTest do
  @moduledoc """
  The ways into an account that a module holds (`c:PhoenixKit.Module.sign_in_credentials/2`).
  Synchronous: registering the stub module is global.
  """
  use PhoenixKitWeb.ConnCase, async: false

  import ExUnit.CaptureLog

  alias PhoenixKit.Activity.Entry
  alias PhoenixKit.API.Keys.Key
  alias PhoenixKit.API.Keys.Token
  alias PhoenixKit.Integration.Users.EmailProofWaitingModules.First
  alias PhoenixKit.Integration.Users.EmailProofWaitingModules.Second
  alias PhoenixKit.ModuleRegistry
  alias PhoenixKit.Test.SignInCredentialStubModule, as: Stub
  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Users.Auth.Passkey
  alias PhoenixKit.Users.Auth.User
  alias PhoenixKit.Users.MagicLink
  alias PhoenixKit.Users.OAuth

  @password "ValidPassword123!"

  setup do
    # As in an application: without it the hooks take the unsupervised fallback.
    start_supervised!({Task.Supervisor, name: PhoenixKit.TaskSupervisor}, id: :hook_supervisor)

    ModuleRegistry.register(Stub)
    on_exit(fn -> ModuleRegistry.unregister(Stub) end)

    # The first account of an empty site is its Owner; spend that on a seed.
    confirmed()
    :ok
  end

  defp register do
    {:ok, user} =
      Auth.register_user(%{
        email: "ways_#{System.unique_integer([:positive])}@example.com",
        password: @password
      })

    user
  end

  defp confirmed do
    {:ok, user} = Auth.admin_confirm_user(register())
    user
  end

  defp proof(user), do: User |> Repo.get!(user.uuid) |> Auth.email_proof()

  # A new password each time: a reset to the current one is refused.
  defp reset(user) do
    password = "BrandNewPassword#{System.unique_integer([:positive])}!"

    Auth.reset_user_password(
      user,
      %{password: password, password_confirmation: password},
      proves_address: true
    )
  end

  defp logged(user) do
    from(e in Entry,
      where: e.action == "user.credentials_ended" and e.resource_uuid == ^user.uuid,
      select: e.metadata
    )
    |> Repo.all()
  end

  defp add_passkey(user) do
    %{
      user_uuid: user.uuid,
      credential_id: :crypto.strong_rand_bytes(16),
      public_key: :crypto.strong_rand_bytes(32),
      rp_id: "localhost",
      name: "Key"
    }
    |> Passkey.create_changeset()
    |> Repo.insert!()
  end

  test "a rotation ends them, and the proof is then exclusive" do
    user = register()
    Stub.hold(user.uuid, 2)
    add_passkey(user)

    {:ok, _, token} = MagicLink.generate_magic_link(user.email)
    assert {:ok, signed_in} = MagicLink.verify_magic_link(token)

    assert Stub.held(user.uuid) == 0
    assert %{exclusive: true} = proof(user)
    assert Auth.email_proven?(signed_in)

    assert [%{"module_credentials" => 2, "passkeys" => 1, "provider_links" => 0} = metadata] =
             logged(user)

    assert metadata["method"] == "magic_link"
  end

  test "a rotation that removes nothing logs nothing" do
    user = register()

    assert {:ok, _} = Auth.confirm_user_from_external_proof(user)

    assert %{exclusive: true} = proof(user)
    assert logged(user) == []
  end

  test "one that a module keeps, or cannot speak for, leaves the proof without the mark" do
    for behaviour <- [:keeps, :raises, :nonsense] do
      user = confirmed()
      Stub.hold(user.uuid, 1, behaviour)

      log =
        capture_log(fn ->
          assert {:ok, _} =
                   Auth.confirm_user_from_external_proof(user, reset_credentials: true)
        end)

      assert %{method: "external_proof", exclusive: false} = proof(user), inspect(behaviour)
      refute log =~ "store is gone"
      if behaviour != :keeps, do: assert(log =~ "sign_in_credentials")
      # The rest of the rotation is done: a module's failure never stops the sign-in.
      assert {:error, :invalid_credentials} =
               Auth.get_user_by_email_and_password(user.email, @password)
    end
  end

  test "a mailed reset counts them and ends none" do
    user = confirmed()
    Stub.hold(user.uuid, 1)

    assert {:ok, _} = reset(user)

    assert Stub.held(user.uuid) == 1
    assert %{method: "password_reset", exclusive: false} = proof(user)
    uuid = user.uuid
    assert_received {:sign_in_credentials, :count, ^uuid, _}
    refute_received {:sign_in_credentials, :end, ^uuid, _}

    Stub.hold(user.uuid, 0)
    assert {:ok, _} = reset(Repo.get!(User, user.uuid))
    assert %{exclusive: true} = proof(user)
  end

  test "a refused reset_credentials ends nothing of a module's" do
    user = confirmed()
    {:ok, _} = Auth.update_user_profile(user, %{email: "moved_#{user.uuid}@example.com"})
    Stub.hold(user.uuid, 1)

    assert {:error, :email_changed} =
             Auth.confirm_user_from_external_proof(user, reset_credentials: true)

    assert Stub.held(user.uuid) == 1
  end

  test "a service user's are left alone" do
    user = register()
    from(u in User, where: u.uuid == ^user.uuid) |> Repo.update_all(set: [api_only: true])
    Stub.hold(user.uuid, 1)

    assert {:ok, _} = Auth.confirm_user_from_external_proof(Repo.get!(User, user.uuid))

    assert Stub.held(user.uuid) == 1
  end

  defp add_own_key(user) do
    {prefix, _token, secret_hash} = Token.generate()

    Repo.insert!(%Key{
      name: "Key",
      prefix: prefix,
      secret_hash: secret_hash,
      scopes: [],
      personal: false,
      user_uuid: user.uuid,
      created_by_uuid: user.uuid
    })
  end

  defp drain_hook_messages do
    receive do
      {:sign_in_credentials, _, _, _} -> drain_hook_messages()
    after
      0 -> :ok
    end
  end

  defp password_works?(user),
    do: match?({:ok, _}, Auth.get_user_by_email_and_password(user.email, @password))

  describe "what would be left after reset_credentials" do
    @only_if_exclusive [reset_credentials: true, only_if_exclusive: true]

    test "a way in the reset ends is no blocker, and asking only counts" do
      user = confirmed()
      Stub.hold(user.uuid, 2)

      assert Auth.reset_credentials_blockers(user) == []

      uuid = user.uuid
      assert_received {:sign_in_credentials, :count, ^uuid, _}
      refute_received {:sign_in_credentials, :end, ^uuid, _}
      assert Stub.held(uuid) == 2

      assert {:ok, returned} = Auth.confirm_user_from_external_proof(user, @only_if_exclusive)
      assert Stub.held(uuid) == 0
      assert Auth.email_proven?(returned)
    end

    test "a module that cannot say what it holds is one, and the refusal ends nothing" do
      for behaviour <- [:raises, :nonsense] do
        user = confirmed()
        add_passkey(user)
        Stub.hold(user.uuid, 1, behaviour)

        {result, _log} =
          with_log(fn -> Auth.confirm_user_from_external_proof(user, @only_if_exclusive) end)

        assert result == {:error, {:not_exclusive, [:module_sign_in_unknown]}},
               inspect(behaviour)

        uuid = user.uuid
        refute_received {:sign_in_credentials, :end, ^uuid, _}
        assert Stub.held(uuid) == 1
        assert Repo.exists?(from(p in Passkey, where: p.user_uuid == ^uuid))
        assert password_works?(user)
        assert is_nil(proof(user))
      end
    end

    test "both kinds are listed together" do
      user = confirmed()
      add_own_key(user)
      Stub.hold(user.uuid, 1, :raises)

      {blockers, _log} = with_log(fn -> Auth.reset_credentials_blockers(user) end)

      assert blockers == [:settings_api_key, :module_sign_in_unknown]
    end

    test "a proof that is already exclusive asks no module" do
      user = register()
      assert {:ok, proven} = Auth.confirm_user_from_external_proof(user)
      uuid = user.uuid
      drain_hook_messages()
      Stub.hold(uuid, 1, :raises)

      assert Auth.reset_credentials_blockers(proven) == []
      refute_received {:sign_in_credentials, _, ^uuid, _}
    end

    test "a key made after the check leaves the reset's proof without the mark" do
      user = confirmed()
      Stub.hold(user.uuid, 1, {:meanwhile, fn -> add_own_key(user) end})

      assert {:ok, returned} = Auth.confirm_user_from_external_proof(user, @only_if_exclusive)

      assert Repo.exists?(from(k in Key, where: k.user_uuid == ^user.uuid))
      refute password_works?(user)
      assert %{exclusive: false, method: "external_proof"} = proof(user)
      refute Auth.email_proven?(returned)
    end
  end

  describe "a way in added while the rotation or reset runs" do
    test "takes the mark back from a rotation" do
      for behaviour <- [:adds_late, :fails_late] do
        user = confirmed()
        Stub.hold(user.uuid, 1, behaviour)

        {result, _log} =
          with_log(fn ->
            Auth.confirm_user_from_external_proof(user, reset_credentials: true)
          end)

        assert {:ok, returned} = result
        assert %{exclusive: false} = Auth.email_proof(returned), inspect(behaviour)
        assert %{exclusive: false, method: "external_proof"} = proof(user)
        refute Auth.email_proven?(returned)
      end
    end

    test "takes the mark back from a mailed reset" do
      user = confirmed()
      Stub.hold(user.uuid, 0, :adds_late)

      assert {:ok, returned} = reset(user)

      assert %{exclusive: false} = Auth.email_proof(returned)
      assert %{exclusive: false} = proof(user)
    end

    test "leaves a mark the account already had" do
      user = register()
      assert {:ok, proven} = Auth.confirm_user_from_external_proof(user)
      assert %{exclusive: true} = proof(user)

      # Only the holder could have added it since.
      Stub.hold(user.uuid, 1, :keeps)
      assert {:ok, _} = reset(proven)

      assert %{exclusive: true, method: "password_reset"} = proof(user)
    end
  end

  describe "where the hook runs" do
    test "in a process of its own" do
      user = confirmed()
      assert {:ok, _} = reset(user)

      assert_received {:sign_in_credentials, :count, _, hook}
      assert hook != self()
    end

    test "counting asks the modules at once, ending one at a time" do
      uuid = Ecto.UUID.generate()

      counting =
        Task.async(fn -> Auth.run_sign_in_credential_hooks(uuid, :count, [First, Second]) end)

      # Both have started while neither has answered.
      assert_receive {:started, First, :count, first}
      assert_receive {:started, Second, :count, second}
      send(second, :go)
      send(first, :go)
      assert Task.await(counting) == %{total: 3, failed?: false}

      ending =
        Task.async(fn -> Auth.run_sign_in_credential_hooks(uuid, :end, [First, Second]) end)

      assert_receive {:started, First, :end, first}
      refute_receive {:started, Second, :end, _}, 100
      send(first, :go)
      assert_receive {:started, Second, :end, second}
      send(second, :go)
      assert Task.await(ending) == %{total: 3, failed?: false}
    end

    test "each module has its own deadline, and the one that missed it is named" do
      uuid = Ecto.UUID.generate()
      Stub.hold(uuid, 2)

      {result, log} =
        with_log(fn ->
          Auth.run_sign_in_credential_hooks(uuid, :count, [First, Stub, Second], 200)
        end)

      assert result == %{total: 2, failed?: true}
      assert log =~ "#{inspect(First)} did not answer in 200 ms"
      assert log =~ "#{inspect(Second)} did not answer in 200 ms"
      refute log =~ inspect(Stub)

      for module <- [First, Second] do
        assert_received {:started, ^module, :count, hook}
        refute Process.alive?(hook)
      end
    end

    test "also where the kit's supervisor is not running" do
      stop_supervised!(:hook_supervisor)
      uuid = Ecto.UUID.generate()
      Stub.hold(uuid, 2)

      assert Auth.run_sign_in_credential_hooks(uuid, :count, [Stub]) ==
               %{total: 2, failed?: false}

      assert_received {:sign_in_credentials, :count, ^uuid, hook}
      assert hook != self()
    end

    test "a failing query inside the caller's transaction does not abort it" do
      user = confirmed()
      Stub.hold(user.uuid, 1, :database_error)

      {result, log} =
        with_log(fn ->
          Repo.transaction(fn ->
            {:ok, returned} =
              Auth.confirm_user_from_external_proof(user, reset_credentials: true)

            # Fails with 25P02 if the module's query ran on this connection.
            Repo.query!("SELECT 1")
            returned
          end)
        end)

      assert {:ok, _} = result
      assert log =~ "sign_in_credentials(end)"
      assert log =~ "raised Postgrex.Error"
      assert %{exclusive: false, method: "external_proof"} = proof(user)
    end

    test "a transaction of the caller's is not counted again, and keeps its mark" do
      user = confirmed()

      assert {:ok, {:ok, _}} =
               Repo.transaction(fn ->
                 Auth.confirm_user_from_external_proof(user, reset_credentials: true)
               end)

      assert %{exclusive: true} = proof(user)
      uuid = user.uuid
      assert_received {:sign_in_credentials, :count, ^uuid, _}
      refute_received {:sign_in_credentials, :count, ^uuid, _}
    end

    test "and is given up on at its deadline" do
      uuid = Ecto.UUID.generate()
      Stub.hold(uuid, 1, :hangs)

      {result, log} =
        with_log(fn -> Auth.run_sign_in_credential_hooks(uuid, :count, [Stub], 50) end)

      assert result == %{total: 0, failed?: true}
      assert log =~ "did not answer in 50 ms"
      assert_received {:sign_in_credentials, :count, ^uuid, hook}
      refute Process.alive?(hook)
    end
  end

  describe "the OAuth callback" do
    test "asks no module about an account it has just created" do
      email = "new_#{System.unique_integer([:positive])}@example.com"

      assert {:ok, user} = google_callback(email)

      assert %{method: "oauth", exclusive: true} = proof(user)
      refute_received {:sign_in_credentials, _, _, _}
    end

    test "asks about an unconfirmed account that was already there" do
      user = register()
      Stub.hold(user.uuid, 1)

      assert {:ok, _} = google_callback(user.email)

      assert Stub.held(user.uuid) == 0
      assert %{method: "oauth", exclusive: true} = proof(user)
    end

    test "refuses a method nothing accepts" do
      assert_raise ArgumentError, ~r/unknown email proof method/, fn ->
        Auth.confirm_in_oauth_callback(register(), "carrier_pigeon")
      end
    end
  end

  defp google_callback(email) do
    OAuth.handle_oauth_callback(%Ueberauth.Auth{
      provider: :google,
      uid: "uid-#{System.unique_integer([:positive])}",
      info: %Ueberauth.Auth.Info{email: email, first_name: "A", last_name: "B"},
      credentials: %Ueberauth.Auth.Credentials{token: "t"},
      extra: %Ueberauth.Auth.Extra{raw_info: %{user: %{"email_verified" => true}}}
    })
  end
end
