defmodule PhoenixKit.Mentions.Users do
  @moduledoc """
  The `@` side of mentions: finding a person to ping.

  Separate from the `#` fan-out because a ping is always a person, and
  people are core's — there is no module to ask and no permission model to
  federate. What there IS is a decision about who may be pinged at all, and
  the rule shipped here is deliberately narrow:

    * only **active, confirmed** accounts (a pending invite cannot be
      pinged into existence, and a deactivated account is not a colleague);
    * only accounts that can reach the admin area at all, since every
      surface a mention currently appears on lives there — pinging a
      customer about an internal note would be the leak, not the feature.

  A caller that knows exactly who belongs in the conversation names them with
  `:people` and answers the second question itself.

  Everyone can search by username or name. Viewers with the users permission
  can also search by email prefix.
  """

  import Ecto.Query

  alias PhoenixKit.RepoHelper
  alias PhoenixKit.Users.Auth.Scope
  alias PhoenixKit.Users.Auth.User
  alias PhoenixKit.Users.Role
  alias PhoenixKit.Users.RoleAssignment
  alias PhoenixKit.Users.RolePermission
  alias PhoenixKitWeb.Components.Core.UserInfo

  @default_limit 8

  defp repo, do: RepoHelper.repo()

  @doc """
  People matching `query`, shaped for the typeahead.

  An empty query returns a short list of candidates rather than nothing:
  opening the picker with `@` and seeing who is around beats a blank box.

  The admin-area rule is evaluated in SQL (Owner/Admin role, or any
  `phoenix_kit_role_permissions` grant), not per-row after fetch. The earlier
  over-fetch + `Scope.for_user/1` filter issued two queries per candidate —
  up to ~128 round trips per keystroke on a full page of results.

  `:only` — a list of user uuids: nobody else is offered. It narrows the rules
  above and never widens them. Absent or `:all`, everyone they allow.

  `:people` — a list of user uuids that takes the place of the admin-area rule:
  everyone on it is offered whatever their roles, as long as the account is
  active, confirmed and not `api_only`, and nobody else is. With `:only` as well,
  those on both lists.
  """
  @spec search(String.t(), keyword()) :: [map()]
  def search(query, opts \\ []) do
    limit = Keyword.get(opts, :limit, @default_limit)

    show_email? = show_email?(opts[:scope])

    from(u in User, as: :user)
    |> where([user: u], u.is_active == true and not u.api_only and not is_nil(u.confirmed_at))
    |> maybe_match(String.trim(query), show_email?)
    |> where_people(Keyword.get(opts, :people, :all))
    |> where_only(Keyword.get(opts, :only, :all))
    |> order_by([user: u], asc: u.username, asc: u.email)
    |> limit(^limit)
    |> repo().all()
    |> Enum.map(&to_result(&1, opts[:scope]))
  rescue
    _ -> []
  catch
    :exit, _ -> []
  end

  defp maybe_match(queryable, "", _), do: queryable

  defp maybe_match(queryable, query, show_email?) do
    contains = "%#{escape_like(query)}%"
    prefix = "#{escape_like(query)}%"

    where(
      queryable,
      [user: u],
      ilike(u.username, ^contains) or ilike(u.first_name, ^contains) or
        ilike(u.last_name, ^contains) or ilike(u.organization_name, ^contains) or
        (^show_email? and
           fragment(
             "? ILIKE ?",
             fragment(
               "CASE WHEN ? THEN ? ELSE ? END",
               u.managed_by_members,
               u.contact_email,
               u.email
             ),
             ^prefix
           ))
    )
  end

  # `%` and `_` in user input are wildcards to LIKE. Without escaping, a
  # single `%` matches every account in the system.
  defp escape_like(value) do
    value
    |> String.replace("\\", "\\\\")
    |> String.replace("%", "\\%")
    |> String.replace("_", "\\_")
  end

  defp where_people(queryable, :all), do: where_pingable(queryable)
  defp where_people(queryable, people), do: where_only(queryable, people)

  # Mirrors `Scope.can_access_admin_area?/1`: Owner or Admin role, OR any
  # module-permission grant on any of the user's roles. Pushed into the WHERE
  # so the typeahead pays one query per keystroke rather than two per
  # candidate. Floor is V135 (permissions table is V53), so the
  # role_permissions EXISTS is always against a real table on a current host.
  defp where_pingable(queryable) do
    roles = Role.system_roles()
    privileged = [roles.owner, roles.admin]

    where(
      queryable,
      [user: u],
      exists(
        from(ra in RoleAssignment,
          join: r in Role,
          on: r.uuid == ra.role_uuid,
          where: ra.user_uuid == parent_as(:user).uuid and r.name in ^privileged,
          select: 1
        )
      ) or
        exists(
          from(rp in RolePermission,
            join: ra in RoleAssignment,
            on: ra.role_uuid == rp.role_uuid,
            where: ra.user_uuid == parent_as(:user).uuid,
            select: 1
          )
        )
    )
  end

  # Anything but a list or `:all` offers nobody: a caller that got its list
  # wrong must not open the search to everyone.
  defp where_only(queryable, :all), do: queryable

  defp where_only(queryable, uuids) when is_list(uuids) do
    uuids =
      Enum.flat_map(uuids, fn uuid ->
        case Ecto.UUID.cast(uuid) do
          {:ok, uuid} -> [uuid]
          :error -> []
        end
      end)

    where(queryable, [user: u], u.uuid in ^uuids)
  end

  defp where_only(queryable, _other), do: where(queryable, false)

  # The row: face, name, and underneath the @username. The email only for a
  # searcher who manages users (the person card's rule, Max 2026-11-25):
  # the title deliberately degrades to a local part, and printing the full
  # address under it for everyone gave back what that was protecting.
  defp to_result(%User{} = user, scope) do
    name = display_name(user)

    %{
      kind: :user,
      type: "user",
      uuid: user.uuid,
      title: name,
      subtitle: subtitle(user, show_email?(scope)),
      avatar: UserInfo.avatar_brief(user, name, scope)
    }
  end

  defp subtitle(user, show_email?) do
    [
      present(user.username) && "@" <> user.username,
      show_email? && present(User.delivery_email(user))
    ]
    |> Enum.filter(&is_binary/1)
    |> case do
      [] -> nil
      parts -> Enum.join(parts, " · ")
    end
  end

  defp present(value) when is_binary(value) and value != "", do: value
  defp present(_), do: nil

  defp show_email?(%Scope{} = scope), do: Scope.has_module_access?(scope, "users")

  defp show_email?(_), do: false

  @doc """
  The label a mention of this user carries — what the author saw when they
  picked, and the fallback when the account is later deleted.
  """
  @spec display_name(User.t()) :: String.t()
  def display_name(%User{} = user), do: User.display_name(user)
end
