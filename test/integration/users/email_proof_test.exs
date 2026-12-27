defmodule PhoenixKit.Integration.Users.EmailProofTest do
  @moduledoc """
  `users.email_proof`: which paths record that the holder of an account proved its
  email address, which paths record nothing, and what `Auth.email_proven?/2` answers
  afterwards.
  """
  use PhoenixKitWeb.ConnCase, async: true

  alias PhoenixKit.Admin.Events
  alias PhoenixKit.Test.Fixtures
  alias PhoenixKit.Test.ManagedOrganizationFixtures, as: Orgs
  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Users.Auth.User
  alias PhoenixKit.Users.Auth.UserToken
  alias PhoenixKit.Users.MagicLink
  alias PhoenixKit.Users.MagicLinkRegistration
  alias PhoenixKit.Users.ManagedOrganizations
  alias PhoenixKit.Users.OAuth
  alias PhoenixKit.Utils.Routes

  @password "ValidPassword123!"

  defp unique_email, do: "proof_#{System.unique_integer([:positive])}@example.com"

  defp create_user(email \\ unique_email()) do
    {:ok, user} = Auth.register_user(%{email: email, password: @password})
    user
  end

  defp confirmed_user(email \\ unique_email()) do
    {:ok, user} = email |> create_user() |> Auth.admin_confirm_user()
    user
  end

  # Confirmed by an external proof while unconfirmed, so its proof is exclusive.
  defp proven_user do
    {:ok, user} = Auth.confirm_user_from_external_proof(create_user())
    user
  end

  defp reload(user), do: Repo.get!(User, user.uuid)

  defp proof(user), do: user |> reload() |> Auth.email_proof()

  defp confirm_token(user) do
    {token, row} = UserToken.build_email_token(user, "confirm")
    Repo.insert!(row)
    token
  end

  defp change_token(user, new_email) do
    {token, row} = UserToken.build_email_token(%{user | email: new_email}, "change:#{user.email}")
    Repo.insert!(row)
    token
  end

  defp magic_token(user) do
    {:ok, _user, token} = MagicLink.generate_magic_link(user.email)
    token
  end

  # Moves a stored proof into the past, so a later one is visibly newer.
  defp backdate_proof(user, seconds \\ 3600) do
    stored = reload(user).email_proof
    at = DateTime.utc_now() |> DateTime.add(-seconds) |> DateTime.truncate(:second)

    from(u in User, where: u.uuid == ^user.uuid)
    |> Repo.update_all(set: [email_proof: Map.put(stored, "at", DateTime.to_iso8601(at))])

    at
  end

  defp auth_struct(email, opts \\ []) do
    provider = Keyword.get(opts, :provider, :google)

    user_claims =
      case provider do
        :github -> %{"emails" => [%{"email" => email, "verified" => true}]}
        :facebook -> %{"email" => email, "verified" => true}
        _ -> %{"email" => email, "email_verified" => Keyword.get(opts, :verified, true)}
      end

    %Ueberauth.Auth{
      provider: provider,
      uid: Keyword.get(opts, :uid, "uid_#{System.unique_integer([:positive])}"),
      info: %Ueberauth.Auth.Info{email: email, first_name: "Test", last_name: "User", image: nil},
      credentials: %Ueberauth.Auth.Credentials{token: "at"},
      extra: %Ueberauth.Auth.Extra{raw_info: %{token: "tok", user: user_claims}}
    }
  end

  setup do
    # The first account of an empty site is its Owner; spend that on a seed.
    confirmed_user()
    :ok
  end

  describe "email_proof/1 and email_proven?/2" do
    test "a new account has no proof" do
      user = create_user()

      assert Auth.email_proof(user) == nil
      assert proof(user) == nil
      refute Auth.email_proven?(user)
      refute Auth.email_proven?(user, methods: Auth.email_proof_methods())
    end

    test "are discoverable with function_exported?" do
      Code.ensure_loaded!(Auth)
      assert function_exported?(Auth, :email_proof, 1)
      assert function_exported?(Auth, :email_proven?, 1)
      assert function_exported?(Auth, :email_proven?, 2)
    end

    test "a stored value of the wrong shape reads as no proof" do
      user = confirmed_user()

      for bad <- [
            %{},
            %{"email" => user.email, "method" => "magic_link"},
            %{"email" => user.email, "method" => "magic_link", "at" => "yesterday"},
            %{"email" => user.email, "method" => 1, "at" => "2026-01-01T00:00:00Z"}
          ] do
        user = %{user | email_proof: bad}
        assert Auth.email_proof(user) == nil
        refute Auth.email_proven?(user)
      end
    end

    test "the address is compared without regard to case" do
      user = proven_user()

      assert Auth.email_proven?(%{user | email: String.upcase(user.email)})
    end

    test "after: and before: bound the time of the proof, both strictly" do
      user = proven_user()
      %{at: at} = Auth.email_proof(user)

      assert Auth.email_proven?(user, after: DateTime.add(at, -1))
      refute Auth.email_proven?(user, after: at)
      assert Auth.email_proven?(user, before: DateTime.add(at, 1))
      refute Auth.email_proven?(user, before: at)
    end

    test "the confirmation link is trusted only when asked for" do
      user = create_user()
      {:ok, confirmed} = Auth.confirm_user(confirm_token(user))

      assert "email_link" in Auth.email_proof_methods()
      refute Auth.email_proven?(confirmed)
      refute Auth.email_proven?(confirmed, exclusive: false)
      # The link leaves the password set at registration, so it is never exclusive.
      refute Auth.email_proven?(confirmed, methods: ["email_link"])
      assert Auth.email_proven?(confirmed, methods: ["email_link"], exclusive: false)

      assert Auth.email_proven?(confirmed,
               methods: Auth.email_proof_methods(),
               exclusive: false
             )

      refute Auth.email_proven?(confirmed, methods: ["magic_link"], exclusive: false)
    end
  end

  describe "confirm_user/1 (the emailed confirmation link)" do
    test "records email_link for the lowercased address and announces it" do
      user = create_user("Mixed.Case_#{System.unique_integer([:positive])}@Example.com")
      token = confirm_token(user)
      Events.subscribe_to_users()

      assert {:ok, confirmed} = Auth.confirm_user(token)

      assert %{email: email, method: "email_link", at: %DateTime{} = at} = proof(user)
      assert email == String.downcase(user.email)
      assert Auth.email_proof(confirmed) == proof(user)

      uuid = user.uuid
      assert_receive {:email_proven, %{uuid: ^uuid}, %{method: "email_link", at: ^at}}
      assert_receive {:user_confirmed, %{uuid: ^uuid}}
    end

    test "an unusable token records nothing" do
      user = create_user()

      assert :error = Auth.confirm_user("not-a-token")
      assert proof(user) == nil
    end
  end

  describe "confirm_user_from_external_proof" do
    test "records external_proof on an unconfirmed account" do
      user = create_user()
      Events.subscribe_to_users()

      assert {:ok, confirmed} = Auth.confirm_user_from_external_proof(user)

      assert %{method: "external_proof", email: email, at: at} = proof(user)
      assert email == user.email
      assert Auth.email_proven?(confirmed)

      uuid = user.uuid
      assert_receive {:email_proven, %{uuid: ^uuid}, %{method: "external_proof", at: ^at}}
    end

    test "records the method the caller names" do
      user = create_user()

      assert {:ok, _} = Auth.confirm_user_from_external_proof(user, method: "oauth")
      assert %{method: "oauth"} = proof(user)
    end

    test "records nothing with method: nil, and still confirms" do
      user = create_user()

      assert {:ok, confirmed} = Auth.confirm_user_from_external_proof(user, method: nil)
      assert confirmed.confirmed_at
      assert proof(user) == nil
    end

    test "on a confirmed account records a fresh proof and changes nothing else" do
      user = confirmed_user()
      {:ok, _} = Auth.confirm_user_from_external_proof(user)
      old_at = backdate_proof(user)
      before = reload(user)

      assert {:ok, returned} = Auth.confirm_user_from_external_proof(before)

      assert DateTime.after?(proof(user).at, old_at)
      assert returned.email_proof == reload(user).email_proof
      assert reload(user).hashed_password == before.hashed_password
      assert reload(user).confirmed_at == before.confirmed_at
    end
  end

  describe "magic-link sign-in" do
    test "records magic_link when it confirms the account" do
      user = create_user()

      assert {:ok, signed_in} = MagicLink.verify_magic_link(magic_token(user))

      assert %{method: "magic_link", email: email} = proof(user)
      assert email == user.email
      assert Auth.email_proven?(signed_in)
    end

    test "records a fresh proof on a confirmed account, every time" do
      user = confirmed_user()

      assert {:ok, signed_in} = MagicLink.verify_magic_link(magic_token(user))
      assert %{method: "magic_link", exclusive: false} = proof(user)
      # The account keeps the password it had before the link: not exclusive.
      refute Auth.email_proven?(signed_in)
      assert Auth.email_proven?(signed_in, exclusive: false)

      old_at = backdate_proof(user)
      Events.subscribe_to_users()

      assert {:ok, _} = MagicLink.verify_magic_link(magic_token(reload(user)))
      assert DateTime.after?(proof(user).at, old_at)

      uuid = user.uuid
      assert_receive {:email_proven, %{uuid: ^uuid}, %{method: "magic_link"}}
    end

    test "a new method replaces the older one" do
      user = create_user()
      {:ok, _} = Auth.confirm_user(confirm_token(user))

      assert {:ok, _} = MagicLink.verify_magic_link(magic_token(reload(user)))
      assert %{method: "magic_link"} = proof(user)
    end

    test "a used link records nothing more" do
      user = confirmed_user()
      token = magic_token(user)
      assert {:ok, _} = MagicLink.verify_magic_link(token)
      old_at = backdate_proof(user)

      assert {:error, :invalid_token} = MagicLink.verify_magic_link(token)
      assert proof(user).at == old_at
    end
  end

  describe "magic-link registration" do
    test "records magic_link_registration, confirms, and keeps the chosen password" do
      email = unique_email()
      {:ok, _email, token} = MagicLinkRegistration.send_registration_link(email)
      Events.subscribe_to_users()

      assert {:ok, %User{} = user} =
               MagicLinkRegistration.complete_registration(token, %{"password" => @password})

      assert user.confirmed_at
      assert %{method: "magic_link_registration", email: ^email} = proof(user)
      assert Auth.email_proven?(user)
      assert Auth.get_user_by_email_and_password(email, @password)

      uuid = user.uuid
      assert_receive {:user_confirmed, %{uuid: ^uuid}}
      assert_receive {:email_proven, %{uuid: ^uuid}, %{method: "magic_link_registration"}}
    end
  end

  describe "the email change link" do
    for {label, make} <- [{"a confirmed", :confirmed_user}, {"an unconfirmed", :create_user}] do
      test "records email_change for the new address of #{label} account" do
        user =
          case unquote(make) do
            :confirmed_user -> confirmed_user()
            :create_user -> create_user()
          end

        new_email = unique_email()
        token = change_token(user, new_email)
        Events.subscribe_to_users()

        assert :ok = Auth.update_user_email(user, token)

        assert %{method: "email_change", email: ^new_email, exclusive: false} = proof(user)
        # The change ends no password or session: exclusive only if the account already was.
        refute Auth.email_proven?(reload(user))
        assert Auth.email_proven?(reload(user), exclusive: false)

        uuid = user.uuid
        assert_receive {:email_proven, %{uuid: ^uuid}, %{method: "email_change"}}
      end
    end

    test "a bad token records nothing" do
      user = confirmed_user()

      assert :error = Auth.update_user_email(user, "not-a-token")
      assert proof(user) == nil
    end
  end

  describe "OAuth callback" do
    test "records oauth for a new account the provider vouches for" do
      email = unique_email()
      Events.subscribe_to_users()

      assert {:ok, user} = OAuth.handle_oauth_callback(auth_struct(email))

      assert %{method: "oauth", email: ^email} = proof(user)
      assert Auth.email_proven?(user)

      uuid = user.uuid
      assert_receive {:email_proven, %{uuid: ^uuid}, %{method: "oauth"}}
    end

    test "records oauth when it attaches to an unconfirmed account" do
      user = create_user()

      assert {:ok, _} = OAuth.handle_oauth_callback(auth_struct(user.email))
      assert %{method: "oauth"} = proof(user)
    end

    test "records a fresh proof on every sign-in through a stored link" do
      user = confirmed_user()
      auth = auth_struct(user.email, uid: "stable_#{System.unique_integer([:positive])}")
      assert {:ok, _} = OAuth.handle_oauth_callback(auth)
      old_at = backdate_proof(user)

      assert {:ok, signed_in} = OAuth.handle_oauth_callback(auth)
      assert DateTime.after?(proof(user).at, old_at)
      assert Auth.email_proven?(signed_in, exclusive: false)
      refute Auth.email_proven?(signed_in)
    end

    test "records nothing through a stored link whose address is not the account's" do
      user = confirmed_user()
      uid = "linked_#{System.unique_integer([:positive])}"
      assert {:ok, _} = OAuth.handle_oauth_callback(auth_struct(user.email, uid: uid))

      from(u in User, where: u.uuid == ^user.uuid) |> Repo.update_all(set: [email_proof: nil])

      assert {:ok, signed_in} =
               OAuth.handle_oauth_callback(auth_struct(unique_email(), uid: uid))

      assert signed_in.uuid == user.uuid
      assert proof(user) == nil
    end

    test "records nothing through a stored link without a verification claim" do
      user = confirmed_user()
      uid = "linked_#{System.unique_integer([:positive])}"
      assert {:ok, _} = OAuth.handle_oauth_callback(auth_struct(user.email, uid: uid))

      from(u in User, where: u.uuid == ^user.uuid) |> Repo.update_all(set: [email_proof: nil])

      assert {:ok, _} =
               OAuth.handle_oauth_callback(auth_struct(user.email, uid: uid, verified: false))

      assert proof(user) == nil
    end

    test "records nothing and confirms nothing through a stored link of an unconfirmed account" do
      uid = "unconfirmed_#{System.unique_integer([:positive])}"
      email = unique_email()

      {:ok, user} =
        OAuth.handle_oauth_callback(auth_struct(email, uid: uid, verified: false))

      refute user.confirmed_at
      before = reload(user)

      assert {:ok, _} = OAuth.handle_oauth_callback(auth_struct(email, uid: uid))

      assert proof(user) == nil
      assert reload(user).confirmed_at == nil
      assert reload(user).hashed_password == before.hashed_password
    end

    test "records nothing for Facebook, whose flag is about the account, not the address" do
      email = unique_email()

      assert {:ok, user} =
               OAuth.handle_oauth_callback(auth_struct(email, provider: :facebook))

      assert user.confirmed_at
      assert proof(user) == nil
    end

    test "a new Facebook link takes the exclusive mark: whoever made it can sign in now" do
      user = proven_user()
      assert Auth.email_proven?(reload(user))
      auth = auth_struct(user.email, provider: :facebook)

      assert {:ok, signed_in} = OAuth.handle_oauth_callback(auth)
      assert signed_in.uuid == user.uuid
      refute Auth.email_proven?(signed_in)
      assert %{method: "external_proof", exclusive: false} = proof(user)

      # Nor does a later proof of the address bring it back.
      assert {:ok, later} = Auth.confirm_user_from_external_proof(reload(user))
      refute Auth.email_proven?(later)
    end

    test "a sign-in through a link that is already there leaves the mark" do
      user = proven_user()
      auth = auth_struct(user.email, provider: :facebook)

      assert {:ok, _} =
               OAuth.link_oauth_provider(user, %{
                 provider: "facebook",
                 provider_uid: auth.uid,
                 email: user.email
               })

      assert {:ok, signed_in} = OAuth.handle_oauth_callback(auth)
      assert Auth.email_proven?(signed_in)
      assert Auth.email_proven?(reload(user))
    end

    test "a new link the provider vouches for leaves the mark" do
      user = proven_user()

      assert {:ok, signed_in} = OAuth.handle_oauth_callback(auth_struct(user.email))
      assert Auth.email_proven?(signed_in)
      assert %{method: "oauth", exclusive: true} = proof(user)
    end

    test "a Facebook link that confirms an account takes the mark of its mailed reset" do
      user = create_user()
      attrs = %{password: "AnotherPassword123!"}
      {:ok, _} = Auth.reset_user_password(user, attrs, proves_address: true)
      assert %{exclusive: true} = proof(user)

      auth = auth_struct(user.email, provider: :facebook)
      assert {:ok, signed_in} = OAuth.handle_oauth_callback(auth)
      assert signed_in.confirmed_at
      refute Auth.email_proven?(signed_in)
      refute Auth.email_proven?(reload(user))
    end

    test "records oauth for a GitHub address marked verified" do
      email = unique_email()

      assert {:ok, user} = OAuth.handle_oauth_callback(auth_struct(email, provider: :github))
      assert %{method: "oauth"} = proof(user)
    end
  end

  describe "paths that are not a proof" do
    test "an operator confirming by hand records nothing" do
      user = create_user()

      {:ok, confirmed} = Auth.admin_confirm_user(user)
      assert proof(confirmed) == nil

      {:ok, unconfirmed} = Auth.toggle_user_confirmation(confirmed)
      {:ok, confirmed} = Auth.toggle_user_confirmation(unconfirmed)
      assert confirmed.confirmed_at
      assert proof(confirmed) == nil
    end

    test "granting the Owner role records nothing" do
      user = create_user()

      assert {:ok, owner} = Roles.grant_owner(user)
      assert proof(owner) == nil
    end

    test "an account an admin adds, a guest, and the fixtures have no proof" do
      admin = confirmed_user()
      {:ok, added} = Auth.admin_create_user(%{email: unique_email(), password: @password}, admin)
      {:ok, guest} = Auth.create_guest_user(%{email: unique_email()})
      fixture = Fixtures.confirmed_user_fixture()

      for user <- [added, guest, fixture], do: assert(proof(user) == nil)
    end

    test "a password reset that did not come through a mailed link records nothing and withdraws exclusive" do
      user = confirmed_user()

      {:ok, _} =
        Auth.reset_user_password(user, %{
          password: "AnotherPassword456!",
          password_confirmation: "AnotherPassword456!"
        })

      assert proof(user) == nil

      # When an operator or console resets the password of an already-proven user
      # without `proves_address: true`, whoever set it knows the password, so the
      # exclusive mark must come off.
      proven = proven_user()

      assert {:ok, updated} =
               Auth.reset_user_password(proven, %{
                 password: "OperatorResetPassword789!",
                 password_confirmation: "OperatorResetPassword789!"
               })

      refute Auth.email_proven?(updated)
      refute Auth.email_proven?(reload(proven))
      assert %{method: "external_proof", exclusive: false} = proof(proven)
    end

    test "login lookup rejects NUL bytes cleanly instead of raising Postgrex.Error" do
      assert {:error, :invalid_credentials} =
               Auth.get_user_by_email_or_username_and_password("a\0b@example.com", "secret")

      assert {:error, :invalid_credentials} =
               Auth.get_user_by_email_or_username_and_password("user\0name", "secret")
    end

    test "a password somebody else sets takes the exclusive mark, until a mailed reset" do
      attrs = %{password: "AnotherPassword456!"}
      admin = confirmed_user()
      {:ok, admin} = Roles.grant_owner(admin)

      # With an administrator, and with no actor (a console, a mix task).
      for context <- [%{admin_user: admin}, %{}] do
        user = proven_user()

        assert {:ok, updated} = Auth.admin_update_user_password(user, attrs, context)
        refute Auth.email_proven?(updated)
        refute Auth.email_proven?(reload(user))
        assert %{method: "external_proof", exclusive: false} = proof(user)

        reset = %{password: "ResetPassword789!"}
        assert {:ok, _} = Auth.reset_user_password(reload(user), reset, proves_address: true)
        assert Auth.email_proven?(reload(user))
      end
    end

    test "a refused password leaves the exclusive mark" do
      user = proven_user()

      assert {:error, _} = Auth.admin_update_user_password(user, %{password: "short"})
      assert Auth.email_proven?(reload(user))
    end

    test "the holder's own password change leaves the exclusive mark" do
      user = create_user()
      reset = %{password: "ResetPassword789!"}
      {:ok, _} = Auth.reset_user_password(user, reset, proves_address: true)
      {:ok, user} = Auth.admin_confirm_user(reload(user))
      attrs = %{password: "AnotherPassword456!"}

      assert {:ok, updated} = Auth.update_user_password(user, reset.password, attrs)
      assert Auth.email_proven?(updated)
      assert Auth.email_proven?(reload(user))
    end

    test "no public changeset writes the proof" do
      user = confirmed_user()
      forged = %{"email" => user.email, "method" => "magic_link", "at" => "2026-01-01T00:00:00Z"}

      {:ok, _} = Auth.update_user_profile(user, %{email_proof: forged})
      assert reload(user).email_proof == nil

      assert {:ok, other} =
               Auth.register_user(%{
                 email: unique_email(),
                 password: @password,
                 email_proof: forged
               })

      assert reload(other).email_proof == nil
    end

    test "an operator rewriting the email drops the proof" do
      user = proven_user()
      assert Auth.email_proven?(user)

      new_email = unique_email()
      {:ok, rewritten} = Auth.update_user_profile(user, %{email: new_email})

      assert rewritten.email == new_email
      assert rewritten.confirmed_at
      assert proof(user) == nil
      refute Auth.email_proven?(reload(user), methods: Auth.email_proof_methods())
    end

    test "a proof of an address the account no longer has is not written" do
      user = confirmed_user()
      {:ok, _} = Auth.update_user_profile(user, %{email: unique_email()})

      # `user` still names the old address, as a struct held across the change would.
      assert {:ok, _} = Auth.confirm_user_from_external_proof(user)
      assert proof(user) == nil
    end

    test "converting an organization to a managed one drops the proof of its old address" do
      {actor, _admin} = Orgs.admin_actor()
      manager = Orgs.person()

      org =
        Orgs.person(%{
          account_type: "organization",
          organization_name: "Proof Co",
          email_proof: %{
            "email" => "company@example.com",
            "method" => "magic_link",
            "at" => "2026-01-01T00:00:00Z"
          }
        })

      assert {:ok, managed} =
               ManagedOrganizations.convert_to_managed(actor, org.uuid, manager.uuid)

      assert reload(managed).email_proof == nil

      assert {:ok, _} = Auth.confirm_user_from_external_proof(reload(managed))
      assert reload(managed).email_proof == nil
    end
  end

  describe "the admin user list" do
    test "stays up when a proof is announced on the users topic", %{conn: conn} do
      {admin, _token} = create_admin_user()
      {:ok, view, _html} = live(log_in_user(conn, admin), Routes.path("/admin/users"))

      user = confirmed_user()
      {:ok, _} = Auth.confirm_user_from_external_proof(user)

      assert render(view)
    end
  end
