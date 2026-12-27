defmodule PhoenixKit.Notifications.Types do
  @moduledoc """
  Registry of notification types (and optional sub-types) for the per-user
  preferences UI.

  A **type** is a named group of related activity actions a user can toggle as
  one unit (`"account"`, `"posts"`, `"comments"`, …). Core types ship with
  PhoenixKit; external modules contribute more via the optional
  `notification_types/0` callback on `PhoenixKit.Module`.

  A type may declare **sub-types** for finer control — e.g. `"comments"` with
  `"replies"` and `"reactions"`. Sub-type preference keys are the base key and
  the sub key joined by a dot (`"comments.replies"`), mirroring the permission
  system's dotted sub-keys.

  ## Master-switch semantics (NOT the permission cascade)

  The base type is a **master switch evaluated at resolution time only**:

    * base OFF ⇒ every sub-type under it is muted, regardless of the sub's own value;
    * base ON  ⇒ each sub-type follows its own toggle (defaulting to the sub's `default`).

  This is deliberately the OPPOSITE of `PhoenixKit.Users.Permissions`, where a
  sub *implies* its base and grants cascade/normalize the stored set. Here nothing
  cascades and nothing is normalized in storage — a user's per-sub choices are
  preserved when the master is toggled off, so flipping it back on restores them.
  See `PhoenixKit.Notifications.Prefs` for the resolution.

  ## Shape

      %{
        key: "comments",
        label: "Comments",
        description: "Replies and reactions to your comments",
        example: "Anna replied to your comment on “Fit the doors”.",   # optional
        actions: [],                       # base-owned actions (often [] when fully split)
        default: true,
        sub_types: [
          %{key: "comments.replies",   label: "Replies",   actions: ["comment.replied"], default: true},
          %{key: "comments.reactions", label: "Reactions", actions: ["comment.liked", "comment.disliked"], default: true}
        ]
      }

  `visible` (optional, on a base type: `{Module, :function}`) is asked when a
  notification of the type is delivered by email or Telegram, as
  `Module.function(notification, user)`: `false` (or a raise) means the
  reader can no longer see what it is about, so it goes out with its line
  only — no quoted comment, which may have been written when they still
  could (codex, 2026-11-19). Without one, a notification goes out whole.

  `preference_permission` (optional, on a base type) limits its personal
  settings to people with that permission. The type stays registered and
  keeps its saved preferences. The sender still decides who receives it.

  `example` (optional, on a type and on each sub-type) is one concrete case
  the line covers, shown under its description on the settings page, so a
  reader can tell which line sent a given notification ("Fit the doors" is
  marked "Can be started"). Lines without one show their description alone.

  Module authors declare sub keys **bare** (`"replies"`); `normalize/1` composes
  them to `"<type>.<sub>"`. Declared keys must not contain `.` and nesting is one
  level only — offending entries are dropped with a warning. Unknown top-level
  map fields are preserved (a seam for future per-channel / digest metadata).
  Labels and descriptions are shown through `translate/2`, at render, in the
  reader's locale: core's own through `PhoenixKitWeb.Gettext` (registered
  here with `gettext_noop/1`), a module's through the backend it names as
  `gettext_backend:` on its type — its sub-types inherit it. A module that
  names none is shown as declared.
  """

  use Gettext, backend: PhoenixKitWeb.Gettext

  require Logger

  alias PhoenixKit.ModuleRegistry
  alias PhoenixKit.Users.Auth.Scope
  alias PhoenixKit.Users.Auth.User

  @type sub_type :: %{
          optional(:example) => String.t(),
          key: String.t(),
          label: String.t(),
          description: String.t(),
          actions: [String.t()],
          default: boolean()
        }

  @type t :: %{
          optional(:example) => String.t(),
          optional(:preference_permission) => String.t(),
          optional(:visible) => {module(), atom()},
          key: String.t(),
          label: String.t(),
          description: String.t(),
          actions: [String.t()],
          default: boolean(),
          sub_types: [sub_type()]
        }

  @doc """
  Full list of types — core plus module-contributed, normalized, stable order.

  Every registered module counts, enabled or not: this list decides which
  preference an action belongs to and which keys a save may write, and a
  disabled module's stored preferences must survive it. For what a person is
  shown, use `shown/1`.
  """
  @spec list() :: [t()]
  def list, do: build(ModuleRegistry.all_modules())

  @doc """
  The types to show a person: core's and those of the modules that are
  enabled. A disabled module sends nothing, so its types would only be noise.
  """
  @spec shown() :: [t()]
  def shown, do: build(ModuleRegistry.enabled_modules())

  @doc "Personal preferences for a component that only has the user."
  @spec shown_for_user(User.t()) :: [t()]
  def shown_for_user(user), do: shown(Scope.for_user(user))

  @doc "Enabled preference types for an account scope. Without a scope, only unrestricted types appear."
  @spec shown(struct() | nil) :: [t()]
  def shown(scope) do
    Enum.filter(shown(), fn
      %{preference_permission: key} -> Scope.has_module_access?(scope, key)
      _ -> true
    end)
  end

  defp build(modules) do
    core = normalize_all(core_types())
    core_keys = MapSet.new(core, & &1.key)

    extras =
      modules
      |> external_types()
      |> Enum.reject(&MapSet.member?(core_keys, &1.key))
      |> Enum.sort_by(& &1.label)

    core ++ extras
  end

  @doc """
  Whether the reader may still see what a notification is about, by its
  type's `visible` check (see "Shape"). A sub-type's key asks its base. No
  check: `true`. A check that raises or exits: `false` — the safe answer
  when the module cannot say.
  """
  @spec still_visible?(String.t() | nil, term(), term()) :: boolean()
  def still_visible?(type_key, notification, user) when is_binary(type_key) do
    case find(parent_type_key(type_key) || type_key) do
      %{visible: {mod, fun}} when is_atom(mod) and is_atom(fun) ->
        apply(mod, fun, [notification, user]) == true

      _ ->
        true
    end
  rescue
    _ -> false
  catch
    # A throw too: no answer is "no" (codex, 2026-11-20).
    _kind, _reason -> false
  end

  def still_visible?(_type_key, _notification, _user), do: true

  @doc "Look up a base type by its key. Returns `nil` when not registered (base keys only)."
  @spec find(String.t()) :: t() | nil
  def find(key) when is_binary(key) do
    Enum.find(list(), &(&1.key == key))
  end

  @doc """
  Resolves an action to the **most-specific** preference key that owns it — a
  sub-type's dotted key when a sub-type claims it, otherwise the base type key,
  otherwise `nil`.

  Backed by a deterministic action→key index (`action_index/0`): sub-types are
  indexed before their base (so a sub wins over its base), and the FIRST claim of
  an action wins globally (a later duplicate claim is ignored with a warning).
  `nil` for unclaimed actions preserves the caller's fail-open behaviour.
  """
  @spec key_for_action(String.t()) :: String.t() | nil
  def key_for_action(action) when is_binary(action), do: Map.get(action_index(), action)
  def key_for_action(_), do: nil

  @doc """
  Resolves an action to the key of its owning **base** type (back-compat).

  Used by `Prefs.user_wants_type?/2`. Returns the base key even when a sub-type
  owns the action.
  """
  @spec type_for_action(String.t()) :: String.t() | nil
  def type_for_action(action) when is_binary(action) do
    case key_for_action(action) do
      nil -> nil
      key -> parent_type_key(key) || key
    end
  end

  def type_for_action(_), do: nil

  @doc """
  Every valid preference key — each base key followed by its sub keys, de-duped,
  stable order. Used to sanitize saves and to build the pause-all set.
  """
  @spec all_pref_keys() :: [String.t()]
  def all_pref_keys, do: pref_keys(list())

  @doc "Preference keys of the given types, including their sub-types."
  @spec pref_keys([t()]) :: [String.t()]
  def pref_keys(types) do
    types
    |> Enum.flat_map(fn t -> [t.key | Enum.map(t.sub_types, & &1.key)] end)
    |> Enum.uniq()
  end

  @doc "The base type keys only (no sub keys) — the master switches."
  @spec base_keys() :: [String.t()]
  def base_keys, do: Enum.map(list(), & &1.key)

  @doc """
  Base type key for a dotted sub key (`"comments.replies"` → `"comments"`).

  Returns `nil` for a base key or an unkeyed value. Safe because declared keys
  are `.`-free and nesting is one level (enforced in `normalize/1`).
  """
  @spec parent_type_key(String.t()) :: String.t() | nil
  def parent_type_key(key) when is_binary(key) do
    case String.split(key, ".", parts: 2) do
      [_base] -> nil
      [base, _sub] -> base
    end
  end

  def parent_type_key(_), do: nil

  @doc """
  Default-enabled flag for a base OR dotted key.

  TOTAL by contract: an unknown key returns `true` (the fail-open backstop —
  a `false`/`nil` here would let `master AND sub` go silently falsy).
  """
  @spec default_for(String.t()) :: boolean()
  def default_for(key) when is_binary(key) do
    case find_key_meta(key) do
      %{default: default} -> !!default
      _ -> true
    end
  end

  def default_for(_), do: true

  @doc """
  A type's or sub-type's `:label`, `:description` or `:example` in the current Gettext
  locale — through the backend the type names (`gettext_backend:`), else
  core's. Text the backend has no translation for comes back as declared.
  """
  @spec translate(map(), :label | :description | :example) :: String.t()
  def translate(type, field) when field in [:label, :description, :example] do
    case Map.get(type, field) do
      text when is_binary(text) and text != "" ->
        Gettext.gettext(Map.get(type, :gettext_backend) || PhoenixKitWeb.Gettext, text)

      _ ->
        ""
    end
  rescue
    _ -> Map.get(type, field) || ""
  end

  @doc """
  The setting line a preference key names, as a reader sees it: the
  type's label, and for a sub-type the type's and its own joined
  ("Projects › Your turn"), translated. nil for a key no registered type
  has. What a notification's "why you got this" line names.
  """
  @spec line_label(String.t() | nil) :: String.t() | nil
  def line_label(key) when is_binary(key) do
    case parent_type_key(key) do
      nil ->
        with %{} = type <- find(key), do: translate(type, :label)

      base ->
        with %{} = type <- find(base),
             %{} = sub <- Enum.find(type.sub_types, &(&1.key == key)) do
          translate(type, :label) <> " › " <> translate(sub, :label)
        end
    end
  end

  def line_label(_), do: nil

  # ── Core types ───────────────────────────────────────────────────────

  defp core_types do
    [
      %{
        key: "security",
        label: gettext_noop("Security"),
        description:
          gettext_noop(
            "New sign-ins to your account from a new device or country, and sessions opened on your account by someone else"
          ),
        example: gettext_noop("You signed in from a new phone in Tallinn."),
        actions: [
          "user.new_login_detected",
          "session.account_added",
          "session.impersonated",
          "user.passkey_added",
          "user.passkey_removed"
        ],
        default: true
      },
      %{
        key: "account",
        label: gettext_noop("Account"),
        description:
          gettext_noop("Password, email, role, timezone and profile changes made to your account"),
        example: gettext_noop("An administrator gave you the Editor role."),
        actions: [
          "user.password_changed",
          "user.password_reset",
          "user.email_changed",
          "user.email_confirmed",
          "user.email_unconfirmed",
          "user.status_changed",
          "user.roles_updated",
          "user.profile_updated",
          "user.timezone_mismatch",
          "organization.manager_added",
          "organization.manager_changed",
          "organization.manager_removed",
          "user.avatar_changed",
          "user.avatar_crop_changed",
          "user.note_created",
          "user.note_updated",
          "user.note_deleted"
        ],
        default: true
      },
      %{
        key: "posts",
        label: gettext_noop("Posts"),
        description: gettext_noop("Likes, comments, mentions, and shares on your posts"),
        # Fully split — every post.* action is owned by a sub-type below; the
        # base acts purely as the master switch.
        actions: [],
        default: true,
        sub_types: [
          %{
            key: "likes",
            label: gettext_noop("Likes"),
            description: gettext_noop("Likes on your posts"),
            actions: ["post.liked", "post.disliked"],
            default: true
          },
          %{
            key: "comments",
            label: gettext_noop("Comments"),
            description: gettext_noop("Comments on your posts"),
            example: gettext_noop("Anna commented on your post “Spring update”."),
            actions: ["post.commented"],
            default: true
          },
          %{
            key: "mentions",
            label: gettext_noop("Mentions"),
            description: gettext_noop("Mentions of you in posts"),
            actions: ["post.mentioned"],
            default: true
          },
          %{
            key: "shares",
            label: gettext_noop("Shares"),
            description: gettext_noop("Shares of your posts"),
            actions: ["post.shared"],
            default: true
          }
        ]
      },
      %{
        key: "comments",
        label: gettext_noop("Comments"),
        description: gettext_noop("Replies and reactions to your comments"),
        actions: [],
        default: true,
        sub_types: [
          %{
            key: "replies",
            label: gettext_noop("Replies"),
            description: gettext_noop("Replies to your comments"),
            example: gettext_noop("Anna replied to your comment."),
            actions: ["comment.replied"],
            default: true
          },
          %{
            key: "reactions",
            label: gettext_noop("Reactions"),
            description: gettext_noop("Likes and reactions to your comments"),
            actions: ["comment.liked", "comment.disliked"],
            default: true
          }
        ]
      },
      # `PhoenixKit.Mentions.notify/2`: an @ ping from any module (a comment,
      # a task, a description). A type of its own so it can be muted, and so
      # it can be routed to email or another channel at all — routing is
      # fail-closed, and an action no type owns never leaves the inbox.
      %{
        key: "mentions",
        label: gettext_noop("Mentions"),
        description: gettext_noop("When someone mentions you with @"),
        example: gettext_noop("Max wrote “@Anna, can you check this?” in a comment."),
        actions: ["mention.created"],
        default: true,
        # Asked again at delivery: a queued email or push to someone who lost
        # access in between carries the line, not the quote.
        visible: {PhoenixKit.Mentions, :still_visible?}
      },
      # Posted straight to the watchers (`PhoenixKit.Integrations.Watchers`),
      # so it owns no activity action.
      %{
        key: "integrations",
        preference_permission: "integrations_system",
        label: gettext_noop("Connections stopped working"),
        description:
          gettext_noop(
            "A connection made by signing in to an account (Google and the like) stopped working and needs to be connected again. It is noticed at the first request that is refused."
          ),
        example: gettext_noop("The connection “Google Drive” stopped working."),
        actions: [],
        default: true
      }
    ]
  end

  # ── External module contributions ───────────────────────────────────

  defp external_types(modules) do
    modules
    |> Enum.flat_map(fn mod ->
      if Code.ensure_loaded?(mod) and function_exported?(mod, :notification_types, 0) do
        safe_collect(mod)
      else
        []
      end
    end)
    |> normalize_all()
  end

  defp safe_collect(mod) do
    List.wrap(mod.notification_types())
  rescue
    e ->
      Logger.warning(
        "[Notifications.Types] #{inspect(mod)}.notification_types/0 failed: #{Exception.message(e)}"
      )

      []
  catch
    kind, _reason ->
      Logger.warning("[Notifications.Types] #{inspect(mod)}.notification_types/0 failed: #{kind}")
      []
  end

  # ── Normalization ────────────────────────────────────────────────────

  defp normalize_all(types) do
    types
    |> Enum.map(&normalize/1)
    |> Enum.reject(&is_nil/1)
  end

  # Overlay validated fields onto the input map (not a fresh map) so unknown
  # top-level fields (future :channels / :digest / :aggregatable) survive — a seam.
  defp normalize(%{key: k, label: l} = type) when is_binary(k) and is_binary(l) do
    if String.contains?(k, ".") do
      Logger.warning("[Notifications.Types] dropping type with '.' in key: #{inspect(k)}")
      nil
    else
      Map.merge(type, %{
        key: k,
        label: l,
        description: Map.get(type, :description, ""),
        actions: type |> Map.get(:actions, []) |> Enum.filter(&is_binary/1),
        default: Map.get(type, :default, true) == true,
        sub_types:
          type
          |> Map.get(:sub_types, [])
          |> inherit_backend(Map.get(type, :gettext_backend))
          |> normalize_subs(k)
      })
    end
  end

  defp normalize(other) do
    Logger.warning("[Notifications.Types] dropping malformed type: #{inspect(other)}")
    nil
  end

  defp inherit_backend(subs, backend)
       when is_list(subs) and is_atom(backend) and not is_nil(backend),
       do:
         Enum.map(subs, &if(is_map(&1), do: Map.put_new(&1, :gettext_backend, backend), else: &1))

  defp inherit_backend(subs, _backend), do: subs

  defp normalize_subs(subs, base_key) when is_list(subs) do
    subs
    |> Enum.map(&normalize_sub(&1, base_key))
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq_by(& &1.key)
  end

  defp normalize_subs(_subs, _base_key), do: []

  defp normalize_sub(%{key: k, label: l} = sub, base_key) when is_binary(k) and is_binary(l) do
    if String.contains?(k, ".") do
      Logger.warning(
        "[Notifications.Types] dropping sub-type with '.' in key #{inspect(k)} under #{inspect(base_key)}"
      )

      nil
    else
      Map.merge(sub, %{
        key: "#{base_key}.#{k}",
        label: l,
        description: Map.get(sub, :description, ""),
        actions: sub |> Map.get(:actions, []) |> Enum.filter(&is_binary/1),
        default: Map.get(sub, :default, true) == true
      })
    end
  end

  defp normalize_sub(other, base_key) do
    Logger.warning(
      "[Notifications.Types] dropping malformed sub-type under #{inspect(base_key)}: #{inspect(other)}"
    )

    nil
  end

  # ── Resolution internals ─────────────────────────────────────────────

  # action → most-specific key. Sub-types indexed before their base so a sub
  # wins; first claim of an action wins globally (later duplicate → warn + keep).
  defp action_index do
    Enum.reduce(list(), %{}, fn type, acc ->
      acc = Enum.reduce(type.sub_types, acc, &index_action_owner(&2, &1.actions, &1.key))
      index_action_owner(acc, type.actions, type.key)
    end)
  end

  defp index_action_owner(acc, actions, key) do
    Enum.reduce(actions, acc, fn action, acc ->
      case Map.get(acc, action) do
        nil ->
          Map.put(acc, action, key)

        ^key ->
          acc

        existing ->
          Logger.warning(
            "[Notifications.Types] action #{inspect(action)} claimed by both " <>
              "#{inspect(existing)} and #{inspect(key)}; keeping #{inspect(existing)}"
          )

          acc
      end
    end)
  end

  # The type OR sub-type metadata map for a key (base or dotted); nil if unknown.
  defp find_key_meta(key) do
    Enum.find_value(list(), fn type ->
      if type.key == key, do: type, else: Enum.find(type.sub_types, &(&1.key == key))
    end)
  end
end
