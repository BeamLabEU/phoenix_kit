defmodule PhoenixKit.Notifications.Routing do
  @moduledoc """
  Decides which external delivery channels a user's notification should go out
  on (the in-app inbox is handled separately, by the creation choke point).

  **External routing is FAIL-CLOSED.** Unlike the fail-open in-app inbox, an
  action that doesn't resolve to a known notification type, or a type that is
  not on for a channel, is NOT delivered externally. A channel is a target only
  when, for that specific type, the user has it `enabled`, the type is on (the
  user's stored choice, else the type's `channel_defaults`:
  `ChannelConfig.type_enabled?/3`), and the channel reports
  `configured?/2` (`Channels.target?/3`: a module's channel that fails when
  asked stays a target, and the delivery job asks it again).
  """

  require Logger

  alias PhoenixKit.Notifications.ChannelConfig
  alias PhoenixKit.Notifications.Channels
  alias PhoenixKit.Notifications.Types

  @typedoc "A resolved delivery target: the channel module + the user's config for it."
  @type target :: {module(), map()}

  @doc """
  Delivery targets for an activity `action` string. Resolves the action to its
  notification type, then delegates to `targets_for_type/2`. Unknown/unmapped
  action ⇒ `[]` (fail-closed — standalone/untyped notifications never route out).
  An event core emails itself never goes to the email channel (`Types.routed?/2`).
  """
  @spec targets_for_action(map(), String.t() | nil) :: [target()]
  def targets_for_action(user, action) when is_binary(action) do
    fail_closed(fn ->
      case Types.key_for_action(action) do
        nil -> []
        type_key -> user |> targets_for_type(type_key) |> Enum.filter(&routed?(&1, action))
      end
    end)
  end

  def targets_for_action(_user, _action), do: []

  defp routed?({channel, _config}, action), do: Types.routed?(action, channel.key())

  @doc """
  Delivery targets for an explicit type key. `nil`/non-binary ⇒ `[]`.
  """
  @spec targets_for_type(map(), String.t() | nil) :: [target()]
  def targets_for_type(user, type_key) when is_binary(type_key) do
    fail_closed(fn ->
      configs = ChannelConfig.all_for(user)

      # `shown/0`, not `list/0`. A disabled module can win a key in `list/0`,
      # and `target?/3` then drops that module. The enabled module that owns
      # the same key among the channels a person can switch would never be asked.
      for channel <- Channels.shown(),
          config = Map.get(configs, channel.key(), %{}),
          ChannelConfig.enabled?(config),
          ChannelConfig.type_enabled?(config, type_key, channel.key()),
          Channels.target?(channel, user_uuid(user), config) do
        {channel, config}
      end
    end)
  end

  def targets_for_type(_user, _type_key), do: []

  # Fail-closed means NO TARGETS, not no notification: a channel that raises
  # when asked costs its own delivery and never the recipient's in-app row —
  # the inbox is the fail-open half and is created independently of routing
  # (`Notifications.do_create/3` inserts it first, on its own). Logged by
  # class only: the message can carry data, and the log is read by admins.
  defp fail_closed(fun) do
    fun.()
  rescue
    e ->
      Logger.warning("[Notifications.Routing] target check failed: #{inspect(e.__struct__)}")
      []
  catch
    :exit, _reason ->
      Logger.warning("[Notifications.Routing] target check failed: exit")
      []

    :throw, _value ->
      Logger.warning("[Notifications.Routing] target check failed: throw")
      []
  end

  @doc """
  Whether ANY external channel wants this action — the cheap check the creation
  choke point uses to decide whether to enqueue delivery even when the in-app
  inbox is muted for the type (Model B: independent destinations).
  """
  @spec any_target?(map(), String.t() | nil) :: boolean()
  def any_target?(user, action), do: targets_for_action(user, action) != []

  defp user_uuid(%{uuid: uuid}), do: uuid
  defp user_uuid(_), do: nil
end
