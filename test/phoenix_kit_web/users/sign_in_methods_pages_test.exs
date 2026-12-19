defmodule PhoenixKitWeb.Users.SignInMethodsPagesTest do
  @moduledoc """
  A module's sign-in methods (`PhoenixKit.SignInMethod`) on the log-in and
  registration pages: a plain link to the module's controller, after the
  built-in methods, inside the `AuthMethods` block, with the page's
  `return_to` carried and the URL prefix applied.
  """
  # async: false - modules are registered globally and settings are shared.
  use PhoenixKitWeb.ConnCase, async: false

  alias PhoenixKit.ModuleRegistry
  alias PhoenixKit.Settings
  alias PhoenixKit.SignInMethod
  alias PhoenixKit.Test.LanguageSettings
  alias PhoenixKit.Utils.Routes
  alias PhoenixKitWeb.Components.AuthMethods

  defmodule FakeModule do
    def enabled?, do: true

    def sign_in_methods do
      [
        %{
          id: "sim-page-login",
          label: "Login only",
          path: "/users/sim-page/login"
        },
        %{
          id: "sim-page-both",
          label: fn -> "Both pages" end,
          icon: "hero-identification",
          path: "/users/sim-page/both",
          pages: [:login, :register],
          priority: 100
        },
        %{
          id: "sim-page-register",
          label: "Register only",
          path: "/users/sim-page/register",
          pages: [:register]
        },
        %{
          id: "sim-page-hidden",
          label: "Hidden",
          path: "/users/sim-page/hidden",
          pages: [:login, :register],
          visible: fn _ctx -> false end
        },
        %{
          id: "sim-page-context",
          label: "Context",
          path: "/users/sim-page/context",
          pages: [:login, :register],
          visible: fn ctx -> ctx.page in [:login, :register] and ctx.host == "www.example.com" end
        }
      ]
    end
  end

  defmodule DisabledModule do
    def enabled?, do: false

    def sign_in_methods do
      [
        %{
          id: "sim-page-disabled",
          label: "Disabled",
          path: "/users/sim-page/disabled",
          pages: [:login, :register]
        }
      ]
    end
  end

  # Registration and log-in track an anonymous visitor session on connected
  # mount; see `AuthSEOMountTest`.
  setup do
    start_supervised!(PhoenixKit.Admin.SimplePresence)

    on_exit(fn ->
      Settings.update_setting("magic_link_login_enabled", "true")
      Settings.update_setting("magic_link_registration_enabled", "true")
    end)

    :ok
  end

  defp register(modules) do
    Enum.each(modules, &ModuleRegistry.register/1)
    on_exit(fn -> Enum.each(modules, &ModuleRegistry.unregister/1) end)
  end

  defp methods_off do
    Settings.update_setting("magic_link_login_enabled", "false")
    Settings.update_setting("magic_link_registration_enabled", "false")
  end

  defp href(path, query \\ ""), do: Routes.path(path, locale: :none) <> query

  defp link(id, href), do: ~s(a#sign-in-method-#{id}[href="#{href}"])

  defp login_path(query \\ ""), do: "/phoenix_kit/users/log-in" <> query
  defp register_path(query \\ ""), do: "/phoenix_kit/users/register" <> query

  describe "log-in page" do
    test "shows the login methods of enabled modules, as plain links", %{conn: conn} do
      register([FakeModule, DisabledModule])

      {:ok, view, _html} = live(conn, login_path())

      assert has_element?(view, link("sim-page-login", href("/users/sim-page/login")))
      assert has_element?(view, link("sim-page-both", href("/users/sim-page/both")))
      assert has_element?(view, "#auth-methods #sign-in-method-sim-page-login.btn.btn-outline")

      refute has_element?(view, "#sign-in-method-sim-page-register")
      refute has_element?(view, "#sign-in-method-sim-page-hidden")
      refute has_element?(view, "#sign-in-method-sim-page-disabled")
    end

    test "carries return_to and leaves the URL without a locale", %{conn: conn} do
      register([FakeModule])

      {:ok, view, _html} = live(conn, login_path("?return_to=%2Fshop%2Fcart"))

      assert has_element?(
               view,
               link(
                 "sim-page-both",
                 href("/users/sim-page/both", "?return_to=%2Fshop%2Fcart")
               )
             )

      refute href("/users/sim-page/both") =~ "/en/"
    end

    test "a return_to that is not local is not carried", %{conn: conn} do
      register([FakeModule])

      {:ok, view, _html} = live(conn, login_path("?return_to=https%3A%2F%2Fevil.example"))

      assert has_element?(view, link("sim-page-both", href("/users/sim-page/both")))
    end

    test "comes after the built-in methods, in priority order", %{conn: conn} do
      register([FakeModule])

      {:ok, view, _html} = live(conn, login_path())

      ids =
        view
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("#auth-methods a")
        |> Enum.flat_map(&LazyHTML.attribute(&1, "id"))

      assert ids == [
               "login-magic-link",
               "sign-in-method-sim-page-both",
               "sign-in-method-sim-page-login",
               "sign-in-method-sim-page-context"
             ]
    end

    test "the label function and the icon are rendered", %{conn: conn} do
      register([FakeModule])

      {:ok, view, _html} = live(conn, login_path())

      assert has_element?(view, "#sign-in-method-sim-page-both", "Both pages")
      assert has_element?(view, "#sign-in-method-sim-page-both span.hero-identification")
      refute has_element?(view, "#sign-in-method-sim-page-login span[class^=hero-]")
    end

    test "`visible` is given the page and the host", %{conn: conn} do
      register([FakeModule])

      {:ok, view, _html} = live(conn, login_path())

      assert has_element?(view, "#sign-in-method-sim-page-context")
    end

    test "is unchanged when no module offers a method", %{conn: conn} do
      {:ok, view, _html} = live(conn, login_path())

      refute has_element?(view, "[id^=sign-in-method-]")
      assert has_element?(view, "#auth-methods #login-magic-link")
      assert has_element?(view, "#login_form")
    end

    test "the block renders when only a module method exists", %{conn: conn} do
      methods_off()
      register([FakeModule])

      {:ok, view, _html} = live(conn, login_path())

      assert has_element?(view, "#auth-methods #sign-in-method-sim-page-both")
      refute has_element?(view, "#login-magic-link")
    end

    test "the block stays away when nothing offers a method", %{conn: conn} do
      methods_off()

      {:ok, view, _html} = live(conn, login_path())

      refute has_element?(view, "#auth-methods")
    end
  end

  describe "log-in page served under a locale" do
    setup do
      LanguageSettings.multilingual!(languages: ["en", "et"])
    end

    test "the link stays without a locale", %{conn: conn} do
      register([FakeModule])

      {:ok, view, _html} = live(conn, login_path() |> String.replace("/users", "/et/users"))

      assert has_element?(view, "#sign-in-method-sim-page-both")
      assert has_element?(view, link("sim-page-both", "/phoenix_kit/users/sim-page/both"))
    end
  end

  describe "registration page" do
    test "shows the register methods of enabled modules, as plain links", %{conn: conn} do
      register([FakeModule, DisabledModule])

      {:ok, view, _html} = live(conn, register_path())

      assert has_element?(view, link("sim-page-both", href("/users/sim-page/both")))
      assert has_element?(view, link("sim-page-register", href("/users/sim-page/register")))
      assert has_element?(view, "#auth-methods #sign-in-method-sim-page-register.btn.btn-outline")

      refute has_element?(view, "#sign-in-method-sim-page-login")
      refute has_element?(view, "#sign-in-method-sim-page-hidden")
      refute has_element?(view, "#sign-in-method-sim-page-disabled")
    end

    test "carries return_to", %{conn: conn} do
      register([FakeModule])

      {:ok, view, _html} = live(conn, register_path("?return_to=%2Fshop%2Fcart"))

      assert has_element?(
               view,
               link(
                 "sim-page-register",
                 href("/users/sim-page/register", "?return_to=%2Fshop%2Fcart")
               )
             )
    end

    test "comes after the built-in methods", %{conn: conn} do
      register([FakeModule])

      {:ok, view, _html} = live(conn, register_path())

      ids =
        view
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("#auth-methods a")
        |> Enum.flat_map(&LazyHTML.attribute(&1, "id"))

      assert ids == [
               "register-magic-link",
               "sign-in-method-sim-page-both",
               "sign-in-method-sim-page-register",
               "sign-in-method-sim-page-context"
             ]
    end

    test "is unchanged when no module offers a method", %{conn: conn} do
      {:ok, view, _html} = live(conn, register_path())

      refute has_element?(view, "[id^=sign-in-method-]")
      assert has_element?(view, "#auth-methods #register-magic-link")
      assert has_element?(view, "#registration_form")
    end

    test "the block renders when only a module method exists", %{conn: conn} do
      methods_off()
      register([FakeModule])

      {:ok, view, _html} = live(conn, register_path())

      assert has_element?(view, "#auth-methods #sign-in-method-sim-page-both")
      refute has_element?(view, "#register-magic-link")
    end

    test "the block stays away when nothing offers a method", %{conn: conn} do
      methods_off()

      {:ok, view, _html} = live(conn, register_path())

      refute has_element?(view, "#auth-methods")
    end
  end

  describe "sign_in_method_links/1" do
    test "renders one plain link per method, with the label resolved at render time" do
      {:ok, method} =
        SignInMethod.new(%{
          id: "sim-component",
          label: fn -> "From a function" end,
          path: "/users/sim-component/start"
        })

      html =
        render_component(&AuthMethods.sign_in_method_links/1,
          methods: [method],
          return_to: "/shop"
        )

      assert [link] = html |> LazyHTML.from_fragment() |> LazyHTML.query("a") |> Enum.to_list()
      assert LazyHTML.attribute(link, "id") == ["sign-in-method-sim-component"]

      assert LazyHTML.attribute(link, "href") ==
               [href("/users/sim-component/start", "?return_to=%2Fshop")]

      assert LazyHTML.text(link) =~ "From a function"
    end

    test "renders nothing for an empty list" do
      html = render_component(&AuthMethods.sign_in_method_links/1, methods: [], return_to: nil)

      refute html =~ "<a"
    end
  end
end
