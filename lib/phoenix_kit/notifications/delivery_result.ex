defmodule PhoenixKit.Notifications.DeliveryResult do
  @moduledoc false
  # What a channel's `deliver/2` answered, read the same way by the job that
  # delivers one notification and the job that delivers one digest.

  alias PhoenixKit.Notifications.ChannelConfig
  alias PhoenixKit.Users.Auth.User

  @type verdict ::
          :ok
          | {:retry, term()}
          | {:snooze, pos_integer()}
          | {:dropped, term()}
          | {:permanent, term()}
          | {:unexpected, term()}

  @spec read(term()) :: verdict()
  def read(:ok), do: :ok
  def read({:error, {:transient, reason}}), do: {:retry, reason}

  def read({:error, {:transient, _reason}, retry_ms}) when is_integer(retry_ms),
    do: {:snooze, max(1, div(retry_ms, 1000))}

  def read({:error, {:dropped, reason}}), do: {:dropped, reason}
  def read({:error, {:permanent, reason}}), do: {:permanent, reason}
  def read(other), do: {:unexpected, other}

  # Turns the channel off and records why, so the user sees it in settings and
  # we stop hammering a dead destination. `reason` is a channel-supplied
  # description or atom (never a raw error carrying a token).
  @spec soft_disable(User.t(), String.t(), term()) :: term()
  def soft_disable(user, channel_key, reason) do
    ChannelConfig.update(user, channel_key, fn config ->
      config
      |> Map.put("enabled", false)
      |> Map.put("status", "disabled")
      |> Map.put("disabled_reason", describe(reason))
    end)
  end

  @spec describe(term()) :: String.t()
  def describe(reason) when is_binary(reason), do: reason
  def describe(reason), do: inspect(reason)
end
