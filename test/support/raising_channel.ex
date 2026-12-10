defmodule PhoenixKit.Test.RaisingChannel do
  @moduledoc """
  A notification channel whose every callback fails (key `"raising"`; `key/0`
  itself answers, or the registry would drop the channel before anything is
  asked of it). Half raise, half exit: a dead pool exits, it does not raise.
  """

  @behaviour PhoenixKit.Notifications.Channel

  @impl true
  def key, do: "raising"

  @impl true
  def label, do: raise("label failed")

  @impl true
  def icon, do: exit(:icon_failed)

  @impl true
  def configured?(_user_uuid, _config), do: raise("configured? failed")

  @impl true
  def deliver(_envelope, _config), do: raise("deliver failed")

  @impl true
  def connect_path, do: exit(:connect_path_failed)

  @impl true
  def message_spec, do: raise("message_spec failed")
  @impl true
  def message_defaults(_locale), do: exit(:message_defaults_failed)
  @impl true
  def message_preview(_parts, _envelope, _locale), do: raise("message_preview failed")
  @impl true
  def message_note(_parts, _locale), do: exit(:message_note_failed)
end
