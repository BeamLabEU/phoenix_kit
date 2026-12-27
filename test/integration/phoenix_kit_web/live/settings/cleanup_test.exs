defmodule PhoenixKitWeb.Live.Settings.CleanupTest do
  @moduledoc "Settings → General → Automatic cleanup: the opt-in delete switches."
  use PhoenixKitWeb.ConnCase, async: false

  alias PhoenixKit.Settings
  alias PhoenixKit.Settings.AutomaticDeletions
  alias PhoenixKit.Test.Repo
  alias PhoenixKit.Utils.Routes

  @form "#settings-cleanup-form"

  setup %{conn: conn} do
    {admin, _token} = create_admin_user()

    {:ok, lv, _html} =
      live(log_in_user(conn, admin), Routes.path("/admin/settings/general?tab=cleanup"))

    %{lv: lv}
  end

  defp save(lv, values), do: lv |> form(@form, %{"cleanup" => values}) |> render_submit()

  test "everything is off, and the page's own Save and Reset are not offered", %{lv: lv} do
    refute has_element?(lv, ~s(#{@form} input[type="checkbox"][checked]))
    refute has_element?(lv, ~s([phx-click="reset_to_defaults"]))
    assert has_element?(lv, ~s(#{@form} button[type="submit"][disabled]))
  end

  test "switching one on asks first and writes only what changed", %{lv: lv} do
    values = %{"activity_prune_enabled" => "true", "activity_retention_days" => "30"}

    lv |> form(@form, %{"cleanup" => values}) |> render_change()
    assert has_element?(lv, ~s(#{@form} button[type="submit"][data-confirm]))

    assert save(lv, values) =~ "Settings updated successfully"
    assert Settings.prune_enabled?("activity_prune_enabled")
    assert Settings.get_setting("activity_retention_days") == "30"

    # Untouched: still off, and still following the activity log's days.
    assert Settings.get_setting("notifications_prune_enabled") == nil
    assert Settings.get_setting("notifications_retention_days") == nil

    save(lv, %{"activity_prune_enabled" => "false"})
    refute Settings.prune_enabled?("activity_prune_enabled")
  end

  test "a days value that is no whole number from 1 to 3650 saves nothing", %{lv: lv} do
    for days <- ["0", "-5", "", "1.5", "99999"] do
      html = save(lv, %{"job_runs_prune_enabled" => "true", "job_runs_retention_days" => days})
      assert html =~ "Enter a whole number of days"
    end

    refute Settings.prune_enabled?("job_runs_prune_enabled")
  end

  test "a key the form does not have is ignored", %{lv: lv} do
    lv
    |> element(@form)
    |> render_submit(%{
      "cleanup" => %{
        "trash_auto_empty_enabled" => "true",
        "api_approvals_prune_enabled" => "true"
      }
    })

    assert Settings.prune_enabled?("api_approvals_prune_enabled")
    refute Settings.prune_enabled?("trash_auto_empty_enabled")
  end

  test "malformed change and save events do not crash the page", %{lv: lv} do
    assert lv |> element(@form) |> render_change(%{"cleanup" => "not-a-map"})
    assert lv |> element(@form) |> render_submit(%{"cleanup" => "not-a-map"})
    assert has_element?(lv, @form)
  end

  test "AutomaticDeletions.read_off/2 refuses an invalid prefix safely" do
    assert :error = AutomaticDeletions.read_off(Repo, ~s(public"; DROP TABLE users; --))
  end
end