end

defmodule PhoenixKit.Integration.Users.EmailProofOperatorSwitchTest do
  @moduledoc """
  The one case that flips `oauth_require_verified_email`, a setting cached for the whole
  node, so it cannot run beside other tests.
  """
  use PhoenixKitWeb.ConnCase, async: false

  alias PhoenixKit.Settings
  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Users.OAuth

  test "an unasserted address let in by the operator's switch confirms but proves nothing" do
    email = "switch_#{System.unique_integer([:positive])}@example.com"
    {:ok, user} = Auth.register_user(%{email: email, password: "ValidPassword123!"})

    auth = %Ueberauth.Auth{
      provider: :google,
      uid: "switch_#{System.unique_integer([:positive])}",
      info: %Ueberauth.Auth.Info{email: email},
      credentials: %Ueberauth.Auth.Credentials{token: "at"},
      extra: %Ueberauth.Auth.Extra{raw_info: %{}}
    }

    {:ok, _} = Settings.update_setting("oauth_require_verified_email", "false")

    try do
      assert {:ok, signed_in} = OAuth.handle_oauth_callback(auth)
      assert signed_in.uuid == user.uuid
      assert signed_in.confirmed_at
      assert Auth.email_proof(Repo.get!(Auth.User, user.uuid)) == nil
    after
      {:ok, _} = Settings.update_setting("oauth_require_verified_email", "true")
    end
  end
end
