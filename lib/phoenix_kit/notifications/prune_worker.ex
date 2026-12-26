defmodule PhoenixKit.Notifications.PruneWorker do
  @moduledoc """
  Oban worker that deletes old notifications, **only once an admin has
  switched it on**.

  Runs daily (wired from `lib/phoenix_kit/install/oban_config.ex`) and
  deletes nothing unless the setting `notifications_prune_enabled` is
  `"true"` (`PhoenixKit.Settings.prune_enabled?/1`); it is off on every
  install. Once on, the age is `notifications_retention_days` (defaults to
  `activity_retention_days` if unset): a notification goes when its activity
  entry is older than that, a standalone one (a digest summary, `create/1`)
  by its own age.

  The switch is separate from the activity log's (`activity_prune_enabled`),
  but a notification that points at an activity entry is also removed when
  that entry is deleted (the foreign key cascades).
  """

  use Oban.Worker,
    queue: :default,
    max_attempts: 3

  alias PhoenixKit.Notifications
  alias PhoenixKit.Settings

  @enabled_key "notifications_prune_enabled"

  @doc "The setting that switches the prune on (`\"true\"`); off when missing."
  def enabled_key, do: @enabled_key

  @impl Oban.Worker
  def perform(_job) do
    if Settings.prune_enabled?(@enabled_key) do
      Notifications.prune(Notifications.retention_days())
    end

    :ok
  end
end
