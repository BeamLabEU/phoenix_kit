defmodule PhoenixKitWeb.OfflineLogoutTest do
  @moduledoc """
  Every logout answers a browser that used the offline outbox with the wipe
  cookie (`PhoenixKit.Offline.after_logout/1`), and leaves every other
  browser's cookies as they were.
  """
  use PhoenixKitWeb.ConnCase, async: true

  alias PhoenixKit.Offline
  alias PhoenixKitWeb.Users.Auth, as: UserAuth

  defp logout(conn) do
    conn
    |> init_test_session(%{})
    |> UserAuth.log_out_user()
  end

  test "a browser that used the outbox is told to wipe it", %{conn: conn} do
    conn = conn |> put_req_cookie(Offline.used_cookie(), "1") |> logout()

    assert conn.status == 302
    assert conn.resp_cookies[Offline.wipe_cookie()].value == "1"
    assert conn.resp_cookies[Offline.used_cookie()].max_age == 0
  end

  test "any other browser gets no offline cookie", %{conn: conn} do
    conn = logout(conn)

    assert conn.status == 302
    refute Map.has_key?(conn.resp_cookies, Offline.wipe_cookie())
    refute Map.has_key?(conn.resp_cookies, Offline.used_cookie())
  end
end
