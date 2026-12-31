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

  `shown_to` (optional, `{Module, :function}`, on a type or a sub-type) decides
  who sees the line on the settings screens, where one permission cannot say
  it: `Module.function(scope, key)`, with the full key (`"orders.confirmed"`),
  shows the line only by answering `true`. A raise hides it. Display only: the
  sender still picks who receives a notification. It runs whenever a settings
  screen is opened.

  `channel_defaults` (optional, on a type or a sub-type) is what a channel does
  while the person has stored no choice for the line:
  `%{"email" => true}` sends it by email until they switch it off. A stored
  choice always wins, and a channel not named here stays off, as external
  channels are by default. On a type whose actions all belong to its
  sub-types it only sets their defaults: such a type sends nothing itself.
  (`default` is the inbox's own switch; the two are independent.)

  `render` (optional, `{Module, :function}`, on a type or a sub-type) writes
  the notification for each reader, instead of one text stored for everyone:
  `Module.function(notification, locale)` answers a map with any of `:text`,
  `:title`, `:action`, `:link` and `:icon`. It runs in the reader's language.
  A part left out, or a function that fails, falls back to the stored text
  (`PhoenixKit.Notifications.Render`). The inbox and the bell call it for every
  row they draw, so it must not run slow queries; `notification.activity` is
  loaded.

  `email` (optional, `{Module, :function}`, on a type or a sub-type) replaces
  core's email for one notification:
  `Module.function(notification, user)` answers `{:template, name, variables,
  opts}`, `:default` or `:skip` (`PhoenixKit.Notifications.Channels.Email`).

  A sub-type inherits its type's `shown_to`, `render` and `email`; one that
  names the field itself, `nil` included, does not. `channel_defaults` are
  inherited channel by channel.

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

  ## Hiding types a site does not use

      config :phoenix_kit, :hidden_notification_types, ["posts", "comments.reactions"]

  leaves those types and sub-types out of every settings screen (`shown/0`,
  `shown/1`, Settings → Notification messages). It hides the switch and
  nothing else: `list/0` keeps them, so stored preferences survive, their
  actions still resolve and a digest someone chose earlier still arrives.

  ## The order on the screens

      config :phoenix_kit, :notification_type_order,
        ["orders", "comments", :rest, "account", "security"]

  is the order of the types on those same screens. `:rest` is where the types
  not named go, in their usual order (core's, then the modules' by label);
  without it they follow the named ones. A key no shown type has is ignored,
  a sub-type's included: sub-types keep the order they are declared in. An
  action two types claim still belongs to the first of `list/0`, which this
  setting does not touch.

  ## What is on before a person chooses

      config :phoenix_kit, :notification_type_defaults, %{
        "security" => %{"inapp" => false, "email" => true},
        "mentions" => %{"email" => true}
      }

  is the host's word on the defaults, by type or sub-type key, core's and the
  modules' alike. A key may be written as the atom of the same name
  (`security:`) — the same reading as `:notification_type_order` — and a string
  key wins when both are set. `"inapp"` (or `:inapp`) stands for `default`, any
  other key for that channel in `channel_defaults`, and it works as if the type
  had declared it: a stored choice still wins, a sub-type that names the channel
  itself keeps its own value unless the setting names the sub-type, and what is
  not named stays as declared. A key no type has is ignored.

  ## Events core emails itself

  A new sign-in and a passkey added or removed have an email of their own
  (`PhoenixKit.Users.LoginAlerts`, `PhoenixKit.Users.Passkeys`), sent whatever
  the switches say: it warns of a break-in. The email channel therefore leaves
  these events out (`routed?/2`), or the person would get two. `email_note` is
  the line that says so beside the type's switches.
  """

  use Gettext, backend: PhoenixKitWeb.Gettext

  require Logger

  alias PhoenixKit.ModuleRegistry
  alias PhoenixKit.Users.Auth.Scope
  alias PhoenixKit.Users.Auth.User

  @typedoc "A function a type names: the module and the function's name."
  @type callback :: {module(), atom()}

  @type sub_type :: %{
          optional(:example) => String.t(),
          optional(:shown_to) => callback() | nil,
          optional(:render) => callback() | nil,
          optional(:email) => callback() | nil,
          channel_defaults: %{optional(String.t()) => boolean()},
          key: String.t(),
          label: String.t(),
          description: String.t(),
          actions: [String.t()],
          default: boolean()
        }

  @type t :: %{
          optional(:example) => String.t(),
          optional(:preference_permission) => String.t(),
          optional(:visible) => callback(),
          optional(:shown_to) => callback() | nil,
          optional(:render) => callback() | nil,
          optional(:email) => callback() | nil,
          channel_defaults: %{optional(String.t()) => boolean()},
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
  enabled, without the ones the host hides (see "Hiding types a site does not
  use") and in the order it names ("The order on the screens"). A disabled module sends nothing, so its types would only be noise.
  """
  @spec shown() :: [t()]
  def shown, do: active() |> without_hidden() |> in_order()

  @doc """
  The types that can send something now: core's and those of the enabled
  modules, the ones the host hides included. For delivery code; a screen uses
  `shown/1`.
  """
  @spec active() :: [t()]
  def active, do: build(ModuleRegistry.enabled_modules())

  @doc "`types` without the types and sub-types the host hides."
  @spec without_hidden([t()]) :: [t()]
  def without_hidden(types) do
    case hidden_keys() do
      [] -> types
      hidden -> filter_lines(types, &(&1.key not in hidden))
    end
  end

  @doc """
  `types` in the order the host names (see "The order on the screens"), for a
  screen that does not start from `shown/0`.
  """
  @spec in_order([t()]) :: [t()]
  def in_order(types) do
    case Application.get_env(:phoenix_kit, :notification_type_order, []) do
      [_ | _] = order ->
        # Entries are keys, which are strings: stringify them as
        # `hidden_keys/0` does, so an atom entry is not silently ignored.
        # `:rest` is the marker, not a key.
        order =
          Enum.map(order, fn
            :rest -> :rest
            entry -> to_string(entry)
          end)

        {first, last} = Enum.split_while(order, &(&1 != :rest))
        named = Map.new(types, &{&1.key, &1})
        last = take_named(last, Map.drop(named, first))
        first = take_named(first, named)
        placed = MapSet.new(first ++ last, & &1.key)

        first ++ Enum.reject(types, &MapSet.member?(placed, &1.key)) ++ last

      _ ->
        types
    end
  end

  defp take_named(keys, named) do
    keys |> Enum.uniq() |> Enum.flat_map(&List.wrap(named[&1]))
  end

  @doc "Whether the host hides this type or sub-type, by its own key or its type's."
  @spec hidden?(String.t()) :: boolean()
  def hidden?(key) when is_binary(key) do
    hidden = hidden_keys()
    key in hidden or parent_type_key(key) in hidden
  end

  defp hidden_keys do
    :phoenix_kit
    |> Application.get_env(:hidden_notification_types, [])
    |> List.wrap()
    |> Enum.map(&to_string/1)
  end

  # The types and sub-types `keep?` accepts. A type left with no sub-type and
  # with no action of its own would be a switch for nothing, so it goes too.
  # `keep?` is asked once per type: for `shown/1` it is the host's `shown_to`
  # callback, and asking it twice both doubles its cost and lets a
  # non-deterministic answer keep a type whose sub-types were all dropped.
  defp filter_lines(types, keep?) do
    Enum.flat_map(types, fn type ->
      kept? = keep?.(type)
      subs = if kept?, do: Enum.filter(type.sub_types, keep?), else: []

      cond do
        not kept? -> []
        subs == [] and type.sub_types != [] and type.actions == [] -> []
        true -> [%{type | sub_types: subs}]
      end
    end)
  end

  @doc "Personal preferences for a component that only has the user."
  @spec shown_for_user(User.t()) :: [t()]
  def shown_for_user(user), do: shown(Scope.for_user(user))

  @doc "Enabled preference types for an account scope. Without a scope, only unrestricted types appear."
  @spec shown(struct() | nil) :: [t()]
  def shown(scope) do
    shown()
    |> Enum.filter(fn
      %{preference_permission: key} -> Scope.has_module_access?(scope, key)
      _ -> true
    end)
    |> filter_lines(&shown_to?(&1, scope))
  end

  # A type's `shown_to` check. No answer is "no": a line that cannot say whom it
  # is for is not shown to anyone.
  defp shown_to?(%{shown_to: {mod, fun}, key: key}, scope) do
    apply(mod, fun, [scope, key]) == true
  rescue
    e -> shown_to_failed(mod, fun, inspect(e.__struct__))
  catch
    kind, _reason -> shown_to_failed(mod, fun, to_string(kind))
  end

  defp shown_to?(_line, _scope), do: true

  defp shown_to_failed(mod, fun, what) do
    Logger.warning("[Notifications.Types] #{inspect(mod)}.#{fun}/2 (shown_to) failed: #{what}")
    false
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
  What `channel_key` does with a type or sub-type nobody has chosen for:
  `true` or `false` when the type says so in `channel_defaults`, else `nil`
  (off, as every external channel is by default). Takes a key or the type
  itself, which saves the lookup.
  """
  @spec channel_default(String.t() | map(), String.t()) :: boolean() | nil
  def channel_default(%{channel_defaults: defaults}, channel_key),
    do: Map.get(defaults, channel_key)

  def channel_default(key, channel_key) when is_binary(key) do
    case find_key_meta(key) do
      %{channel_defaults: _} = line -> channel_default(line, channel_key)
      _ -> nil
    end
  end

  @doc "The function a type or sub-type names in `field`, or `nil`."
  @spec callback(String.t() | nil, :render | :email) :: callback() | nil
  def callback(key, field) when is_binary(key) and field in [:render, :email] do
    case find_key_meta(key) do
      %{^field => {_mod, _fun} = callback} -> callback
      _ -> nil
    end
  end

  def callback(_key, _field), do: nil

  # See "Events core emails itself".
  @emailed_by_core ~w(user.new_login_detected user.passkey_added user.passkey_removed)

  @doc """
  Whether a notification of `action` goes out on the channel at all. `false` for
  email on the events core sends an email of its own for.
  """
  @spec routed?(String.t(), String.t()) :: boolean()
  def routed?(action, channel_key),
    do: not (channel_key == "email" and action in @emailed_by_core)

  @doc """
  A type's or sub-type's text (`:label`, `:description`, `:example`,
  `:email_note`) in the current Gettext locale — through the backend the type names (`gettext_backend:`), else
  core's. Text the backend has no translation for comes back as declared.
  """
  @spec translate(map(), :label | :description | :example | :email_note) :: String.t()
  def translate(type, field) when field in [:label, :description, :example, :email_note] do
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
        email_note:
          gettext_noop(
            "Emails about a new sign-in or a change to your passkeys are sent even with Email off here."
          ),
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
      # The message can quote what the callback read. The class is enough.
      Logger.warning(
        "[Notifications.Types] #{inspect(mod)}.notification_types/0 failed: #{inspect(e.__struct__)}"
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
      type = check_callbacks(type)
      {default, host_defaults} = host_defaults(k)
      defaults = type |> channel_defaults() |> Map.merge(host_defaults)
      actions = actions(type)
      sub_types = type |> Map.get(:sub_types, []) |> inherit(type) |> normalize_subs(k, defaults)

      Map.merge(type, %{
        key: k,
        label: l,
        description: Map.get(type, :description, ""),
        actions: actions,
        default: default_or(default, type),
        # A type that is only its sub-types' heading sends nothing itself and
        # has no channel switch: a default of its own could not be undone.
        channel_defaults: if(sub_types != [] and actions == [], do: %{}, else: defaults),
        sub_types: sub_types
      })
    end
  end

  defp normalize(other) do
    Logger.warning("[Notifications.Types] dropping malformed type: #{inspect(other)}")
    nil
  end

  @callbacks [:shown_to, :render, :email]

  # What a sub-type takes over from its type unless it names the field itself.
  defp inherit(subs, type) when is_list(subs) do
    inherited =
      type
      |> Map.take([:gettext_backend | @callbacks])
      |> Map.reject(fn {_field, value} -> is_nil(value) end)

    Enum.map(subs, &if(is_map(&1), do: Map.merge(inherited, &1), else: &1))
  end

  defp inherit(subs, _type), do: subs

  # A callback that is not `{Module, :function}` is dropped, except `shown_to`:
  # losing that one would show a line its module meant to keep from someone, so
  # what is left in its place answers "no" to everyone.
  defp check_callbacks(line) do
    Enum.reduce(@callbacks, line, fn field, line ->
      case Map.get(line, field) do
        nil ->
          line

        {mod, fun} when is_atom(mod) and is_atom(fun) ->
          line

        other ->
          Logger.warning(
            "[Notifications.Types] #{field} of #{inspect(line.key)} is not " <>
              "{Module, :function}: #{inspect(other)}"
          )

          if field == :shown_to,
            do: Map.put(line, field, {__MODULE__, :shown_to_nobody}),
            else: Map.delete(line, field)
      end
    end)
  end

  @doc false
  def shown_to_nobody(_scope, _key), do: false

  # Actions that are not a list are dropped with a warning, as every other
  # malformed field is: one module's typo must not take the whole registry
  # (and with it every notification page and delivery) down.
  defp actions(line) do
    case Map.get(line, :actions, []) do
      list when is_list(list) ->
        Enum.filter(list, &is_binary/1)

      other ->
        Logger.warning(
          "[Notifications.Types] actions of #{inspect(Map.get(line, :key))} is not " <>
            "a list of strings: #{inspect(other)}"
        )

        []
    end
  end

  defp channel_defaults(line) do
    case Map.get(line, :channel_defaults) do
      nil ->
        %{}

      %{} = defaults ->
        {good, bad} =
          Map.split_with(defaults, fn {k, v} -> is_binary(k) and is_boolean(v) end)

        if bad != %{}, do: warn_channel_defaults(line, bad)
        good

      other ->
        warn_channel_defaults(line, other)
        %{}
    end
  end

  # What the host says for this key: the inbox's default (`nil` when it says
  # nothing) and the channels'. See "What is on before a person chooses".
  # A string key wins over the atom of the same name. Either form of a channel
  # key (`"email"` or `:email`) is the switch.
  defp host_defaults(key) do
    with %{} = all <- Application.get_env(:phoenix_kit, :notification_type_defaults),
         %{} = defaults <- fetch_host_defaults(all, key) do
      {good, bad} = Map.split_with(defaults, fn {k, v} -> switch_key?(k) and is_boolean(v) end)
      # Atom keys first, so the string of the same name is the one kept.
      good =
        good
        |> Enum.sort_by(fn {k, _v} -> is_binary(k) end)
        |> Map.new(fn {k, v} -> {to_string(k), v} end)

      if bad != %{}, do: warn_host_defaults(key, bad)
      Map.pop(good, "inapp")
    else
      nil ->
        {nil, %{}}

      other ->
        warn_host_defaults(key, other)
        {nil, %{}}
    end
  end

  # `nil` when this key is not in the setting. The value itself when it is,
  # even when it is not a map, so the caller can warn about it.
  defp fetch_host_defaults(all, key) do
    case Map.fetch(all, key) do
      {:ok, value} -> value
      :error -> fetch_atom_key(all, key)
    end
  end

  defp fetch_atom_key(all, key) do
    case atom_form(key) do
      nil ->
        nil

      atom ->
        case Map.fetch(all, atom) do
          {:ok, value} -> value
          :error -> nil
        end
    end
  end

  # The atom exists only when the host's config (or this code) already used it.
  defp atom_form(key) do
    String.to_existing_atom(key)
  rescue
    ArgumentError -> nil
  end

  defp switch_key?(key) when is_binary(key), do: true
  defp switch_key?(key) when is_atom(key) and key not in [nil, true, false], do: true
  defp switch_key?(_key), do: false

  defp warn_host_defaults(key, bad) do
    Logger.warning(
      "[Notifications.Types] config :notification_type_defaults for #{inspect(key)} takes " <>
        "%{\"inapp\" or a channel => true | false}; ignored: #{inspect(bad)}"
    )
  end

  defp default_or(nil, line), do: Map.get(line, :default, true) == true
  defp default_or(host, _line), do: host

  defp warn_channel_defaults(line, bad) do
    Logger.warning(
      "[Notifications.Types] channel_defaults of #{inspect(line.key)} takes " <>
        "%{\"channel\" => true | false}; ignored: #{inspect(bad)}"
    )
  end

  defp normalize_subs(subs, base_key, base_defaults) when is_list(subs) do
    subs
    |> Enum.map(&normalize_sub(&1, base_key, base_defaults))
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq_by(& &1.key)
  end

  defp normalize_subs(_subs, _base_key, _base_defaults), do: []

  defp normalize_sub(%{key: k, label: l} = sub, base_key, base_defaults)
       when is_binary(k) and is_binary(l) do
    if String.contains?(k, ".") do
      Logger.warning(
        "[Notifications.Types] dropping sub-type with '.' in key #{inspect(k)} under #{inspect(base_key)}"
      )

      nil
    else
      sub = check_callbacks(sub)
      key = "#{base_key}.#{k}"
      {default, host_defaults} = host_defaults(key)

      Map.merge(sub, %{
        key: key,
        label: l,
        description: Map.get(sub, :description, ""),
        actions: actions(sub),
        default: default_or(default, sub),
        channel_defaults:
          base_defaults |> Map.merge(channel_defaults(sub)) |> Map.merge(host_defaults)
      })
    end
  end

  defp normalize_sub(other, base_key, _base_defaults) do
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
