defmodule PhoenixKit.Test.DeliverRaisingChannel do
  @moduledoc """
  A notification channel that is set up for everyone (`configured?/2` answers
  true) and then fails in `deliver/2` (key `"deliver_raising"`).
  """

  @behaviour PhoenixKit.Notifications.Channel

  @impl true
  def key, do: "deliver_raising"

  @impl true
  def label, do: "Deliver raising"

  @impl true
  def icon, do: "hero-bolt"

  @impl true
  def configured?(_user_uuid, _config), do: true

  @impl true
  def deliver(_envelope, _config), do: raise("deliver failed")
end
