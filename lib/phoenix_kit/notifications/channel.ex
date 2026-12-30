defmodule PhoenixKit.Notifications.Channel do
  @moduledoc """
  Behaviour for a notification **delivery channel** — an external destination a
  user can route their notifications to (Telegram, email, …), on top of the
  in-app inbox.

  Channels are pluggable: core ships some, feature modules contribute more via
  `PhoenixKit.Module`'s `notification_channels/0`, and
  `PhoenixKit.Notifications.Channels.list/0` merges them. Adding a channel is
  "implement this behaviour + register it" — the notifications core, the routing
  layer, the delivery worker, and the settings UI all work off the behaviour, so
  none of them change.

  ## Contract shape (why it's built this way)

  - **`deliver/2` takes an `t:envelope/0`, not a raw notification.** The envelope
    is a channel-neutral, already-rendered payload with an **absolute** URL — so a
    channel never reaches into the notification/activity schema and every channel
    gets the same well-formed input. Channels that need more structure (email
    wants subject + HTML) read the extra envelope fields; simple ones use `:text`.
    The recipient's base preference rides in `:locale`. Use `:content_locale`
    for wording lookup. It carries the full dialect or the site's language
    when the recipient has no saved preference.
  - **Results carry a permanent/transient taxonomy.** `deliver/2` returns
    `t:result/0` so the delivery worker can decide retry-vs-give-up generically,
    instead of every channel leaking its own retry policy (e.g. "bot blocked" is
    permanent, a 429/timeout is transient with an optional `retry_after`).
  - **`configured?/2` and `validate_config/1` keep per-user setup out of the
    core.** The router asks `configured?/2` before enqueuing; the settings page
    asks `validate_config/1` before saving.

  The per-user config map (`t:config/0`) is opaque to the core — its shape is the
  channel's business — except that the core stores it under
  `custom_fields["notification_channel:<key>"]` and reads the reserved
  `"enabled"` / `"types"` keys for routing (see
  `PhoenixKit.Notifications.ChannelConfig`).
  """

  @typedoc "A channel's opaque per-user configuration map (string keys, JSONB-safe)."
  @type config :: %{optional(String.t()) => term()}

  @typedoc """
  A channel-neutral, fully-rendered notification ready to deliver.

  `:url` is absolute (or `nil`). `:title` is set for channels that have a
  subject line (email); text-only channels ignore it. `:type_key` /
  `:notification_uuid` are for logging/idempotency, not display.
  `:source_uuid` is the channel's idempotency key: the uuid of the activity or
  notification the delivery job was made for, and for a digest a key derived
  from the recipient, the type, the cadence and the end of the window the
  digest counts (the same on every retry, however late it runs). `:notification_uuid` is nil for an
  activity-driven or digest envelope; `:source_uuid` is not.
  `:reason` is the line that sent it ("You get this because “Projects ›
  Comments” is on.") and `:reason_url` the absolute link where the
  recipient changes it — both optional (nil when no line owns the
  notification); a channel shows them under the message. `:quote` is the
  message the notification carries (`Render.quote/1`), as plain text with
  its writer's name ("Anna Kask: “…”"), nil when there is none; a channel
  shows it under `:text`. `:notification` is what was rendered, with its
  activity loaded; a digest has none. It is there for core's email channel,
  which hands it to the type's own `email` function — a channel that shows
  the notification itself uses the rendered fields.
  """
  @type envelope :: %{
          optional(:content_locale) => String.t(),
          optional(:visible) => boolean(),
          optional(:action_label) => String.t() | nil,
          optional(:reason) => String.t() | nil,
          optional(:quote) => String.t() | nil,
          optional(:reason_url) => String.t() | nil,
          optional(:source_uuid) => String.t() | nil,
          optional(:notification) => PhoenixKit.Notifications.Notification.t(),
          recipient_uuid: String.t(),
          type_key: String.t() | nil,
          notification_uuid: String.t() | nil,
          locale: String.t() | nil,
          icon: String.t(),
          title: String.t() | nil,
          text: String.t(),
          url: String.t() | nil
        }

  @typedoc """
  Delivery outcome.

  - `:ok` — delivered.
  - `{:error, {:permanent, reason}}` — do not retry (bad chat_id, bot blocked,
    revoked connection). The worker gives up and should surface a soft-disable.
  - `{:error, {:transient, reason}}` — retry (network, 5xx, rate limit). The
    optional `retry_after` (ms) hints the backoff.
  - `{:error, {:dropped, reason}}` — this one delivery cannot or must not go
    out, but the channel itself is fine (the recipient has no address yet, the
    address is blocklisted, the outcome of a send is unknown, some of several
    destinations already have the message): give up on it, do not retry, and
    leave the channel switched on.
  """
  @type result ::
          :ok
          | {:error, {:permanent, term()}}
          | {:error, {:dropped, term()}}
          | {:error, {:transient, term()}}
          | {:error, {:transient, term()}, retry_after :: non_neg_integer()}

  @doc "Stable string key identifying the channel (e.g. `\"telegram\"`)."
  @callback key() :: String.t()

  @doc "Human-readable label for the settings UI (e.g. `\"Telegram\"`)."
  @callback label() :: String.t()

  @doc "Heroicon name for the settings UI (e.g. `\"hero-paper-airplane\"`)."
  @callback icon() :: String.t()

  @doc """
  Whether `user_uuid` is fully set up to receive on this channel with `config`
  (e.g. a connection is selected AND a chat_id has been linked). The router
  checks this before enqueuing a delivery.

  Keep it from raising: a raise here fails every delivery job for the channel
  (the worker asks again, so Oban retries it up to the worker's
  `max_attempts` — 5 — before discarding it), costing `max_attempts` failed
  jobs per delivery. Answer `false` when the user is not set up, or cannot be
  told.
  """
  @callback configured?(user_uuid :: String.t(), config()) :: boolean()

  @doc """
  Delivers a rendered `t:envelope/0` for `config`. Runs inside the delivery
  worker (async), so a blocking network call here is fine. MUST resolve any
  credential owner-scoped to `envelope.recipient_uuid` — never trust an owner
  stored in `config`.

  Only `{:error, {:permanent, _}}` stops the channel for the user (it is
  soft-disabled in their config, which the settings page shows with a way to
  turn it back on); `{:error, {:dropped, _}}` gives up on one delivery only. A transient error and a raise are retried,
  and a channel that fails every time is not switched off: it keeps costing
  failed jobs.
  """
  @callback deliver(envelope(), config()) :: result()

  @doc """
  Validates / normalizes a user-submitted config map before it's persisted
  (settings save). Returns the cleaned map or an error. Optional — defaults to
  accepting the map unchanged.
  """
  @callback validate_config(config()) :: {:ok, config()} | {:error, term()}

  @doc """
  Where a user connects this channel (a kit path, `Routes.path/1`-built),
  or nil when it cannot be connected now (Telegram with no site bot
  chosen). The settings table puts a **Connect** link in the header of an
  unconnected channel that answers a path, and leaves out one that
  answers nil. Optional — a channel without it is never offered unconnected.
  """
  @callback connect_path() :: String.t() | nil

  @typedoc """
  What a channel lets an operator write (Settings → Notifications → Messages).

  `parts` are the editable pieces of the message (lower-case names made of
  letters, digits and `_`), `variables` the `{{names}}` the wording may use, and
  `limits` the longest each part may be, in characters.
  """
  @type message_spec :: %{
          parts: [String.t()],
          variables: [String.t()],
          limits: %{optional(String.t()) => pos_integer()}
        }

  @doc """
  The parts an operator may write for this channel's message, the variables
  offered and the longest each part may be. Optional — a channel without it
  has no editable wording and no tab on the Messages page. A spec that does not
  have this shape counts as none.

  Saving is the page's; sending stays the channel's. In `c:deliver/2` it reads
  the saved wording with
  `PhoenixKit.Notifications.Messages.for_message(envelope.type_key, key(), envelope.content_locale)`
  — only the parts someone changed, so it lays them over its own
  `c:message_defaults/1`.
  """
  @callback message_spec() :: message_spec()

  @doc """
  The wording the editor starts from in `locale`, as `%{part => template}`,
  when nothing was saved. Optional.
  """
  @callback message_defaults(locale :: String.t() | nil) :: %{optional(String.t()) => String.t()}

  @doc """
  A plain-text preview of the message built from `parts` (`%{part => template}`,
  what the operator has typed over the defaults) and a sample envelope.
  Optional.

  It runs in the Messages page's own process on every change the operator
  makes, so it must be fast and free of side effects (no network, no writes).
  `parts` is untrusted text typed in the browser and may be longer than the
  limits: the limits are enforced when a wording is saved, not here. The
  sample envelope is a stand-in for a real send: its `recipient_uuid` and
  `type_key` are `nil` (and so are its `notification_uuid` and `source_uuid`),
  the rest carries sample values.
  """
  @callback message_preview(
              parts :: %{optional(String.t()) => String.t()},
              sample_envelope :: map(),
              locale :: String.t() | nil
            ) :: String.t()

  @doc """
  One line shown under the editor (an SMS channel: how many characters and
  segments), recomputed as the operator types; nil for none. Optional.

  Like `c:message_preview/3` it runs in the page's process on every change,
  so it must be fast and free of side effects, and `parts` is untrusted text
  that may be longer than the limits.
  """
  @callback message_note(
              parts :: %{optional(String.t()) => String.t()},
              locale :: String.t() | nil
            ) ::
              String.t() | nil

  @optional_callbacks [
    validate_config: 1,
    connect_path: 0,
    message_spec: 0,
    message_defaults: 1,
    message_preview: 3,
    message_note: 2
  ]
end
