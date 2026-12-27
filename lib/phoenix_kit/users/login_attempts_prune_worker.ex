defmodule PhoenixKit.Users.LoginAttemptsPruneWorker do
  @moduledoc """
  Oban worker that prunes old failed sign-in buckets, **only once an admin
  has switched it on**.

  Runs daily and deletes nothing unless `login_attempt_prune_enabled` is
  `"true"` (Settings → Authorization → Sessions, "Delete records older than
  the number of days below"; `PhoenixKit.Settings.prune_enabled?/1`). It is
  off on every install, including one that saved `login_attempt_retention_days`
  before the switch existed. Once on, the age is `login_attempt_retention_days`
  (default 90).

  Pruning is by `last_at`, not `first_at` — a bucket that is still being added
  to is still live, however long ago it opened.
  """

  use Oban.Worker,
    queue: :default,
    max_attempts: 3

  alias PhoenixKit.Settings
  alias PhoenixKit.Users.LoginAttempts

  @enabled_key "login_attempt_prune_enabled"

  @doc "The setting that switches the prune on (`\"true\"`); off when missing."
  def enabled_key, do: @enabled_key

  @impl Oban.Worker
  def perform(_job) do
    if Settings.prune_enabled?(@enabled_key) do
      LoginAttempts.prune(LoginAttempts.retention_days())
    end

    :ok
  end
end
