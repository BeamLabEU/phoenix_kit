defmodule PhoenixKit.Settings.AutomaticDeletions do
  @moduledoc """
  The automatic clean-ups core ships, each behind its own opt-in switch.

  **Every automatic delete in core is off until an admin turns it on**
  (`PhoenixKit.Settings.prune_enabled?/1`): only the exact value `"true"`
  counts, so an upgrade never starts deleting. A site upgrading from a release
  that deleted on its own stops deleting, and `mix phoenix_kit.update` and
  `mix phoenix_kit.doctor` say so, naming the switches that are off. Both read
  them through this module, which is the one list of them: a new automatic
  delete adds its switch here.
  """

  @switches [
    %{
      key: "activity_prune_enabled",
      what: "activity log entries (after activity_retention_days, 90)",
      where: "Settings → General → Automatic cleanup"
    },
    %{
      key: "notifications_prune_enabled",
      what: "notifications (after notifications_retention_days)",
      where: "Settings → General → Automatic cleanup"
    },
    %{
      key: "login_attempt_prune_enabled",
      what: "failed sign-in records (after login_attempt_retention_days, 90)",
      where: "Settings → Authorization"
    },
    %{
      key: "job_runs_prune_enabled",
      what: "finished job runs (after job_runs_retention_days, 90)",
      where: "Settings → General → Automatic cleanup"
    },
    %{
      key: "bucket_log_prune_enabled",
      what: "bucket log entries (after bucket_log_retention_days, 30)",
      where: "Settings → Media"
    },
    %{
      key: "trash_auto_empty_enabled",
      what: "the trash: files, folders and libraries (after trash_retention_days, 30)",
      where: "Settings → Media"
    },
    %{
      key: "api_approvals_prune_enabled",
      what: "decided API approvals (after 30 days)",
      where: "Settings → General → Automatic cleanup"
    }
  ]

  @type switch :: %{key: String.t(), what: String.t(), where: String.t()}

  @doc "Every automatic clean-up switch, in a stable order."
  @spec switches() :: [switch()]
  def switches, do: @switches

  @doc "The setting keys of `switches/0`."
  @spec keys() :: [String.t()]
  def keys, do: Enum.map(@switches, & &1.key)

  @doc """
  The switches that are off, given the stored values (`key => value`). A key
  that is missing, or holds anything but `"true"`, is off.
  """
  @spec off(%{optional(String.t()) => String.t() | nil}) :: [switch()]
  def off(values) when is_map(values),
    do: Enum.reject(@switches, &(Map.get(values, &1.key) == "true"))

  alias PhoenixKit.Migrations.Postgres.Helpers

  @doc """
  Reads the switches straight from the settings table at `prefix` (no cache;
  the Mix tasks run without one). `{:ok, off_switches}`, or `:error` when the
  table cannot be read.
  """
  @spec read_off(module(), String.t() | nil) :: {:ok, [switch()]} | :error
  def read_off(repo, prefix) do
    table =
      case prefix do
        p when p in [nil, "", "public"] ->
          "public."

        p ->
          Helpers.validate_prefix!(p)
          ~s("#{p}".)
      end

    %{rows: rows} =
      repo.query!(
        "SELECT key, value FROM #{table}phoenix_kit_settings WHERE key = ANY($1)",
        [keys()],
        log: false
      )

    {:ok, rows |> Map.new(fn [key, value] -> {key, value} end) |> off()}
  rescue
    _ -> :error
  catch
    _kind, _ -> :error
  end

  @doc """
  The notice `mix phoenix_kit.update` prints after updating: what no longer
  happens on its own, and the switch that turns each back on. `nil` when every
  clean-up is on.
  """
  @spec update_notice([switch()]) :: String.t() | nil
  def update_notice([]), do: nil

  def update_notice(off) when is_list(off) do
    lines =
      Enum.map_join(off, "\n", fn s -> "  - #{s.what}: #{s.key} (#{s.where})" end)

    """
    ℹ️  Automatic deletion is off. PhoenixKit deletes nothing on its own until you switch
    a clean-up on; an older release deleted these on its own, so a site upgrading from it
    has stopped deleting them. Switched off here:
    #{lines}
    Turn one on in the admin page named, or with
    PhoenixKit.Settings.update_setting("<switch>", "true"). Leaving them off keeps the data.
    """
  end

  @doc """
  The doctor's one line: which clean-ups are off. Informational, never a
  warning: off is the intended default.
  """
  @spec doctor_line({:ok, [switch()]} | :error) :: String.t()
  def doctor_line({:ok, []}), do: "Every automatic clean-up is switched on."

  def doctor_line({:ok, off}) do
    "Off (nothing is deleted on its own until switched on): " <>
      Enum.map_join(off, ", ", & &1.key) <> "."
  end

  def doctor_line(:error), do: "Settings unreadable (no database?) — skipping."
end
