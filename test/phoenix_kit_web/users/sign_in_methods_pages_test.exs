defmodule PhoenixKitWeb.Users.SignInMethodsPagesTest do
  @moduledoc """
  A module's sign-in methods (`PhoenixKit.SignInMethod`) on the log-in and
  registration pages: a plain link to the module's controller, after the
  built-in methods, inside the `AuthMethods` block, with the page's
  `return_to` carried and the URL prefix applied.
  """
  # async: false - modules are registered globally and settings are shared.
  use PhoenixKitWeb.ConnCase, async: false

  import ExUnit.CaptureLog

  alias PhoenixKit.ModuleRegistry
  alias PhoenixKit.Settings
  alias PhoenixKit.SignInMethod
  alias PhoenixKit.Test.LanguageSettings
  alias PhoenixKit.Users.Auth.Scope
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

  defmodule ScopeModule do
    def enabled?, do: true

    def sign_in_methods do
      [
        %{
          id: "sim-page-scope",
          label: "Scope",
          path: "/users/sim-page/scope",
          pages: [:login, :register],
          visible: fn ctx -> match?(%Scope{authenticated?: false, user: nil}, ctx.scope) end
        }
      ]
    end
  end

  defmodule BlankLabelModule do
    def enabled?, do: true

    def sign_in_methods do
      [
        %{
          id: "sim-page-blank",
          label: fn -> "" end,
          path: "/users/sim-page/blank",
          pages: [:login, :register]
        }
      ]
    end
  end

  defmodule CountingLabelModule do
    def enabled?, do: true

    def sign_in_methods do
      [
        %{
          id: "sim-page-counting",
          label: fn ->
            send(self(), :label_called)
            "Counted"
          end,
          path: "/users/sim-page/counting"
        }
      ]
    end
  end

  defmodule LocaleLabelModule do
    def enabled?, do: true

    def sign_in_methods do
      [
        %{
          id: "sim-page-locale",
          label: fn -> "Locale " <> Gettext.get_locale(PhoenixKitWeb.Gettext) end,
          path: "/users/sim-page/locale"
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
  #
  # The other built-in methods are pinned: magic link on (the order tests
  # compare against its button), passkey, QR code and OAuth off.
  setup do
    start_supervised!(PhoenixKit.Admin.SimplePresence)

    on_exit(fn ->
      Settings.update_setting("magic_link_login_enabled", "true")
      Settings.update_setting("magic_link_registration_enabled", "true")
    end)

    for {key, value} <- [
          {"magic_link_login_enabled", "true"},
          {"magic_link_registration_enabled", "true"},
          {"passkey_login_enabled", "false"},
          {"qr_login_enabled", "false"},
          {"oauth_enabled", "false"}
        ] do
      Settings.update_setting(key, value)
    end

    :ok
  end

  defp register(modules) do
    for module <- modules, do: :ok = ModuleRegistry.register(module)
    on_exit(fn -> Enum.each(modules, &ModuleRegistry.unregister/1) end)
  end

  defp methods_off do
    Settings.update_setting("magic_link_login_enabled", "false")
    Settings.update_setting("magic_link_registration_enabled", "false")
  end

  # Where each id first appears in the page, in the order given.
  defp positions(html, ids) do
    for id <- ids do
      {position, _length} = :binary.match(html, ~s(id="#{id}"))
      position
    end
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

    test "carries return_to", %{conn: conn} do
      register([FakeModule])

      {:ok, view, _html} = live(conn, login_path("?return_to=%2Fshop%2Fcart"))

      assert has_element?(
               view,
               link(
                 "sim-page-both",
                 href("/users/sim-page/both", "?return_to=%2Fshop%2Fcart")
               )
             )
    end

    test "a return_to that is not local is not carried", %{conn: conn} do
      register([FakeModule])

      {:ok, view, _html} = live(conn, login_path("?return_to=https%3A%2F%2Fevil.example"))

      assert has_element?(view, link("sim-page-both", href("/users/sim-page/both")))
    end

    test "comes after the built-in methods, in priority order", %{conn: conn} do
      register([FakeModule])

      {:ok, view, _html} = live(conn, login_path())

      html = render(view)

      ids =
        html
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("#auth-methods a")
        |> Enum.flat_map(&LazyHTML.attribute(&1, "id"))

      expected = [
        "login-magic-link",
        "sign-in-method-sim-page-both",
        "sign-in-method-sim-page-login",
        "sign-in-method-sim-page-context"
      ]

      assert ids == expected
      assert positions(html, expected) == Enum.sort(positions(html, expected))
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

    test "the block stays away when the only method has no usable label", %{conn: conn} do
      methods_off()
      register([BlankLabelModule])

      capture_log(fn ->
        {:ok, view, _html} = live(conn, login_path())

        refute has_element?(view, "#sign-in-method-sim-page-blank")
        refute has_element?(view, "#auth-methods")
      end)
    end

    test "`visible` is given the anonymous scope", %{conn: conn} do
      register([ScopeModule])

      {:ok, view, _html} = live(conn, login_path())

      assert has_element?(view, "#sign-in-method-sim-page-scope")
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

    test "a label function sees the page's locale", %{conn: conn} do
      register([LocaleLabelModule])

      {:ok, view, html} = live(conn, login_path() |> String.replace("/users", "/et/users"))

      assert has_element?(view, "#sign-in-method-sim-page-locale", "Locale et")
      assert html =~ "Locale et"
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

      html = render(view)

      ids =
        html
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("#auth-methods a")
        |> Enum.flat_map(&LazyHTML.attribute(&1, "id"))

      expected = [
        "register-magic-link",
        "sign-in-method-sim-page-both",
        "sign-in-method-sim-page-register",
        "sign-in-method-sim-page-context"
      ]

      assert ids == expected
      assert positions(html, expected) == Enum.sort(positions(html, expected))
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

    test "the block stays away when the only method has no usable label", %{conn: conn} do
      methods_off()
      register([BlankLabelModule])

      capture_log(fn ->
        {:ok, view, _html} = live(conn, register_path())

        refute has_element?(view, "#sign-in-method-sim-page-blank")
        refute has_element?(view, "#auth-methods")
      end)
    end

    test "`visible` is given the anonymous scope", %{conn: conn} do
      register([ScopeModule])

      {:ok, view, _html} = live(conn, register_path())

      assert has_element?(view, "#sign-in-method-sim-page-scope")
    end
  end

  describe "sign_in_method_links/1" do
    test "renders one plain link per method, with its resolved label" do
      {:ok, method} =
        SignInMethod.new(%{
          id: "sim-component",
          label: "Resolved label",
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

      assert LazyHTML.text(link) =~ "Resolved label"
    end

    test "a label function runs once for the methods of a page and their render" do
      register([CountingLabelModule])

      methods = SignInMethod.list(%{page: :login, host: nil, scope: nil})

      html =
        render_component(&AuthMethods.sign_in_method_links/1, methods: methods, return_to: nil)

      assert [link] = html |> LazyHTML.from_fragment() |> LazyHTML.query("a") |> Enum.to_list()
      assert LazyHTML.text(link) =~ "Counted"

      assert_received :label_called
      refute_received :label_called
    end

    test "renders nothing for an empty list" do
      html = render_component(&AuthMethods.sign_in_method_links/1, methods: [], return_to: nil)

      assert html == ""
    end

    test "skips a method whose label is unusable" do
      {:ok, blank} =
        SignInMethod.new(%{id: "sim-blank", label: fn -> "" end, path: "/users/sim-blank/start"})

      capture_log(fn ->
        html =
          render_component(&AuthMethods.sign_in_method_links/1, methods: [blank], return_to: nil)

        assert html == ""
      end)
    end

    test "renders a method whose label is still a function" do
      {:ok, method} =
        SignInMethod.new(%{
          id: "sim-fun",
          label: fn -> "From a function" end,
          path: "/users/sim-fun/start"
        })

      html =
        render_component(&AuthMethods.sign_in_method_links/1, methods: [method], return_to: nil)

      assert html =~ ~s(id="sign-in-method-sim-fun")
      assert html =~ "From a function"
    end
  end
end
