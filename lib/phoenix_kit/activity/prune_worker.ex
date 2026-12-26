defmodule PhoenixKit.Activity.PruneWorker do
  @moduledoc """
  Oban worker that prunes old activity entries, **only once an admin has
  switched it on**.

  Runs daily, and deletes nothing unless the setting `activity_prune_enabled`
  is `"true"` (`PhoenixKit.Settings.prune_enabled?/1`). It is off on every
  install, including one that saved an `activity_retention_days` value
  before the switch existed. Once on, entries older than
  `activity_retention_days` (default 90) are deleted, except `permanent`
  ones, which are kept whatever their age.

  Notifications that point at an activity entry go with it (the foreign key
  cascades), so switching this on also empties older inbox rows.
  """

  use Oban.Worker,
    queue: :default,
    max_attempts: 3

  alias PhoenixKit.Activity
  alias PhoenixKit.Settings

  @enabled_key "activity_prune_enabled"

  @doc "The setting that switches the prune on (`\"true\"`); off when missing."
  def enabled_key, do: @enabled_key

  @impl Oban.Worker
  def perform(_job) do
    if Settings.prune_enabled?(@enabled_key) do
      Activity.prune(Activity.retention_days())
    end

    :ok
  end
end
