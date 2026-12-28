defmodule PhoenixKitWeb.Live.Modules.Storage.CreatePathErrorTest do
  @moduledoc """
  What the bucket form says when the folder of a local bucket cannot be made.
  """
  use PhoenixKitWeb.ConnCase, async: false

  import ExUnit.CaptureLog

  alias PhoenixKit.Utils.Routes

  @new_path Routes.path("/admin/settings/media/buckets/new")

  setup %{conn: conn} do
    {user, _token} = create_admin_user()

    blocker = Path.join(System.tmp_dir!(), "pk_blocker_#{System.unique_integer([:positive])}")
    File.write!(blocker, "a file where a folder is wanted")
    on_exit(fn -> File.rm(blocker) end)

    %{conn: log_in_user(conn, user), blocker: blocker}
  end

  test "names the cause in words and logs the reason", %{conn: conn, blocker: blocker} do
    {:ok, view, _html} = live(conn, @new_path)
    path = Path.join(blocker, "photos")

    log =
      capture_log(fn ->
        result = render_click(view, "confirm_create_path", %{"path" => path})
        {:ok, _view, html} = follow_redirect(result, conn)

        assert html =~ "part of the path is a file, not a folder. Please create it manually."
        refute html =~ "enotdir"
      end)

    assert log =~ "could not be created"
    assert log =~ ":enotdir"
  end
end
