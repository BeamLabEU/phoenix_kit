defmodule Mix.Tasks.PhoenixKit.AutomaticDeletionsNoticeTest do
  @moduledoc """
  Every automatic clean-up is opt-in, and a site upgraded from a release that
  deleted on its own is told it stopped (review D1): `mix phoenix_kit.update`
  prints a notice naming the switches that are off, and the doctor lists them
  on one informational line.
  """
  use PhoenixKit.DataCase, async: false

  alias Mix.Tasks.PhoenixKit.Doctor
  alias Mix.Tasks.PhoenixKit.Update
  alias PhoenixKit.Settings
  alias PhoenixKit.Settings.AutomaticDeletions
  alias PhoenixKit.Test.Repo

  @all ~w(activity_prune_enabled notifications_prune_enabled login_attempt_prune_enabled
          job_runs_prune_enabled bucket_log_prune_enabled trash_auto_empty_enabled
          api_approvals_prune_enabled)

  defp set_all!(value), do: Enum.each(@all, &({:ok, _} = Settings.update_setting(&1, value)))

  test "the list names all seven switches" do
    assert AutomaticDeletions.keys() == @all
  end

  describe "off/1" do
    test "a missing key, \"false\" or a stray value is off; only \"true\" is on" do
      off =
        AutomaticDeletions.off(%{
          "activity_prune_enabled" => "true",
          "trash_auto_empty_enabled" => "1",
          "bucket_log_prune_enabled" => "false"
        })

      keys = Enum.map(off, & &1.key)
      refute "activity_prune_enabled" in keys
      assert "trash_auto_empty_enabled" in keys
      assert "bucket_log_prune_enabled" in keys
      assert length(keys) == 6
    end
  end

  describe "the update notice" do
    test "on a site with no switch set it names every switch, and where to turn it on" do
      notice = Update.automatic_deletions_notice(Repo, "public")

      assert notice =~ "Automatic deletion is off"
      for key <- @all, do: assert(notice =~ key)
      assert notice =~ "Settings → Media"
      assert notice =~ ~s|PhoenixKit.Settings.update_setting("<switch>", "true")|
    end

    test "names only the ones still off" do
      set_all!("true")
      {:ok, _} = Settings.update_setting("trash_auto_empty_enabled", "false")

      notice = Update.automatic_deletions_notice(Repo, "public")
      assert notice =~ "trash_auto_empty_enabled"
      refute notice =~ "activity_prune_enabled"
    end

    test "nothing when every clean-up is on" do
      set_all!("true")
      assert Update.automatic_deletions_notice(Repo, "public") == nil
    end

    test "nothing, and no raise, when the settings cannot be read" do
      assert Update.automatic_deletions_notice(Repo, "no_such_schema") == nil
      assert Update.automatic_deletions_notice(nil, "public") == nil
    end
  end

  describe "the doctor line" do
    test "lists the switches that are off, as a PASS" do
      {:ok, _} = Settings.update_setting("activity_prune_enabled", "true")

      assert {:pass, line} =
               Doctor.automatic_deletions_verdict(AutomaticDeletions.read_off(Repo, "public"))

      assert line =~ "trash_auto_empty_enabled"
      assert line =~ "login_attempt_prune_enabled"
      refute line =~ "activity_prune_enabled"
    end

    test "all on, and unreadable, are still a PASS" do
      set_all!("true")

      assert {:pass, "Every automatic clean-up is switched on."} =
               Doctor.automatic_deletions_verdict(AutomaticDeletions.read_off(Repo, "public"))

      assert {:pass, line} =
               Doctor.automatic_deletions_verdict(
                 AutomaticDeletions.read_off(Repo, "no_such_schema")
               )

      assert line =~ "unreadable"
    end
  end
end
