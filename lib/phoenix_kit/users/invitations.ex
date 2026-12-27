defmodule PhoenixKit.Users.Invitations do
  @moduledoc """
  Context for organization invitation lifecycle management.

  Handles creating, listing, accepting, declining, and cancelling invitations.

  ## Token Security

  Follows the UserToken pattern:
  - Raw token (32 bytes) is generated with `:crypto.strong_rand_bytes/1`
  - SHA-256 hash is stored in the database
  - URL-safe Base64 encoded raw token is sent via email or flash

  ## Flow

  1. Admin calls `create_invitation/4` — invitation is created, encoded_token returned
  2. For existing users: banner shown via `list_pending_for_email/1` + InvitationHook
  3. For new users: invitation email with registration link containing encoded_token
  4. User accepts via `accept_invitation_by_uuid/3` or declines via `decline_invitation_by_uuid/2`

  ## What acceptance rests on

  The invitation is addressed to an email address, so the accepting account has
  to hold that address provably: it is confirmed. Where email confirmation is
  not required, an account that already existed when the invitation was made, or
  one that presents the invitation's token, is taken too.

  A member invitation also needs its inviter to be an Owner or Admin, both when
  it is made and when it is accepted.
  """

  import Ecto.Query

  use Gettext, backend: PhoenixKitWeb.Gettext

  alias PhoenixKit.RepoHelper
  alias PhoenixKit.Settings
  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Users.Auth.User
  alias PhoenixKit.Users.Auth.UserNotifier
  alias PhoenixKit.Users.ManagedOrganizations.Actor
  alias PhoenixKit.Users.ManagedOrganizations.Invitations, as: ManagerInvitations
  alias PhoenixKit.Users.ManagedOrganizations.Locks
  alias PhoenixKit.Users.OrganizationInvitation
  alias PhoenixKit.Users.Referrals
  alias PhoenixKit.Users.Role
  alias PhoenixKit.Users.Roles
  alias PhoenixKit.Users.ScopeNotifier
  alias PhoenixKit.Utils.RecipientLocale
  alias PhoenixKit.Utils.Routes
  alias PhoenixKit.Utils.UUID, as: UUIDUtils

  @invitation_validity_days 7

  @doc """
  Creates an invitation for the given email to join or manage the organization.

  `kind: :member` (the default) takes the inviting User, who has to be an Owner
  or Admin (`{:error, :forbidden}` otherwise), and `:actor`, the
  `ManagedOrganizations.Actor` of the session asking. With it, only an Owner or
  Admin in their own account may invite, and only into an active organization
  that is not a managed one; anything else, `nil` included, is
  `{:error, :forbidden}` (or the organization's refusal). Without it the call is
  the system's own and the session and the organization are not checked, so pass
  it for anything a user asked for: the invitation is what authorizes the
  acceptance. `kind: :manager`
  takes a ManagedOrganizations.Actor from the trusted signed browser session;
  it resolves the inviting person itself and rechecks the live grant/admin. It also
  takes the link to create on acceptance: `:type`, `:roles` and `:all_roles`, as
  `PhoenixKit.Users.OrganizationManagers` describes.
  Manager responses and duplicate responses are presented generically by the UI.

  Returns `{:ok, invitation, encoded_token}` on success.
  The `encoded_token` must be sent to the invitee (via email for new users,
  or the UI banner handles lookup by invitation uuid for existing users).

  Accepting a member invitation is refused (`:organization_not_found`,
  `:organization_not_active`, `:organization_managed`) when its organization can
  no longer take members.

  ## Validation

  - Cannot invite a user already belonging to an organization
  - Cannot create a duplicate pending invitation from the same org for the same email
  """
  def create_invitation(organization, email, invited_by, opts \\ [])

  def create_invitation(%User{} = organization, email, actor, opts)
      when is_binary(email) do
    case Keyword.get(opts, :kind, :member) do
      :manager ->
        link_opts = Keyword.take(opts, [:type, :roles, :all_roles])
        ManagerInvitations.create(organization.uuid, email, actor, link_opts)

      :member ->
        create_member_invitation(organization, email, actor, Keyword.fetch(opts, :actor))

      _ ->
        {:error, :invalid_kind}
    end
  end

  defp create_member_invitation(org, email, %User{} = inviter, actor) do
    result =
      RepoHelper.repo().transaction(fn ->
        authorize_member_invitation!(org, inviter, actor)

        case insert_member_invitation(org, email, inviter) do
          {:ok, invitation, token} -> {invitation, token}
          {:error, reason} -> RepoHelper.repo().rollback(reason)
        end
      end)

    with {:ok, {invitation, token}} <- result do
      maybe_send_invitation_email(invitation, org, token)
      {:ok, invitation, token}
    end
  end

  defp create_member_invitation(_, _, _, _), do: {:error, :forbidden}

  defp authorize_member_invitation!(_org, _inviter, :error), do: :ok

  defp authorize_member_invitation!(org, inviter, {:ok, actor}) do
    target = Locks.organization!(org.uuid)
    Locks.users!([Actor.person_uuid(actor)], "FOR KEY SHARE")
    authority = actor |> Actor.admin() |> Locks.value!()
    if authority.person_uuid != inviter.uuid, do: RepoHelper.repo().rollback(:forbidden)
    target |> Auth.check_member_target() |> Locks.value!()
  end

  defp insert_member_invitation(organization, email, invited_by) do
    with :ok <- validate_inviter(invited_by.uuid),
         :ok <- validate_invitation_allowed(organization, email) do
      raw_token = :crypto.strong_rand_bytes(32)
      hashed_token = :crypto.hash(:sha256, raw_token)
      encoded_token = Base.url_encode64(raw_token, padding: false)

      expires_at =
        DateTime.utc_now()
        |> DateTime.add(@invitation_validity_days * 24 * 3600, :second)
        |> DateTime.truncate(:second)

      attrs = %{
        organization_uuid: organization.uuid,
        email: email,
        invited_by_uuid: invited_by.uuid,
        token: hashed_token,
        expires_at: expires_at
      }

      changeset = OrganizationInvitation.create_changeset(%OrganizationInvitation{}, attrs)
      repo = RepoHelper.repo()

      case repo.insert(changeset) do
        {:ok, invitation} ->
          {:ok, invitation, encoded_token}

        {:error, changeset} ->
          {:error, changeset}
      end
    end
  end

  @doc """
  Lists member invitations (or `kind: :manager`), ordered by most recent first.
  """
  def list_invitations(organization_uuid, opts \\ []) do
    kind = Keyword.get(opts, :kind, :member)
    repo = RepoHelper.repo()

    from(i in OrganizationInvitation,
      where: i.organization_uuid == ^organization_uuid and i.kind == ^kind,
      order_by: [desc: i.inserted_at]
    )
    |> repo.all()
  end

  @doc """
  Lists pending, non-expired invitations for a given email.
  Preloads the `:organization` association for display in banners.

  The address is compared without regard to case, as `invitee?/2` and the
  account lookup do: the invitation column is plain text, while an account's
  address is `citext` and kept as typed.
  """
  def list_pending_for_email(email) when is_binary(email) do
    repo = RepoHelper.repo()
    now = DateTime.utc_now()
    address = email |> String.trim() |> String.downcase()

    from(i in OrganizationInvitation,
      where:
        fragment("lower(?)", i.email) == ^address and
          i.status == :pending and
          i.expires_at > ^now,
      preload: [:organization, :relationship_type]
    )
    |> repo.all()
  end

  @doc """
  Looks up a pending, non-expired invitation by encoded token.
  Used during registration to show org name and store the token.

  Returns `{:ok, invitation}` or `{:error, :not_found | :invalid_token}`.
  """
  def get_by_token(encoded_token) when is_binary(encoded_token) do
    case Base.url_decode64(encoded_token, padding: false) do
      {:ok, raw_token} ->
        hashed_token = :crypto.hash(:sha256, raw_token)
        repo = RepoHelper.repo()
        now = DateTime.utc_now()

        result =
          from(i in OrganizationInvitation,
            where:
              i.token == ^hashed_token and
                i.status == :pending and
                i.expires_at > ^now,
            preload: [:organization, :relationship_type]
          )
          |> repo.one()

        case result do
          nil -> {:error, :not_found}
          invitation -> {:ok, invitation}
        end

      :error ->
        {:error, :invalid_token}
    end
  end

  @doc """
  Accepts an invitation by UUID in a single transaction.

  Sets invitation status to `:accepted` and links the user to the organization.
  Returns `{:ok, {invitation, user}}` on success.

  ## Errors

  - `{:error, :not_found}` — invitation not found
  - `{:error, :not_pending}` — invitation is not in :pending status
  - `{:error, :not_invitee}` — invitation was addressed to a different email
  - `{:error, :expired}` — invitation has expired
  - `{:error, :unconfirmed}` — the account's address is not proven (see the
    module doc)
  - `{:error, :invitee_not_active_person}` — a member invitation's accepter is
    not an active person acting as themselves
  - `{:error, :invitation_not_authorized}` — a member invitation whose inviter
    is not an Owner or Admin
  - `{:error, reason}` — database or validation error

  ## Options

    * `:token` — the encoded token of the invitation's mail, from the page that
      received it.
  """
  def accept_invitation_by_uuid(invitation_uuid, %User{} = user, opts \\ []) do
    if UUIDUtils.valid?(invitation_uuid),
      do: accept_valid_invitation(invitation_uuid, user, opts),
      else: {:error, :not_found}
  end

  defp accept_valid_invitation(invitation_uuid, user, opts) do
    case RepoHelper.repo().get(OrganizationInvitation, invitation_uuid) do
      nil -> {:error, :not_found}
      %{kind: :manager} = invitation -> ManagerInvitations.accept(invitation, user, opts)
      invitation -> accept_member_invitation(invitation, user, opts)
    end
  end

  defp accept_member_invitation(invitation, user, opts) do
    repo = RepoHelper.repo()

    with {:ok, {_invitation, member}} = accepted <-
           repo.transaction(fn -> do_accept_invitation(repo, invitation, user, opts) end) do
      ScopeNotifier.broadcast_account_changed(member.uuid)
      accepted
    end
  end

  defp validate_member_acceptance(invitation, invitee, opts) do
    cond do
      invitation.status != :pending ->
        {:error, :not_pending}

      # Invitations are email-bound. The uuid arrives from a client event, so
      # without this any signed-in user who learns one could join (or, below,
      # decline) somebody else's invitation.
      not invitee?(invitation, invitee) ->
        {:error, :not_invitee}

      DateTime.compare(DateTime.utc_now(), invitation.expires_at) == :gt ->
        {:error, :expired}

      not active_person?(invitee) ->
        {:error, :invitee_not_active_person}

      not address_proven?(invitation, invitee, opts) ->
        {:error, :unconfirmed}

      true ->
        validate_inviter(invitation.invited_by_uuid, :invitation_not_authorized)
    end
  end

  defp active_person?(%User{
         account_type: "person",
         is_active: true,
         api_only: false,
         managed_by_members: false,
         acting_user_uuid: nil
       }),
       do: true

  defp active_person?(_), do: false

  # A member invitation is the authority its acceptance writes the tie on, so
  # its inviter is an Owner or Admin: by role, on the row as it is now. A
  # deleted inviter authorizes nothing.
  defp validate_inviter(uuid, refusal \\ :forbidden) do
    system = Role.system_roles()

    with %User{} = inviter <- uuid && Auth.get_user(uuid),
         true <- active_person?(inviter),
         true <- Enum.any?(Roles.get_user_roles(inviter), &(&1 in [system.owner, system.admin])) do
      :ok
    else
      _ -> {:error, refusal}
    end
  end

  # Whether the invitation's address is provably the accepting account's. See
  # "What acceptance rests on" in the module doc.
  @doc false
  def address_proven?(%OrganizationInvitation{} = invitation, %User{} = invitee, opts) do
    not is_nil(invitee.confirmed_at) or
      (not Settings.get_boolean_setting("require_email_confirmation", true) and
         (predates?(invitee, invitation) or token_of?(invitation, opts[:token])))
  end

  # Both are whole seconds; the same second does not count as before.
  defp predates?(%User{inserted_at: %DateTime{} = made}, %{inserted_at: %DateTime{} = sent}),
    do: DateTime.compare(made, sent) == :lt

  defp predates?(_, _), do: false

  defp token_of?(%OrganizationInvitation{token: hash}, encoded) when is_binary(encoded) do
    case Base.url_decode64(encoded, padding: false) do
      {:ok, raw} -> Plug.Crypto.secure_compare(:crypto.hash(:sha256, raw), hash)
      :error -> false
    end
  end

  defp token_of?(_, _), do: false

  # Being invited is itself admission under invite-only, and the gate reads
  # *pending* invitations — so accepting one removes the very thing that was
  # admitting this user.
  #
  # Two things have to be true, and doing only the first is not enough: the mark
  # is written BEFORE the invitation is consumed, AND a failed mark aborts the
  # acceptance. Marking first but accepting anyway still strands the invitee —
  # invitation gone, mark absent, nothing left that can satisfy the gate.
  #
  # Only enforced while invite-only is actually on. Failing an organization
  # invitation because a referral bookkeeping write hiccuped, on an install with
  # no referral gate at all, would be absurd. The mark and acceptance commit together.
  @doc false
  def record_admission(user) do
    with {:ok, _marked} <- admitted_user(user), do: :ok
  end

  defp admitted_user(user) do
    case Referrals.mark_satisfied(user, "invitation") do
      {:ok, marked} ->
        {:ok, User.put_session_fields(marked, user)}

      {:error, reason} ->
        if Referrals.access_required?() do
          {:error, {:could_not_record_admission, reason}}
        else
          {:ok, user}
        end
    end
  end

  # The invitation is the authority here. Everything it rests on is read again
  # under locks (person, organization, invitee row, invitation, the order of the
  # manager invitations), so nothing can change between the check and the write.
  defp do_accept_invitation(repo, invitation, user, opts) do
    Locks.person!(user.uuid)
    org = Locks.organization!(invitation.organization_uuid)
    org |> Auth.check_member_target() |> Locks.value!()

    invitee =
      case Locks.users!([user.uuid]) do
        # The session's own fields stay with the account handed back.
        [current] -> User.put_session_fields(current, user)
        _ -> repo.rollback(:invitee_not_active_person)
      end

    locked =
      repo.one(
        from(i in OrganizationInvitation, where: i.uuid == ^invitation.uuid, lock: "FOR UPDATE")
      ) || repo.rollback(:not_found)

    locked |> validate_member_acceptance(invitee, opts) |> Locks.value!()
    invitee = invitee |> admitted_user() |> Locks.value!()

    accepted =
      locked |> OrganizationInvitation.accept_changeset() |> repo.update() |> Locks.value!()

    {accepted, invitee |> Auth.put_organization(org.uuid) |> Locks.value!()}
  end

  @doc """
  Declines an invitation by UUID on behalf of the invitee.

  Only pending invitations addressed to `user`'s email can be declined.
  """
  def decline_invitation_by_uuid(invitation_uuid, %User{} = user) do
    if UUIDUtils.valid?(invitation_uuid),
      do: decline_valid_invitation(invitation_uuid, user),
      else: {:error, :not_found}
  end

  defp decline_valid_invitation(invitation_uuid, user) do
    repo = RepoHelper.repo()

    case repo.get(OrganizationInvitation, invitation_uuid) do
      nil ->
        {:error, :not_found}

      %OrganizationInvitation{} = invitation ->
        ManagerInvitations.decline(invitation, user)
    end
  end

  @doc """
  True when `user`'s email is the one the invitation was sent to
  (case-insensitive).
  """
  def invitee?(%OrganizationInvitation{email: email}, %User{email: user_email})
      when is_binary(email) and is_binary(user_email) do
    String.downcase(String.trim(email)) == String.downcase(String.trim(user_email))
  end

  def invitee?(_, _), do: false

  @doc """
  Legacy trusted-system cancellation of member invitations only.

  Browser callers use `cancel_invitation/3`, which scopes the row and rechecks
  their live authority. This arity refuses manager invitations.

  Only `:pending` invitations can be cancelled.
  """
  def cancel_invitation(invitation_uuid) do
    repo = RepoHelper.repo()

    repo.transaction(fn ->
      case repo.one(
             from(i in OrganizationInvitation,
               where: i.uuid == ^invitation_uuid,
               lock: "FOR UPDATE"
             )
           ) do
        nil ->
          repo.rollback(:not_found)

        %{kind: :manager} ->
          repo.rollback(:forbidden)

        %{status: :pending} = invitation ->
          invitation
          |> OrganizationInvitation.cancel_changeset()
          |> repo.update()
          |> Locks.value!()

        _ ->
          repo.rollback(:not_pending)
      end
    end)
  end

  @doc "Cancels an invitation only within the organization and a live authorized browser."
  def cancel_invitation(actor, organization_uuid, invitation_uuid),
    do:
      ManagerInvitations.cancel(
        actor,
        organization_uuid,
        invitation_uuid
      )

  # Private Helpers

  defp validate_invitation_allowed(organization, email) do
    normalized_email = email |> String.trim() |> String.downcase()
    org_email = (organization.email || "") |> String.trim() |> String.downcase()

    if org_email == normalized_email do
      {:error, :self_invite}
    else
      repo = RepoHelper.repo()

      case repo.get_by(User, email: normalized_email) do
        %User{organization_uuid: org_uuid} when not is_nil(org_uuid) ->
          {:error, dgettext("phoenix_kit", "This user already belongs to an organization")}

        _ ->
          existing? =
            from(i in OrganizationInvitation,
              where:
                i.organization_uuid == ^organization.uuid and
                  fragment("lower(?)", i.email) == ^normalized_email and
                  i.kind == :member and
                  i.status == :pending
            )
            |> repo.exists?()

          if existing? do
            {:error,
             dgettext("phoenix_kit", "A pending invitation already exists for this email")}
          else
            :ok
          end
      end
    end
  end

  defp maybe_send_invitation_email(invitation, organization, encoded_token) do
    repo = RepoHelper.repo()

    case repo.get_by(User, email: invitation.email) do
      nil ->
        # In the language of the mail (an address has no saved one: the
        # site's), not in the inviting admin's.
        url =
          Routes.url("/users/register?invitation=#{encoded_token}",
            locale: RecipientLocale.for_rendering(invitation.email)
          )

        UserNotifier.deliver_organization_invitation(
          invitation.email,
          organization.organization_name,
          url
        )

      _existing_user ->
        # Existing user sees the banner via InvitationHook
        :ok
    end
  end
end
