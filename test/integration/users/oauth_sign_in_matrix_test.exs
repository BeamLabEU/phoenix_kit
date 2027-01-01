defmodule PhoenixKit.Integration.Users.OAuthSignInMatrixTest do
  @moduledoc """
  What a sign-in by provider does to the account, for every provider, every kind of account and
  both values of `oauth_require_verified_email`.

  Each row runs twice: through `/users/auth/:provider/callback` with the real Ueberauth strategy
  against a fake provider, and through `PhoenixKit.Users.OAuth.handle_oauth_callback/2`.
  """
  use PhoenixKitWeb.ConnCase, async: false

  @moduletag :capture_log

  import PhoenixKit.Test.OAuthSignInHelpers

  alias PhoenixKit.Test.FakeOAuthProvider
  alias PhoenixKit.Test.ManagedOrganizationFixtures
  alias PhoenixKit.Test.RateLimitIsolation
  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Users.Auth.User
  alias PhoenixKit.Users.EmailProof
  alias PhoenixKit.Users.OAuth
  alias PhoenixKit.Users.OAuthProvider
  alias PhoenixKit.Users.Sessions
  alias PhoenixKit.Users.WelcomeEmail

  @password "ValidPassword123!"

  # One row per line, a header above; `-` is nil, every other word an atom.
  table = fn text ->
    [_header | lines] = String.split(text, "\n", trim: true)

    for line <- lines do
      line
      |> String.split()
      |> Enum.map(fn
        "-" -> nil
        word -> String.to_atom(word)
      end)
      |> List.to_tuple()
    end
  end

  # The accounts a row starts from:
  #   :new          no account has the address
  #   :unconfirmed  an account with a password and a session, never confirmed
  #   :confirmed    the same, confirmed, with an exclusive email proof
  #   :linked       the :confirmed one with this provider identity already linked; the provider
  #                 now gives another address
  #   :no_address   the provider gives none
  #
  # Columns after `require` (the setting):
  #   confirmed  `confirmed_at` is set afterwards (nil: there is no account)
  #   proof      :oauth      a new exclusive proof by "oauth"
  #              :kept       the exclusive proof the account had, untouched
  #              :withdrawn  that proof with the exclusive mark taken off
  #   password   the account's old password still works, or was replaced
  #   sessions   the account's old session
  #   mail       sent during the sign-in
  #   welcome    the welcome email's job was enqueued (the site has it switched on here)
  #   google     `google_email`: :sent is the address the provider gave
  #   link       the stored link's `provider_email`: :sent as above, :stored the one it had
  # `any` stands for both true and false.
  #
  # A signed-in row also stores the link and the avatar address, a refused one neither.
  @rows table.("""
        case        provider verified require result     confirmed proof     password sessions mail         welcome google link
        new         google   true     any     signed_in  true      oauth     -        -        -            yes     sent   sent
        new         google   false    any     signed_in  false     none      -        -        confirmation -       sent   sent
        new         github   true     any     signed_in  true      oauth     -        -        -            yes     -      sent
        new         github   false    any     signed_in  false     none      -        -        confirmation -       -      sent
        new         facebook true     any     signed_in  true      none      -        -        -            yes     -      sent
        new         facebook false    any     signed_in  false     none      -        -        confirmation -       -      sent
        unconfirmed google   true     any     signed_in  true      oauth     reset    ended    -            yes     sent   sent
        unconfirmed google   false    true    unverified false     none      kept     alive    -            -       -      -
        unconfirmed google   false    false   signed_in  true      none      reset    ended    -            yes     sent   sent
        unconfirmed github   true     any     signed_in  true      oauth     reset    ended    -            yes     -      sent
        unconfirmed github   false    true    unverified false     none      kept     alive    -            -       -      -
        unconfirmed github   false    false   signed_in  true      none      reset    ended    -            yes     -      sent
        unconfirmed facebook true     any     signed_in  true      none      reset    ended    -            yes     -      sent
        unconfirmed facebook false    true    unverified false     none      kept     alive    -            -       -      -
        unconfirmed facebook false    false   signed_in  true      none      reset    ended    -            yes     -      sent
        confirmed   google   true     any     signed_in  true      oauth     kept     alive    -            -       sent   sent
        confirmed   google   false    true    unverified true      kept      kept     alive    -            -       -      -
        confirmed   google   false    false   signed_in  true      withdrawn kept     alive    -            -       sent   sent
        confirmed   github   true     any     signed_in  true      oauth     kept     alive    -            -       -      sent
        confirmed   github   false    true    unverified true      kept      kept     alive    -            -       -      -
        confirmed   github   false    false   signed_in  true      withdrawn kept     alive    -            -       -      sent
        confirmed   facebook true     any     signed_in  true      withdrawn kept     alive    -            -       -      sent
        confirmed   facebook false    true    unverified true      kept      kept     alive    -            -       -      -
        confirmed   facebook false    false   signed_in  true      withdrawn kept     alive    -            -       -      sent
        linked      google   any      any     signed_in  true      kept      kept     alive    -            -       sent   sent
        linked      github   any      any     signed_in  true      kept      kept     alive    -            -       -      sent
        linked      facebook any      any     signed_in  true      kept      kept     alive    -            -       -      sent
        no_address  google   any      any     no_address -         -         -        -        -            -       -      -
        no_address  github   any      any     no_address -         -         -        -        -            -       -      -
        no_address  facebook any      any     no_address -         -         -        -        -            -       -      -
        """)

  # GitHub's strategy reports only a verified address, so on the way through /callback an
  # unverified one is no address at all. These replace the rows above for that path.
  @through_callback table.("""
                    case        provider verified require result     confirmed proof     password sessions mail         welcome google link
                    new         github   false    any     no_address -         -         -        -        -            -       -      -
                    unconfirmed github   false    any     no_address false     none      kept     alive    -            -       -      -
                    confirmed   github   false    any     no_address true      kept      kept     alive    -            -       -      -
                    linked      github   false    any     signed_in  true      kept      kept     alive    -            -       -      stored
                    """)

  setup do
    setup_providers()
    set(WelcomeEmail.setting_key(), true)

    # No Oban runs under `mix test`; `:manual` inserts the job row without running it.
    start_supervised!(
      {Oban, name: Oban, repo: PhoenixKit.Test.Repo, testing: :manual, queues: [], plugins: []}
    )

    :ok
  end

  for path <- [:callback, :functions],
      {kind, provider, verified, require, _, _, _, _, _, _, _, _, _} = row <- @rows,
      verified <- if(verified == :any, do: [true, false], else: [verified]),
      require <- if(require == :any, do: [true, false], else: [require]) do
    override =
      Enum.find(
        @through_callback,
        &match?({^kind, ^provider, ^verified, _, _, _, _, _, _, _, _, _, _}, &1)
      )

    expected = if path == :callback and override, do: override, else: row

    @tag path: path
    test "#{path}: #{kind} #{provider}, verified #{verified}, required #{require}", %{
      conn: conn
    } do
      run_row(conn, unquote(path), unquote(Macro.escape(expected)), {
        unquote(verified),
        unquote(require)
      })
    end
  end

  # ── The parts the table does not show ──────────────────────────────

  describe "the stored link" do
    for path <- [:callback, :functions], provider <- [:google, :github, :facebook] do
      test "#{path}: #{provider} keeps uid, tokens and the raw answer", %{conn: conn} do
        path = unquote(path)
        provider = unquote(provider)
        person = FakeOAuthProvider.person(provider)
        before = System.os_time(:second)

        assert {:signed_in, user} = enter(conn, path, person)

        link = Repo.get_by!(OAuthProvider, provider: to_string(provider))
        assert link.user_uuid == user.uuid
        assert link.provider_uid == to_string(person.uid)
        assert link.provider_email == person.email
        assert link.access_token == person.access_token

        assert_credentials(link, provider, person, before)
        assert_raw_data(link.raw_data, provider, path, person)
      end
    end

    test "a second sign-in updates the link in place", %{conn: conn} do
      person = FakeOAuthProvider.person(:google)
      assert {:signed_in, _} = enter(conn, :callback, person)
      first = Repo.get_by!(OAuthProvider, provider: "google")

      later = %{person | access_token: "later-token", refresh_token: "later-refresh"}
      assert {:signed_in, _} = enter(conn, :callback, later)

      assert [second] = Repo.all(OAuthProvider)
      assert second.uuid == first.uuid
      assert second.inserted_at == first.inserted_at
      assert second.access_token == "later-token"
      assert second.refresh_token == "later-refresh"
    end
  end

  describe "what is already on the account" do
    for path <- [:callback, :functions] do
      test "#{path}: an uploaded avatar is not replaced", %{conn: conn} do
        person = FakeOAuthProvider.person(:google)
        user = account(:confirmed, person.email)
        {:ok, _} = Auth.set_user_custom_field(user, "avatar_file_uuid", UUIDv7.generate())

        assert {:signed_in, signed_in} = enter(conn, unquote(path), person)

        refute Map.has_key?(reload(signed_in).custom_fields, "oauth_avatar_url")
      end

      test "#{path}: a typed google_email is not replaced", %{conn: conn} do
        person = FakeOAuthProvider.person(:google)
        user = account(:confirmed, person.email)
        {:ok, _} = Auth.update_user_profile(user, %{google_email: "typed@example.com"})

        assert {:signed_in, signed_in} = enter(conn, unquote(path), person)

        assert reload(signed_in).google_email == "typed@example.com"
      end

      test "#{path}: a confirmed account without a proof gets one that is not exclusive", %{
        conn: conn
      } do
        person = FakeOAuthProvider.person(:google)
        {:ok, user} = Auth.admin_confirm_user(register(person.email))

        assert {:signed_in, _} = enter(conn, unquote(path), person)

        assert %{method: "oauth", exclusive: false} = Auth.email_proof(reload(user))
      end

      test "#{path}: a linked sign-in with the account's own address records the proof", %{
        conn: conn
      } do
        person = FakeOAuthProvider.person(:google)
        user = account(:confirmed, person.email)
        link(user, person, person.email)

        assert {:signed_in, _} = enter(conn, unquote(path), person)

        assert %{method: "oauth", exclusive: true} = Auth.email_proof(reload(user))
      end
    end
  end

  # The account rules and the link are one transaction: attaching confirms the account and
  # ends its sessions before the link is written.
  describe "one transaction" do
    for path <- [:callback, :functions] do
      test "#{path}: attaching disconnects the sessions it ends", %{conn: conn} do
        person = FakeOAuthProvider.person(:google)
        token = session_of_new_account(person)

        assert {:signed_in, _} = enter(conn, unquote(path), person)

        assert_receive %Phoenix.Socket.Broadcast{event: "disconnect"}
        assert session_of(token) == :ended
      end

      test "#{path}: a link that cannot be written leaves the account as it was", %{conn: conn} do
        person = FakeOAuthProvider.person(:google, %{uid: String.duplicate("u", 256)})
        token = session_of_new_account(person)

        assert enter_raw(conn, unquote(path), person) == :rejected_link

        refute_receive %Phoenix.Socket.Broadcast{event: "disconnect"}, 50
        account = by_email(person.email)
        assert account.confirmed_at == nil
        assert password_of(account) == :kept
        assert session_of(token) == :alive
        assert Repo.all(OAuthProvider) == []
      end

      test "#{path}: a link that cannot be written leaves no new account", %{conn: conn} do
        person = FakeOAuthProvider.person(:google, %{uid: String.duplicate("u", 256)})
        users = Repo.aggregate(User, :count)

        assert enter_raw(conn, unquote(path), person) == :rejected_link

        assert Repo.aggregate(User, :count) == users
      end
    end
  end

  describe "find_or_create_user/4 and link_oauth_provider/2" do
    test "a new account is :created and nothing is linked" do
      data = data(FakeOAuthProvider.person(:google))

      assert {:ok, user, :created} = OAuth.find_or_create_user(data)
      assert user.confirmed_at
      assert Repo.all(OAuthProvider) == []
    end

    test "attaching confirms and withdraws the mark, records no proof for a confirmed one" do
      person = FakeOAuthProvider.person(:facebook)
      user = account(:confirmed, person.email)

      assert {:ok, found, :found} = OAuth.find_or_create_user(data(person))

      assert found.uuid == user.uuid
      assert %{method: "magic_link", exclusive: false} = Auth.email_proof(reload(user))
    end

    test "a proven address on a confirmed account records nothing on this call" do
      person = FakeOAuthProvider.person(:google)
      user = account(:confirmed, person.email)

      assert {:ok, _, :found} = OAuth.find_or_create_user(data(person))

      assert %{method: "magic_link", exclusive: true} = Auth.email_proof(reload(user))
    end

    # `link_oauth_provider/2` refuses these too, so through a whole sign-in one guard hides the
    # other: the finding has its own refusal.
    for reached_by <- [:address, :link] do
      test "a service and a managed account reached by #{reached_by} are not found" do
        for {kind, reason} <- [service: :api_only_account, managed: :managed_organization] do
          person = FakeOAuthProvider.person(:google)
          user = refused_account(kind, person.email)
          if unquote(reached_by) == :link, do: link(user, person, person.email)

          assert OAuth.find_or_create_user(data(person)) == {:error, reason}
        end
      end
    end

    test "link_oauth_provider refuses an account whose password changed meanwhile" do
      person = FakeOAuthProvider.person(:google)
      user = account(:confirmed, person.email)
      stale = %{user | hashed_password: "another hash"}

      assert {:error, :account_changed} = OAuth.link_oauth_provider(stale, data(person))
      assert Repo.all(OAuthProvider) == []
    end

    test "link_oauth_provider refuses a service and a managed account" do
      person = FakeOAuthProvider.person(:google)
      user = account(:confirmed, person.email)

      set_columns(user, api_only: true)
      assert {:error, :api_only_account} = OAuth.link_oauth_provider(user, data(person))

      organization = ManagedOrganizationFixtures.organization()

      assert {:error, :managed_organization} =
               OAuth.link_oauth_provider(organization, data(person))

      assert Repo.all(OAuthProvider) == []
    end
  end

  # ── One row ────────────────────────────────────────────────────────

  defp run_row(conn, path, row, {verified, require}) do
    {kind, provider, _, _, result, confirmed, proof, password, sessions, mail, welcome, google,
     link_email} = row

    set("oauth_require_verified_email", require)
    person = FakeOAuthProvider.person(provider, %{verified: verified})
    {person, account, session} = start_from(kind, person)
    users = Repo.aggregate(User, :count)
    welcomes = welcome_jobs()
    mails()

    {got, signed_in} = outcome(enter(conn, path, person))
    after_user = signed_in || (account && reload(account)) || by_email(person.email)

    assert Map.merge(read_back(after_user, person, account, session), %{
             result: got,
             mail: sent_mail(),
             welcome: welcome_jobs() - welcomes,
             link: linked_address(provider, person, account)
           }) == %{
             result: result,
             confirmed: confirmed,
             proof: proof,
             password: password,
             sessions: sessions,
             mail: mail,
             welcome: if(welcome == :yes, do: 1, else: 0),
             google: google,
             link: link_email,
             avatar: result == :signed_in
           }

    # Only a sign-in of somebody new adds an account.
    added = if kind == :new and result == :signed_in, do: 1, else: 0
    assert Repo.aggregate(User, :count) == users + added

    if signed_in && account, do: assert(signed_in.uuid == account.uuid)
  end

  # What the row's account looks like now; nil where there is no account, or none was before.
  defp read_back(nil, _person, _account, _session) do
    %{confirmed: nil, proof: nil, password: nil, sessions: nil, google: nil, avatar: false}
  end

  defp read_back(user, person, account, session) do
    %{
      confirmed: user.confirmed_at != nil,
      proof: proof_of(user),
      password: account && password_of(user),
      sessions: session && session_of(session),
      google: address(user.google_email, person, account),
      avatar: user.custom_fields["oauth_avatar_url"] == person.picture
    }
  end

  defp start_from(:new, person), do: {person, nil, nil}
  defp start_from(:no_address, person), do: {%{person | email: nil}, nil, nil}

  defp start_from(:linked, person) do
    account = account(:confirmed, person.email)
    link(account, person, account.email)
    token = Auth.generate_user_session_token(account)

    {%{person | email: "other_" <> person.email}, account, token}
  end

  defp start_from(kind, person) do
    account = account(kind, person.email)
    {person, account, Auth.generate_user_session_token(account)}
  end

  defp register(email) do
    {:ok, user} =
      Auth.register_user(
        %{email: email, password: @password},
        RateLimitIsolation.unique_ip()
      )

    user
  end

  defp account(:unconfirmed, email), do: reload(register(email))

  # Confirmed by an administrator, so the password stays, then given the proof a magic link
  # would have left.
  defp account(:confirmed, email) do
    {:ok, user} = Auth.admin_confirm_user(register(email))
    set_columns(user, email_proof: EmailProof.new(user.email, "magic_link", true))
    reload(user)
  end

  defp refused_account(:service, email) do
    user = account(:confirmed, email)
    set_columns(user, api_only: true)
    reload(user)
  end

  defp refused_account(:managed, email),
    do: ManagedOrganizationFixtures.organization(%{email: email})

  defp link(user, person, email) do
    %OAuthProvider{}
    |> OAuthProvider.changeset(%{
      user_uuid: user.uuid,
      provider: to_string(person.provider),
      provider_uid: to_string(person.uid),
      provider_email: email,
      access_token: "old-token"
    })
    |> Repo.insert!()
  end

  defp set_columns(user, columns),
    do: Repo.update_all(from(u in User, where: u.uuid == ^user.uuid), set: columns)

  defp reload(user), do: Repo.get!(User, user.uuid)
  defp by_email(nil), do: nil
  defp by_email(email), do: Auth.get_user_by_email(email)

  # ── The two ways in ────────────────────────────────────────────────

  # `{:signed_in, user}` or the reason of the refusal.
  defp enter(conn, :callback, person) do
    conn = conn |> browser() |> sign_in(person)

    case signed_in_user(conn) do
      nil ->
        assert redirected_to(conn) == log_in_path()
        refusal(person.provider, flash(conn, :error))

      user ->
        assert redirected_to(conn) != log_in_path()
        assert flash(conn, :info) == "Successfully signed in with #{name(person.provider)}!"
        {:signed_in, reload(user)}
    end
  end

  defp enter(_conn, :functions, person) do
    case OAuth.handle_oauth_callback(auth(person), ip_address: RateLimitIsolation.unique_ip()) do
      {:ok, user} -> {:signed_in, reload(user)}
      {:error, :provider_email_unverified} -> :unverified
      {:error, :provider_email_missing} -> :no_address
    end
  end

  defp outcome({:signed_in, user}), do: {:signed_in, user}
  defp outcome(refused), do: {refused, nil}

  defp refusal(provider, message) do
    no_address =
      "#{name(provider)} did not share a verified email address for your account. " <>
        "Verify your email address with #{name(provider)}, or use a different sign-in method."

    unverified =
      "An account already exists for that email address. Sign in with your password first, " <>
        "then connect this provider from your account settings."

    case message do
      ^no_address -> :no_address
      ^unverified -> :unverified
      other -> other
    end
  end

  defp name(:google), do: "Google"
  defp name(:github), do: "GitHub"
  defp name(:facebook), do: "Facebook"

  # What the strategy of the provider builds from the same answers.
  defp auth(person) do
    user =
      case person.provider do
        :github ->
          Map.put(
            FakeOAuthProvider.profile(person),
            "emails",
            FakeOAuthProvider.emails(person)
          )

        _ ->
          FakeOAuthProvider.profile(person)
      end

    %Ueberauth.Auth{
      provider: person.provider,
      uid: person.uid,
      info: %Ueberauth.Auth.Info{
        email: person.email,
        first_name: person.first_name,
        last_name: person.last_name,
        image: person.picture
      },
      credentials: credentials(person),
      extra: %Ueberauth.Auth.Extra{
        raw_info: %{
          token: OAuth2.AccessToken.new(FakeOAuthProvider.token_body(person)),
          user: user
        }
      }
    }
  end

  defp credentials(person) do
    token = OAuth2.AccessToken.new(FakeOAuthProvider.token_body(person))

    %Ueberauth.Auth.Credentials{
      token: token.access_token,
      refresh_token: token.refresh_token,
      expires_at: token.expires_at
    }
  end

  # The map the public find and link functions take.
  defp data(person) do
    %{
      provider: to_string(person.provider),
      provider_uid: to_string(person.uid),
      email: person.email,
      first_name: person.first_name,
      last_name: person.last_name,
      image: person.picture,
      access_token: person.access_token,
      refresh_token: nil,
      token_expires_at: nil,
      raw_info: auth(person).extra.raw_info
    }
  end

  # A provider uid over the column's limit: the one refusal that comes after the account rules.
  defp enter_raw(conn, :callback, person) do
    conn = conn |> browser() |> sign_in(person)
    assert signed_in_user(conn) == nil
    assert is_binary(flash(conn, :error))
    :rejected_link
  end

  defp enter_raw(_conn, :functions, person) do
    assert {:error, _} =
             OAuth.handle_oauth_callback(auth(person),
               ip_address: RateLimitIsolation.unique_ip()
             )

    :rejected_link
  end

  defp session_of_new_account(person) do
    token = Auth.generate_user_session_token(account(:unconfirmed, person.email))
    PhoenixKitWeb.Endpoint.subscribe(Sessions.live_socket_id(token))
    token
  end

  # ── What is read back ──────────────────────────────────────────────

  defp proof_of(user) do
    case Auth.email_proof(user) do
      nil ->
        :none

      proof ->
        assert proof.email == String.downcase(user.email)

        case {proof.method, proof.exclusive} do
          {"oauth", true} -> :oauth
          {"magic_link", true} -> :kept
          {"magic_link", false} -> :withdrawn
          other -> other
        end
    end
  end

  defp password_of(user),
    do: if(User.valid_password?(user, @password), do: :kept, else: :reset)

  defp session_of(token),
    do: if(Auth.get_user_by_session_token(token), do: :alive, else: :ended)

  defp welcome_jobs do
    Repo.aggregate(
      from(j in Oban.Job, where: j.worker == "PhoenixKit.Users.WelcomeEmailWorker"),
      :count
    )
  end

  defp sent_mail do
    case mail_kinds() do
      [] -> nil
      [kind] -> kind
      kinds -> kinds
    end
  end

  defp address(nil, _person, _account), do: nil

  defp address(value, person, account) do
    cond do
      value == person.email -> :sent
      account && value == account.email -> :stored
      true -> value
    end
  end

  defp linked_address(provider, person, account) do
    case Repo.get_by(OAuthProvider,
           provider: to_string(provider),
           provider_uid: to_string(person.uid)
         ) do
      nil -> nil
      link -> address(link.provider_email, person, account)
    end
  end

  defp assert_credentials(link, :github, _person, _before) do
    assert link.refresh_token == nil
    assert link.token_expires_at == nil
  end

  defp assert_credentials(link, provider, person, before) do
    {lifetime, refresh} =
      case provider do
        :google -> {3600, person.refresh_token}
        :facebook -> {5_184_000, nil}
      end

    assert link.refresh_token == refresh
    assert_in_delta DateTime.to_unix(link.token_expires_at), before + lifetime, 30
  end

  defp assert_raw_data(raw, provider, path, person) do
    assert %{"image" => image, "raw_info" => %{"token" => token, "user" => user}} = raw
    assert Map.keys(raw) == ["image", "raw_info"]
    assert Map.keys(raw["raw_info"]) |> Enum.sort() == ["token", "user"]
    assert image == person.picture
    assert token["access_token"] == person.access_token

    assert Map.keys(token) |> Enum.sort() ==
             ~w(access_token expires_at other_params refresh_token token_type)

    case {provider, path} do
      {:github, _} ->
        assert user["id"] == person.uid
        assert user["emails"] == FakeOAuthProvider.emails(person)

      {:google, _} ->
        assert user == FakeOAuthProvider.profile(person)

      # Through /callback only the fields the strategy asks the Graph API for come back:
      # the names are not among them.
      {:facebook, :callback} ->
        assert user == Map.drop(FakeOAuthProvider.profile(person), ~w(first_name last_name))

      {:facebook, :functions} ->
        assert user == FakeOAuthProvider.profile(person)
    end
  end
end
