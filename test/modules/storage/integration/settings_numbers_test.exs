defmodule PhoenixKitWeb.Live.Modules.Storage.SettingsNumbersTest do
  @moduledoc """
  The Media settings page reads numbers from free-text settings: a value that
  is not a number must not take the page down.
  """
  use PhoenixKitWeb.ConnCase, async: false

  alias PhoenixKit.Cache
  alias PhoenixKit.Settings
  alias PhoenixKit.Settings.Setting
  alias PhoenixKit.Test.Repo
  alias PhoenixKit.Utils.Routes

  @path Routes.path("/admin/settings/media?tab=configuration")
  @field ~s(input[name="form_max_upload_size_mb"])

  @key "storage_max_upload_size_mb"

  setup %{conn: conn} do
    Cache.invalidate(:settings, @key)
    on_exit(fn -> Cache.invalidate(:settings, @key) end)
    {user, _token} = create_admin_user()
    %{conn: log_in_user(conn, user)}
  end

  for value <- ["", "lots", "0", "-5"] do
    test "opens with #{inspect(value)} as the upload size and shows the default", %{conn: conn} do
      # Written past the changeset, which takes no empty value: a row edited by
      # hand or by another program can hold anything.
      Repo.insert!(%Setting{key: @key, value: unquote(value)})

      {:ok, view, _html} = live(conn, @path)

      assert has_element?(view, @field <> ~s([value="500"]))
    end
  end

  test "a saved upload size is shown after saving and on the next visit", %{conn: conn} do
    {:ok, _} = Settings.update_setting(@key, "lots")
    {:ok, view, _html} = live(conn, @path)

    render_click(view, "update_storage_form", %{"form_max_upload_size_mb" => "750"})
    render_click(view, "apply_storage_settings", %{})

    assert has_element?(view, @field <> ~s([value="750"]))

    {:ok, again, _html} = live(conn, @path)
    assert has_element?(again, @field <> ~s([value="750"]))
  end
end
