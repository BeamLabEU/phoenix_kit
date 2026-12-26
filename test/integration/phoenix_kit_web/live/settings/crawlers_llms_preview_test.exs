defmodule PhoenixKitWeb.Live.Settings.CrawlersLlmsPreviewTest do
  @moduledoc """
  The Crawlers page's llms.txt preview shows the host application's own
  sections (`config :phoenix_kit, llms_txt_sections:`), as the served file does.
  """

  use PhoenixKitWeb.ConnCase, async: false

  alias PhoenixKit.Modules.Crawlers
  alias PhoenixKit.Utils.Routes

  defmodule Host do
    @moduledoc false
    def sections(%{locale: locale}), do: "## Preview shop\n\nLanguage #{locale}.\n"
  end

  @path Routes.path("/admin/settings/crawlers")

  setup do
    {:ok, _} = Crawlers.enable_module()

    on_exit(fn ->
      Application.delete_env(:phoenix_kit, :llms_txt_sections)
      Crawlers.disable_module()
    end)

    :ok
  end

  defp login(conn) do
    {user, _token} = create_admin_user()
    log_in_user(conn, user)
  end

  test "the preview carries the host's sections when they are configured", %{conn: conn} do
    Application.put_env(:phoenix_kit, :llms_txt_sections, {Host, :sections})

    {:ok, _view, html} = conn |> login() |> live(@path)

    assert html =~ "## Preview shop"
  end

  test "without the option the preview has no host sections", %{conn: conn} do
    {:ok, _view, html} = conn |> login() |> live(@path)

    refute html =~ "Preview shop"
  end
end
