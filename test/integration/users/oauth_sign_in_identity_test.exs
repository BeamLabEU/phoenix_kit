defmodule PhoenixKit.Integration.Users.OAuthSignInIdentityTest do
  @moduledoc """
  The account side of a sign-in by provider as a sign-in module reaches it: `sign_in/3` with an
  `Identity` of its own making. The matrix reaches it only through the raw answers of the three
  known providers, where vouching and verifying never differ outside Facebook.
  """
  use PhoenixKitWeb.ConnCase, async: false

  @moduletag :capture_log

  import PhoenixKit.Test.OAuthSignInHelpers, only: [mails: 0, set: 2]

  alias PhoenixKit.Test.RateLimitIsolation
  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Users.Auth.User
  alias PhoenixKit.Users.EmailProof
  alias PhoenixKit.Users.OAuth
  alias PhoenixKit.Users.OAuth.Identity
  alias PhoenixKit.Users.OAuthProvider
  alias PhoenixKit.Users.Sessions

  @password "ValidPassword123!"

  defp unique, do: System.unique_integer([:positive])
  defp email, do: "identity_#{unique()}@example.com"

  defp identity(overrides \\ []) do
    struct!(
      %Identity{provider_uid: "uid-#{unique()}", email: email(), first_name: "Ada"},
      overrides
    )
  end

  defp sign_in(identity, provider \\ "google"),
    do: OAuth.sign_in(provider, identity, ip_address: RateLimitIsolation.unique_ip())

  defp account(kind, address) do
    {:ok, user} =
      Auth.register_user(
        %{email: address, password: @password},
        RateLimitIsolation.unique_ip()
      )

    if kind == :confirmed do
      {:ok, user} = Auth.admin_confirm_user(user)
      proof = EmailProof.new(user.email, "magic_link", true)
      Repo.update_all(from(u in User, where: u.uuid == ^user.uuid), set: [email_proof: proof])
    end

    reload(user)
  end

  defp link(user, identity) do
    Repo.insert!(%OAuthProvider{
      user_uuid: user.uuid,
      provider: "google",
      provider_uid: identity.provider_uid
    })
  end

  defp reload(user), do: Repo.get!(User, user.uuid)
  defp proof(user), do: Auth.email_proof(reload(user))

  describe "the two flags" do
    test "verified without vouching attaches, proves nothing and withdraws the mark" do
      address = email()
      account(:confirmed, address)

      assert {:ok, user} = sign_in(identity(email: address, email_verified: true))

      assert %{method: "magic_link", exclusive: false} = proof(user)
    end

    test "verified without vouching confirms a new account and records no proof" do
      assert {:ok, user} = sign_in(identity(email_verified: true))

      assert reload(user).confirmed_at
      assert proof(user) == nil
    end

    test "vouching without verified attaches to nothing" do
      address = email()
      account(:confirmed, address)
      vouching = identity(email: address, vouches_for_address: true)

      assert sign_in(vouching) == {:error, :provider_email_unverified}
    end

    test "vouching without verified proves nothing where the site attaches anyway" do
      set("oauth_require_verified_email", false)
      address = email()
      account(:confirmed, address)

      assert {:ok, user} = sign_in(identity(email: address, vouches_for_address: true))

      assert %{method: "magic_link", exclusive: false} = proof(user)
    end

    test "both prove the address, whatever its case and spaces" do
      address = email()
      user = account(:confirmed, address)
      spelled = "  " <> String.upcase(address) <> " "
      known = identity(email: spelled, email_verified: true, vouches_for_address: true)

      # By a stored link: the lookup by address would not find this spelling.
      link(user, known)

      assert {:ok, _} = sign_in(known)
      assert %{method: "oauth", exclusive: true} = proof(user)
    end

    test "both record no proof for another address than the account's" do
      address = email()
      user = account(:confirmed, address)
      known = identity(email_verified: true, vouches_for_address: true)
      link(user, known)

      assert {:ok, _} = sign_in(known)
      assert %{method: "magic_link"} = proof(user)
    end

    test "Facebook proves no address, whatever it vouches for" do
      address = email()
      account(:confirmed, address)
      both = identity(email: address, email_verified: true, vouches_for_address: true)

      assert {:ok, user} = sign_in(both, "facebook")

      assert %{method: "magic_link", exclusive: false} = proof(user)
    end

    for value <- ["true", 1, :yes] do
      test "#{inspect(value)} is not true" do
        value = unquote(Macro.escape(value))
        address = email()
        account(:confirmed, address)
        flagged = identity(email: address, email_verified: value, vouches_for_address: value)

        assert sign_in(flagged) == {:error, :provider_email_unverified}

        newcomer = identity(email_verified: value, vouches_for_address: value)
        mails()
        assert {:ok, user} = sign_in(newcomer)
        assert reload(user).confirmed_at == nil
        assert proof(user) == nil
        assert [_confirmation] = mails()
      end
    end

    test "`raw` saying verified changes nothing, nor does `raw` saying otherwise" do
      claim = fn verified ->
        %{user: %{"email_verified" => verified, "verified" => verified}}
      end

      address = email()
      account(:confirmed, address)

      lying = identity(email: address, raw: claim.(true))
      assert sign_in(lying) == {:error, :provider_email_unverified}

      flagged = identity(email: address, email_verified: true, raw: claim.(false))
      assert {:ok, _} = sign_in(flagged)
    end

    test "a sign-in by a stored link leaves the mark alone" do
      address = email()
      user = account(:confirmed, address)
      known = identity(email: address)
      link(user, known)

      assert {:ok, _} = sign_in(known)

      assert %{exclusive: true} = proof(user)
    end
  end

  # ── Checked as a whole before anything happens ─────────────────────

  # A grapheme of two characters: 200 of them fit a count of graphemes, not the column.
  @accented "e\u0301"

  @refused [
    provider_uid: nil,
    provider_uid: "",
    provider_uid: "   ",
    provider_uid: 42,
    provider_uid: "a" <> <<0>>,
    provider_uid: <<255>>,
    provider_uid: String.duplicate("u", 256),
    provider_uid: String.duplicate(@accented, 200),
    email: 42,
    email: String.duplicate("a", 250) <> "@example.com",
    email: "a" <> <<0>> <> "@example.com",
    first_name: 1,
    last_name: ["Lovelace"],
    image: %{"url" => "x"},
    access_token: 1,
    refresh_token: :token,
    token_expires_at: "tomorrow",
    token_expires_at: ~N[2027-01-01 00:00:00],
    raw: nil,
    raw: [user: 1],
    raw: "text",
    raw: ~D[2027-01-01],
    raw: %{user: {:not, "json"}},
    raw: %{{:not, "a key"} => 1},
    raw: %{"name" => "a" <> <<0>>},
    raw: %{"name" => "a\\" <> <<0>>},
    raw: %{"name" => <<255>>}
  ]

  describe "an identity that cannot be stored" do
    for {{field, value}, index} <- Enum.with_index(@refused) do
      test "#{index}: #{field} #{inspect(value, limit: 3, printable_limit: 12)}" do
        field = unquote(field)
        # Unverified and new: the sign-in that would mail before it writes the link.
        broken = struct!(identity(), [{field, unquote(Macro.escape(value))}])
        users = Repo.aggregate(User, :count)
        mails()

        assert {:error, %Ecto.Changeset{} = changeset} = sign_in(broken)

        assert Keyword.keys(changeset.errors) == [field]
        assert changeset.changes == %{}
        assert mails() == []
        assert Repo.aggregate(User, :count) == users
        assert Repo.all(OAuthProvider) == []
      end
    end

    test "does not sign in through a stored link either" do
      address = email()
      user = account(:confirmed, address)
      known = identity(email: address, first_name: 1)

      link = link(user, known)

      assert {:error, %Ecto.Changeset{}} = sign_in(known)

      assert Repo.get!(OAuthProvider, link.uuid).updated_at == link.updated_at
    end

    test "touches no existing account" do
      address = email()
      user = account(:unconfirmed, address)
      broken = identity(email: address, email_verified: true, raw: %{pid: self()})

      assert {:error, %Ecto.Changeset{}} = sign_in(broken)

      assert reload(user).confirmed_at == nil
      assert User.valid_password?(reload(user), @password)
    end
  end

  describe "what is stored" do
    test "the uid as given, up to the column's length, and the provider asked for" do
      for uid <- ["  Mixed Case ", String.duplicate("u", 255)] do
        assert {:ok, user} = sign_in(identity(provider_uid: uid), "github")

        assert %{provider: "github", provider_uid: ^uid} =
                 Repo.get_by!(OAuthProvider, user_uuid: user.uuid)
      end
    end

    test "text that only looks like an escaped NUL" do
      literal = ~S(a\u0000b)

      assert {:ok, user} = sign_in(identity(raw: %{"bio" => literal}))

      assert Repo.get_by!(OAuthProvider, user_uuid: user.uuid).raw_data["raw_info"] ==
               %{"bio" => literal}
    end

    test "the token struct of oauth2 inside `raw`, as a map" do
      token = OAuth2.AccessToken.new(%{"access_token" => "a", "token_type" => "Bearer"})

      assert {:ok, user} = sign_in(identity(raw: %{token: token}))

      assert %{"token" => %{"access_token" => "a", "token_type" => "Bearer"}} =
               Repo.get_by!(OAuthProvider, user_uuid: user.uuid).raw_data["raw_info"]
    end
  end

  # ── One transaction ────────────────────────────────────────────────

  describe "a provider the link table does not take" do
    test "is refused before a mail or a write, and the answer holds no token" do
      newcomer =
        identity(access_token: "the-access-token", raw: %{user: "the-raw-answer"})

      users = Repo.aggregate(User, :count)
      mails()

      assert {:error, %Ecto.Changeset{action: :insert} = changeset} =
               sign_in(newcomer, "discord")

      row = %{user_uuid: Ecto.UUID.generate(), provider: "discord", provider_uid: "u"}
      assert changeset.errors == OAuthProvider.changeset(%OAuthProvider{}, row).errors
      assert changeset.changes == %{}
      assert mails() == []
      assert Repo.aggregate(User, :count) == users
    end
  end

  describe "a link that fails after the account rules ran" do
    # What a second sign-in of the same person racing this one gets: the row is refused by
    # its unique index, after attaching has confirmed the account and ended its sessions.
    # The trigger goes away with the test's transaction.
    setup do
      Repo.query!("""
      CREATE FUNCTION pk_test_refuse_link() RETURNS trigger LANGUAGE plpgsql AS $$
      BEGIN
        RAISE unique_violation
          USING CONSTRAINT = 'phoenix_kit_oauth_providers_provider_uid_idx';
      END $$
      """)

      Repo.query!("""
      CREATE TRIGGER pk_test_refuse_link BEFORE INSERT ON phoenix_kit_user_oauth_providers
      FOR EACH ROW EXECUTE FUNCTION pk_test_refuse_link()
      """)

      :ok
    end

    test "leaves the account as it was" do
      address = email()
      user = account(:unconfirmed, address)
      token = Auth.generate_user_session_token(user)
      PhoenixKitWeb.Endpoint.subscribe(Sessions.live_socket_id(token))

      assert {:error, %Ecto.Changeset{} = changeset} =
               sign_in(identity(email: address, email_verified: true))

      assert Keyword.keys(changeset.errors) == [:provider]
      refute_receive %Phoenix.Socket.Broadcast{event: "disconnect"}, 50
      assert reload(user).confirmed_at == nil
      assert User.valid_password?(reload(user), @password)
      assert Auth.get_user_by_session_token(token)
    end

    test "leaves no new account" do
      users = Repo.aggregate(User, :count)

      assert {:error, %Ecto.Changeset{}} = sign_in(identity(email_verified: true))

      assert Repo.aggregate(User, :count) == users
    end

    test "answers with a changeset that shows no token, raw answer or address" do
      refused =
        identity(
          email: "somebody@example.com",
          email_verified: true,
          access_token: "the-access-token",
          refresh_token: "the-refresh-token",
          raw: %{user: "the-raw-answer"}
        )

      assert {:error, %Ecto.Changeset{} = changeset} = sign_in(refused)

      # The row itself was refused, with the tokens in it.
      assert changeset.changes.access_token == "the-access-token"

      for hidden <- ["somebody@", "the-access-token", "the-refresh-token", "the-raw-answer"] do
        refute inspect(changeset) =~ hidden
      end
    end
  end

  # ── What must not show ─────────────────────────────────────────────

  describe "tokens and the address" do
    test "are not in inspect" do
      secret =
        identity(
          email: "somebody@example.com",
          access_token: "the-access-token",
          refresh_token: "the-refresh-token",
          raw: %{user: "the-raw-answer"}
        )

      shown = inspect(secret)

      assert shown =~ secret.provider_uid

      for hidden <- ["somebody@", "the-access-token", "the-refresh-token", "the-raw-answer"] do
        refute shown =~ hidden
      end
    end

    test "are not in the query log, neither when the link is written nor rewritten" do
      person =
        identity(
          email_verified: true,
          access_token: "the-access-token",
          refresh_token: "the-refresh-token",
          raw: %{user: "the-raw-answer"}
        )

      log =
        PhoenixKit.DataCase.capture_debug_log(fn ->
          {:ok, _} = sign_in(person)
          {:ok, _} = sign_in(person)
        end)

      # Queries were captured at all.
      assert log =~ "phoenix_kit_users"

      for hidden <- ["the-access-token", "the-refresh-token", "the-raw-answer"] do
        refute log =~ hidden
      end
    end
  end

  # ── The public functions ───────────────────────────────────────────

  defp data(overrides) do
    Map.merge(
      %{
        provider: "google",
        provider_uid: "uid-#{unique()}",
        email: email(),
        first_name: "Ada",
        last_name: nil,
        image: nil,
        raw_info: %{}
      },
      overrides
    )
  end

  describe "find_or_create_user/4" do
    test "takes the claim from raw_info, never from flags in the map" do
      address = email()
      account(:confirmed, address)
      flagged = data(%{email: address, email_verified: true, vouches_for_address: true})

      assert OAuth.find_or_create_user(flagged) == {:error, :provider_email_unverified}
    end

    test "without a usable uid goes by the address, under the same proof rules" do
      for uid <- [:absent, nil, "", "   "] do
        address = email()
        user = account(:unconfirmed, address)
        %{uuid: uuid} = user

        given = data(%{email: address, provider_uid: uid})
        given = if uid == :absent, do: Map.delete(given, :provider_uid), else: given
        claimed = %{given | raw_info: %{user: %{"email_verified" => true}}}

        assert OAuth.find_or_create_user(given) == {:error, :provider_email_unverified}
        assert reload(user).confirmed_at == nil

        assert {:ok, %{uuid: ^uuid}, :found} = OAuth.find_or_create_user(claimed)
        assert reload(user).confirmed_at

        assert {:ok, _, :created} = OAuth.find_or_create_user(%{given | email: email()})
      end
    end
  end

  describe "handle_oauth_callback/2" do
    defp auth(raw_info, uid \\ "uid-#{unique()}") do
      %Ueberauth.Auth{
        provider: :google,
        uid: uid,
        info: %Ueberauth.Auth.Info{email: email()},
        credentials: %Ueberauth.Auth.Credentials{token: "at"},
        extra: %Ueberauth.Auth.Extra{raw_info: raw_info}
      }
    end

    test "takes no raw_info for an empty one" do
      assert {:ok, user} = OAuth.handle_oauth_callback(auth(nil))

      assert Repo.get_by!(OAuthProvider, user_uuid: user.uuid).raw_data == %{"raw_info" => %{}}
    end

    # What the link row answered before the identity was checked up front: the same errors,
    # only before the account and its mail.
    test "refuses an unusable uid as the link row would, and does nothing first" do
      for uid <- [nil, "", "   ", String.duplicate("u", 256)] do
        row = %{user_uuid: Ecto.UUID.generate(), provider: "google", provider_uid: to_string(uid)}
        expected = OAuthProvider.changeset(%OAuthProvider{}, row).errors
        users = Repo.aggregate(User, :count)
        mails()

        assert {:error, %Ecto.Changeset{action: :insert} = changeset} =
                 OAuth.handle_oauth_callback(auth(nil, uid))

        assert changeset.errors == expected
        assert %OAuthProvider{} = changeset.data
        assert mails() == []
        assert Repo.aggregate(User, :count) == users
      end
    end

    test "signs in with a raw_info that is no map, and does not keep it" do
      for raw_info <- ["text", [email_verified: true], ~D[2027-01-01]] do
        assert {:ok, user} = OAuth.handle_oauth_callback(auth(raw_info))

        assert reload(user).confirmed_at == nil
        assert Repo.get_by!(OAuthProvider, user_uuid: user.uuid).raw_data == %{"raw_info" => %{}}
      end
    end
  end

  describe "claims/3" do
    test "GitHub vouches for the very address it lists as verified" do
      emails = [
        %{"email" => "other@example.com", "verified" => true},
        %{"email" => "Ada@example.com", "verified" => true},
        %{"email" => "new@example.com", "verified" => false}
      ]

      raw = %{user: %{"emails" => emails}}

      assert OAuth.claims("github", "ada@example.com", raw) ==
               %{email_verified: true, vouches_for_address: true}

      assert OAuth.claims("github", "new@example.com", raw) ==
               %{email_verified: false, vouches_for_address: false}
    end

    test "GitHub vouches for no address when there is none" do
      for entry <- [%{"verified" => true}, %{"email" => nil, "verified" => true}] do
        assert OAuth.claims("github", nil, %{user: %{"emails" => [entry]}}) ==
                 %{email_verified: false, vouches_for_address: false}
      end
    end

    test "Facebook's claim is about the account" do
      assert OAuth.claims("facebook", "a@example.com", %{user: %{"verified" => "true"}}) ==
               %{email_verified: true, vouches_for_address: false}
    end

    test "Google and the rest: either place, and the string counts" do
      for raw <- [%{user: %{"email_verified" => "true"}}, %{email_verified: true}] do
        assert OAuth.claims("google", "a@example.com", raw) ==
                 %{email_verified: true, vouches_for_address: true}
      end

      assert OAuth.claims("google", "a@example.com", nil) ==
               %{email_verified: false, vouches_for_address: false}
    end
  end
end
