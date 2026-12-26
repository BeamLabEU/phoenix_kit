defmodule PhoenixKit.Email.Provider do
  @moduledoc """
  Unified email provider behaviour.

  Covers interception (pre/post send hooks), AWS config,
  and provider detection. The emails package implements this fully.
  The DefaultProvider is a no-op that passes emails through unchanged.

  ## `queues_integration_sends?/0` (optional, not a callback)

  Whether this provider's queue keeps the connection a caller chose.
  `PhoenixKit.Mailer.deliver_via_integration/3` passes the chosen connection as
  `integration_uuid:` in the opts it hands to `maybe_enqueue/2`. A provider whose
  queue re-sends a queued message through that same connection (and fails rather
  than falls back to the site's default one when it is gone) defines a plain
  `queues_integration_sends?/0` returning `true`, and such sends are then offered
  to its queue like any other. Without the function, or with `false`, an
  explicit-connection send is never queued: it goes out inline, on the caller's
  process, the only way core can be sure the chosen connection is used. A
  caller's own `skip_queue: true` (or `queue: false`) always sends inline.
  `deliver_email/2` drops a caller-supplied `:integration_uuid`.

  It is deliberately not a `@callback`: a provider that marks its other
  callbacks with `@impl` would otherwise be warned about this one.
  """

  # Interception
  @callback intercept_before_send(Swoosh.Email.t(), keyword()) :: Swoosh.Email.t()
  @callback handle_after_send(Swoosh.Email.t(), {:ok, any()} | {:error, any()}) :: :ok

  @doc """
  Offers the provider the chance to take delivery over — i.e. queue the message
  instead of sending it on this process.

  Called by `PhoenixKit.Mailer` right after `intercept_before_send/2`, on both
  the integration and the static-mailer path, so a queue covers *every* outgoing
  message and not just the ones a caller routed through the package. Returning
  `{:queued, ref}` means "accepted, do not send now" and `ref` is echoed back to
  the caller as `{:ok, %{id: ref, queued: true}}`; `:continue` means send
  normally.

  Optional: it is skipped when the provider does not export it, so a package
  built against an older core still satisfies this behaviour.

  The message handed here is the **intercepted** one, so whatever
  `intercept_before_send/2` recorded or stamped on it is already in place and
  should be carried through the queue.

  > #### Sending the queued message back out {: .info}
  >
  > The worker passes `already_intercepted: true`, which suppresses the second
  > interception — interception is not required to be idempotent, so core does
  > not run it twice and hope — and implies `skip_queue: true`, so the send is
  > not offered straight back to the queue it came from. Passing `skip_queue:
  > true` as well is harmless and still the clearer thing to write.
  >
  > Against a core that predates `already_intercepted` the opt is simply
  > unknown, the interceptor runs again on the way out, and a provider that
  > creates a tracking row per interception has to recognise its own message
  > (its tracking header is already on the email by then) or it will log the
  > same send twice.
  """
  @callback maybe_enqueue(Swoosh.Email.t(), keyword()) :: :continue | {:queued, term()}

  @optional_callbacks maybe_enqueue: 2

  # AWS config
  @callback get_aws_region() :: String.t()
  @callback get_aws_access_key() :: String.t()
  @callback get_aws_secret_key() :: String.t()
  @callback aws_configured?() :: boolean()

  # Provider detection
  @callback adapter_to_provider_name(atom(), String.t()) :: String.t()

  # Test email (only supported by emails package)
  @callback send_test_tracking_email(String.t(), String.t() | nil) ::
              {:ok, Swoosh.Email.t()} | {:error, any()}

  @doc "Returns the configured email provider module, defaulting to DefaultProvider."
  @spec current() :: module()
  def current do
    Application.get_env(:phoenix_kit, :email_provider, PhoenixKit.Email.DefaultProvider)
  end
end
