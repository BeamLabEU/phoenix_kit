defmodule PhoenixKitWeb.Live.Modules.LanguagesPrimaryCardTest do
  @moduledoc """
  The "Primary language & URLs" card on Settings → Languages, and the line on
  Settings → General that points to it.

  The card is shown whether multi-language support is on or off: a
  single-language site needs to pick its language too, and before this card
  the only control for it was hidden behind the switch.
  """

  use PhoenixKitWeb.ConnCase, async: false

  alias PhoenixKit.Modules.Languages
  alias PhoenixKit.Settings
  alias PhoenixKit.Utils.Routes

  @languages_path Routes.path("/admin/settings/languages")
  @general_path Routes.path("/admin/settings/general")

  setup %{conn: conn} do
    Settings.update_setting("languages_enabled", "false")
    on_exit(fn -> Settings.update_setting("languages_enabled", "false") end)

    {user, _token} = create_admin_user()

    conn =
      conn
      |> Phoenix.ConnTest.init_test_session(%{})
      |> Phoenix.Controller.fetch_flash()
      |> log_in_user(user)

    %{conn: conn}
  end

  describe "with the switch off" do
    test "the card offers every predefined language and explains the URLs", %{conn: conn} do
      {:ok, view, _html} = live(conn, @languages_path)

      assert has_element?(view, "#primary-language-card")
      assert has_element?(view, "#primary-language-select option[value='uk']")
      assert has_element?(view, "#primary-language-select option[value='en-US'][selected]")
      assert has_element?(view, "#single-language-urls")
      refute has_element?(view, "#default-language-no-prefix-toggle")
      refute has_element?(view, "#always-show-region-toggle")

      # Every predefined language is offered here: full names, regions included.
      assert view |> element("#primary-language-select option[value='en-US']") |> render() =~
               "English (United States)"
    end

    test "a reconnect does not send the choice back", %{conn: conn} do
      {:ok, view, _html} = live(conn, @languages_path)

      assert has_element?(view, ~s(#primary-language-form[phx-auto-recover="ignore"]))
    end

    test "picking a language makes it the primary one", %{conn: conn} do
      {:ok, view, _html} = live(conn, @languages_path)

      view |> element("#primary-language-form") |> render_change(%{"code" => "uk"})

      assert Languages.primary_language_code() == "uk"
      refute Languages.enabled?()
      assert has_element?(view, "#primary-language-select option[value='uk'][selected]")
      assert render(view) =~ "Primary language updated"
    end

    test "an unknown code is refused and the select stays on the primary", %{conn: conn} do
      {:ok, view, _html} = live(conn, @languages_path)

      view |> element("#primary-language-form") |> render_change(%{"code" => "xx-nope"})

      assert Languages.primary_language_code() == "en-US"
      assert render(view) =~ "Failed to set the primary language"
    end
  end

  describe "with the switch on" do
    setup do
      {:ok, _} = Languages.enable_system()
      {:ok, _} = Languages.add_language("et")
      :ok
    end

    test "the card offers the enabled languages and the no-prefix toggle", %{conn: conn} do
      {:ok, view, _html} = live(conn, @languages_path)

      assert has_element?(view, "#primary-language-select option[value='et']")
      refute has_element?(view, "#primary-language-select option[value='uk']")
      assert has_element?(view, "#default-language-no-prefix-toggle")
      refute has_element?(view, "#single-language-urls")
    end

    test "the no-prefix toggle still saves", %{conn: conn} do
      {:ok, view, _html} = live(conn, @languages_path)
      before = Languages.default_language_no_prefix?()

      view |> element("#default-language-no-prefix-toggle") |> render_click()

      assert Languages.default_language_no_prefix?() == not before
    end

    test "an enabled language shows without its region; the catalogue keeps it", %{conn: conn} do
      {:ok, view, _html} = live(conn, @languages_path)

      assert view |> element("#primary-language-select option[value='en-US']") |> render() =~
               ~r/>\s*English\s*</

      # The list an admin enables languages from names every variant in full.
      assert render(view) =~ "(English (United States))"
      refute has_element?(view, "#always-show-region-toggle[checked]")
    end

    test "a second English brings the regions back", %{conn: conn} do
      {:ok, _} = Languages.add_language("en-GB")
      {:ok, view, _html} = live(conn, @languages_path)

      assert view |> element("#primary-language-select option[value='en-US']") |> render() =~
               "English (United States)"

      assert view |> element("#primary-language-select option[value='et']") |> render() =~
               "Estonian"
    end

    test "the always-show-region toggle saves and shows every region", %{conn: conn} do
      on_exit(fn -> Languages.set_always_show_region(false) end)
      {:ok, view, _html} = live(conn, @languages_path)

      view |> element("#always-show-region-toggle") |> render_click()

      assert Languages.always_show_region?()
      assert has_element?(view, "#always-show-region-toggle[checked]")

      assert view |> element("#primary-language-select option[value='en-US']") |> render() =~
               "English (United States)"

      view |> element("#always-show-region-toggle") |> render_click()
      refute Languages.always_show_region?()
    end

    test "picking a language moves the default", %{conn: conn} do
      {:ok, view, _html} = live(conn, @languages_path)

      view |> element("#primary-language-form") |> render_change(%{"code" => "et"})

      assert Languages.get_default_language().code == "et"
    end
  end

  describe "the LiveView lifecycle with the switch off" do
    # The HTTP plug renders an admin URL with a language segment under the
    # primary language; the live navigation must agree, or the dead render and
    # the connected mount would disagree about the language.
    test "an admin URL carrying another language renders under the primary one", %{conn: conn} do
      {:ok, _} = Languages.set_primary_language("uk")

      {:ok, view, _html} = live(conn, localized_languages_path("de"))

      assigns = :sys.get_state(view.pid).socket.assigns
      assert assigns.current_locale_base == "uk"
      assert assigns.current_locale == "uk"
    end

    test "with the switch on, the segment is the language", %{conn: conn} do
      {:ok, _} = Languages.enable_system()
      {:ok, _} = Languages.add_language("de-DE")

      {:ok, view, _html} = live(conn, localized_languages_path("de"))

      assert :sys.get_state(view.pid).socket.assigns.current_locale_base == "de"
    end
  end

  # The `/:locale/admin/...` shape, which `Routes.path/2` no longer emits on a
  # single-language site but the router still serves.
  defp localized_languages_path(locale),
    do: Routes.url_prefix() <> "/#{locale}/admin/settings/languages"

  test "Settings → General names the primary language and links to the card", %{conn: conn} do
    {:ok, _} = Languages.set_primary_language("uk")

    {:ok, view, _html} = live(conn, @general_path)

    assert view |> element("#primary-language-link") |> render() =~ "Ukrainian"

    {:ok, _} = Languages.set_primary_language("en-US")
    {:ok, view, _html} = live(conn, @general_path)
    html = view |> element("#primary-language-link") |> render()
    assert html =~ "English"
    refute html =~ "United States"

    assert has_element?(
             view,
             "#primary-language-link a[href='#{@languages_path}']"
           )
  end
end
