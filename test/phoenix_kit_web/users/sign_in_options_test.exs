defmodule PhoenixKitWeb.SignInOptionsTest do
  @moduledoc """
  The sign-in methods a page outside the log-in screen can offer:

    * `PhoenixKit.SignInOptions.for_page/2` answers with exactly what is enabled
      (each built-in, the OAuth providers, an enabled vs a disabled module);
    * `PhoenixKitWeb.Components.SignInOptions.sign_in_options/1` draws it, every
      link carrying a local `return_to` and nothing else;
    * the passkey works on a LiveView of the host's, which defines no
      `handle_event`, and ends at `log_in_user/4` through the one-time token.

  `async: false`: settings and the module registry are global.
  """
  use PhoenixKitWeb.ConnCase, async: false

  import Phoenix.Component, only: [sigil_H: 2]
  import Phoenix.LiveViewTest

  alias PhoenixKit.ModuleRegistry
  alias PhoenixKit.Settings
  alias PhoenixKit.SignInOptions
  alias PhoenixKit.Test.SoftAuthenticator
  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Users.Auth.Scope
  alias PhoenixKit.Users.Passkeys
  alias PhoenixKit.Utils.Routes
  alias PhoenixKitWeb.Components.SignInOptions, as: Component
  alias PhoenixKitWeb.Test.SignInOptionsHostLive

  defmodule EnabledModule do
    def enabled?, do: true

    def sign_in_methods do
      [
        %{id: "sio-login", label: "Login door", path: "/users/sio/login"},
        %{
          id: "sio-both",
          label: "Both doors",
          path: "/users/sio/both",
          pages: [:login, :register],
          priority: 100
        },
        %{
          id: "sio-register",
          label: "Register door",
          path: "/users/sio/register",
          pages: [:register]
        }
      ]
    end
  end

  defmodule DisabledModule do
    def enabled?, do: false

    def sign_in_methods do
      [%{id: "sio-disabled", label: "Disabled door", path: "/users/sio/disabled"}]
    end
  end

  @switches ~w(magic_link_login_enabled magic_link_registration_enabled allow_registration
               passkey_login_enabled qr_login_enabled oauth_enabled oauth_google_enabled
               oauth_google_client_id oauth_google_client_secret
               remember_me_enabled remember_me_default site_url)

  setup %{conn: conn} do
    saved = for key <- @switches, do: {key, Settings.get_setting(key)}

    # The documented baseline: magic link on, everything else off.
    for {key, value} <- [
          {"magic_link_login_enabled", "true"},
          {"magic_link_registration_enabled", "true"},
          {"allow_registration", "true"},
          {"passkey_login_enabled", "false"},
          {"qr_login_enabled", "false"},
          {"oauth_enabled", "false"},
          {"oauth_google_enabled", "false"},
          {"remember_me_enabled", "true"},
          {"remember_me_default", "true"},
          {"site_url", "http://www.example.com"}
        ],
        do: Settings.update_setting(key, value)

    on_exit(fn ->
      for {key, value} <- saved, do: Settings.update_setting(key, value || "")
      Enum.each([EnabledModule, DisabledModule], &ModuleRegistry.unregister/1)
    end)

    # A peer of its own, so the passkey rate limit of one test never reaches another.
    {:ok, conn: with_peer(conn, unique_ip())}
  end

  defp unique_ip do
    n = System.unique_integer([:positive])
    {203, 0, 113, rem(n, 250) + 1}
  end

  defp with_peer(conn, ip) do
    {adapter, payload} = conn.adapter
    peer = %{address: ip, port: 111_317, ssl_cert: nil}
    %{conn | adapter: {adapter, Map.put(payload, :peer_data, peer)}, remote_ip: ip}
  end

  defp enable(key), do: {:ok, _} = Settings.update_setting(key, "true")
  defp disable(key), do: {:ok, _} = Settings.update_setting(key, "false")

  defp register(modules) do
    for module <- modules, do: :ok = ModuleRegistry.register(module)
  end

  defp socket, do: %Phoenix.LiveView.Socket{}

  defp ids(options), do: Enum.map(options.module_methods, &to_string(&1.id))

  describe "for_page/2" do
    test "offers only magic link on a bare site" do
      options = SignInOptions.for_page(:login, socket: socket())

      assert %SignInOptions{page: :login, magic_link?: true} = options
      refute options.passkey?
      refute options.qr_code?
      assert options.oauth_providers == []
      assert options.module_methods == []
      assert SignInOptions.any?(options)
    end

    test "nothing is on once the last method is switched off" do
      disable("magic_link_login_enabled")
      options = SignInOptions.for_page(:login, socket: socket())

      refute SignInOptions.any?(options)
    end

    test "magic link follows its own switch on each page" do
      disable("magic_link_login_enabled")

      refute SignInOptions.for_page(:login).magic_link?
      assert SignInOptions.for_page(:register).magic_link?

      enable("magic_link_login_enabled")
      disable("magic_link_registration_enabled")

      assert SignInOptions.for_page(:login).magic_link?
      refute SignInOptions.for_page(:register).magic_link?
    end

    test "registration closed closes the magic-link registration door too" do
      disable("allow_registration")

      refute SignInOptions.for_page(:register).magic_link?
      assert SignInOptions.for_page(:login).magic_link?
    end

    test "QR code is offered on the login page only, and only while on" do
      refute SignInOptions.for_page(:login).qr_code?

      enable("qr_login_enabled")

      assert SignInOptions.for_page(:login).qr_code?
      refute SignInOptions.for_page(:register).qr_code?
    end

    test "passkey needs the switch and a LiveView socket, and only the login page has it" do
      refute SignInOptions.for_page(:login, socket: socket()).passkey?

      enable("passkey_login_enabled")

      assert SignInOptions.for_page(:login, socket: socket()).passkey?
      # A controller page has no LiveView to run the ceremony in.
      refute SignInOptions.for_page(:login).passkey?
      refute SignInOptions.for_page(:register, socket: socket()).passkey?
    end

    test "a passkey is offered on the site's own host only" do
      enable("passkey_login_enabled")
      own = %Phoenix.LiveView.Socket{host_uri: %URI{host: "WWW.example.com"}}
      other = %Phoenix.LiveView.Socket{host_uri: %URI{host: "shop.other.example"}}

      assert SignInOptions.for_page(:login, socket: own).passkey?
      refute SignInOptions.for_page(:login, socket: other).passkey?
      # The other methods are unaffected.
      assert SignInOptions.for_page(:login, socket: other).magic_link?
    end

    test "a signed-in visitor is offered nothing" do
      enable("passkey_login_enabled")
      enable("qr_login_enabled")
      register([EnabledModule])
      scope = %Scope{authenticated?: true}
      anonymous = %Scope{authenticated?: false}

      socket = %Phoenix.LiveView.Socket{assigns: %{phoenix_kit_current_scope: scope}}
      options = SignInOptions.for_page(:login, socket: socket)

      assert options == %SignInOptions{page: :login}
      refute SignInOptions.any?(options)
      assert SignInOptions.for_page(:register, scope: scope) == %SignInOptions{page: :register}

      # An anonymous scope, or none, is a visitor to be offered the methods.
      assert SignInOptions.any?(SignInOptions.for_page(:login, scope: anonymous))
      assert SignInOptions.any?(SignInOptions.for_page(:login))

      anonymous_socket = %Phoenix.LiveView.Socket{
        assigns: %{phoenix_kit_current_scope: anonymous}
      }

      assert SignInOptions.for_page(:login, socket: anonymous_socket).passkey?
    end

    test "OAuth providers are the configured ones" do
      assert SignInOptions.for_page(:login).oauth_providers == []

      enable("oauth_enabled")
      enable("oauth_google_enabled")
      Settings.update_setting("oauth_google_client_id", "client-id")
      Settings.update_setting("oauth_google_client_secret", "client-secret")

      assert SignInOptions.for_page(:login).oauth_providers == [:google]
      assert SignInOptions.for_page(:register).oauth_providers == [:google]

      disable("oauth_google_enabled")
      assert SignInOptions.for_page(:login).oauth_providers == []
    end

    test "modules' methods: enabled modules only, for the page, by priority" do
      register([EnabledModule, DisabledModule])

      assert ids(SignInOptions.for_page(:login, socket: socket())) == ["sio-both", "sio-login"]
      assert ids(SignInOptions.for_page(:register)) == ["sio-both", "sio-register"]
      assert Enum.all?(SignInOptions.for_page(:login).module_methods, &is_binary(&1.label))
    end

    test "a module method alone is a reason to draw the block" do
      disable("magic_link_login_enabled")
      refute SignInOptions.any?(SignInOptions.for_page(:login))

      register([EnabledModule])
      assert SignInOptions.any?(SignInOptions.for_page(:login))
    end

    test "a method added later shows up with no change on the page" do
      register([EnabledModule])
      before = ids(SignInOptions.for_page(:login))

      defmodule LateModule do
        def enabled?, do: true
        def sign_in_methods, do: [%{id: "sio-late", label: "Late", path: "/users/sio/late"}]
      end

      register([LateModule])
      on_exit(fn -> ModuleRegistry.unregister(LateModule) end)

      assert ids(SignInOptions.for_page(:login)) -- before == ["sio-late"]
    end

    test "any other page is offered nothing" do
      options = SignInOptions.for_page(:checkout)

      refute SignInOptions.any?(options)
    end

    test "the host reaches a module's visibility check" do
      defmodule HostBound do
        def enabled?, do: true

        def sign_in_methods do
          [
            %{
              id: "sio-host",
              label: "Host bound",
              path: "/users/sio/host",
              visible: fn %{host: host} -> host == "shop.example.com" end
            }
          ]
        end
      end

      register([HostBound])
      on_exit(fn -> ModuleRegistry.unregister(HostBound) end)

      assert ids(SignInOptions.for_page(:login, host: "shop.example.com")) == ["sio-host"]
      assert ids(SignInOptions.for_page(:login, host: "other.example.com")) == []
    end

    test "a scope: next to socket: reaches the guard and the visibility checks" do
      defmodule ScopeBound do
        def enabled?, do: true

        def sign_in_methods do
          [
            %{
              id: "sio-scope",
              label: "Scope bound",
              path: "/users/sio/scope",
              visible: fn %{scope: scope} -> scope != nil end
            }
          ]
        end
      end

      register([ScopeBound])
      on_exit(fn -> ModuleRegistry.unregister(ScopeBound) end)

      # A host page outside the kit's live sessions: the socket has no scope assign.
      socket = %Phoenix.LiveView.Socket{}
      scope = %Scope{authenticated?: true}
      anonymous = %Scope{authenticated?: false}

      # The signed-in guard reads the option, not only the assign.
      assert SignInOptions.for_page(:login, socket: socket, scope: scope) ==
               %SignInOptions{page: :login}

      # The :visible checks receive it too.
      assert ids(SignInOptions.for_page(:login, socket: socket, scope: anonymous)) == [
               "sio-scope"
             ]

      assert ids(SignInOptions.for_page(:login, socket: socket)) == []
    end
  end

  describe "sign_in_options/1" do
    defp draw(options, assigns \\ []) do
      assigns = Map.new([options: options] ++ assigns)

      rendered_to_string(~H"""
      <Component.sign_in_options {assigns} />
      """)
    end

    defp hrefs(html) do
      html
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#auth-methods a")
      |> Enum.flat_map(&LazyHTML.attribute(&1, "href"))
    end

    defp everything do
      enable("qr_login_enabled")
      enable("oauth_enabled")
      enable("oauth_google_enabled")
      Settings.update_setting("oauth_google_client_id", "client-id")
      Settings.update_setting("oauth_google_client_secret", "client-secret")
      register([EnabledModule])
      SignInOptions.for_page(:login)
    end

    test "draws the grid of the log-in page: wrapper, buttons, divider" do
      html = draw(everything())

      assert html =~ ~s(id="auth-methods")
      assert html =~ "grid grid-cols-2"
      assert html =~ "divider"
      assert html =~ "Magic link"
      assert html =~ "QR code"
      assert html =~ "Google"
      assert html =~ "Both doors"
      assert html =~ "btn btn-outline w-full"
    end

    test "every link carries a local return_to" do
      html = draw(everything(), return_to: "/shop/checkout?step=2")
      links = hrefs(html)

      assert length(links) == 5

      for href <- links do
        assert href =~ "return_to=%2Fshop%2Fcheckout%3Fstep%3D2", "no return_to in #{href}"
      end
    end

    test "a return_to that is not local travels nowhere" do
      for bad <- [
            "//evil.example",
            "https://evil.example/x",
            "/\t/evil.example",
            "javascript:alert(1)"
          ] do
        links = everything() |> draw(return_to: bad) |> hrefs()

        assert length(links) == 5
        refute Enum.any?(links, &(&1 =~ "return_to")), "#{inspect(bad)} was carried"
        refute Enum.any?(links, &(&1 =~ "evil"))
      end
    end

    test "no return_to, no query" do
      links = everything() |> draw() |> hrefs()

      refute Enum.any?(links, &(&1 =~ "?"))
    end

    test "the kit's own pages are plain hrefs by default and navigate links on request" do
      options = SignInOptions.for_page(:login)

      assert draw(options) =~ ~s(href="#{Routes.path("/users/magic-link")}")
      refute draw(options) =~ "data-phx-link"

      navigating = draw(options, links: :navigate)
      assert navigating =~ ~s(data-phx-link="redirect")
    end

    test "the typed address is carried to the magic-link page" do
      html = draw(SignInOptions.for_page(:login), carried_email: "a@example.com")

      assert html =~ "email=a%40example.com"
    end

    test "the register page links to the registration magic link" do
      html = draw(SignInOptions.for_page(:register))

      assert html =~ ~s(id="register-magic-link")
      assert html =~ Routes.path("/users/register/magic-link")
      refute html =~ "QR code"
    end

    test "renders nothing while no method is on" do
      disable("magic_link_login_enabled")

      assert draw(SignInOptions.for_page(:login)) |> String.trim() == ""
    end

    test "the passkey cell is a component rendered only when the options carry passkey" do
      refute draw(SignInOptions.for_page(:login)) =~ "data-passkey-sign-in"
    end
  end

  describe "on a LiveView of the host" do
    setup do
      enable("passkey_login_enabled")
      :ok
    end

    defp user do
      email = "sio_#{System.unique_integer([:positive])}@example.com"
      {:ok, user} = Auth.register_user(%{email: email, password: "ValidPassword123!"})
      {:ok, user} = Auth.admin_confirm_user(user)
      user
    end

    defp add_passkey(user) do
      auth = SoftAuthenticator.new()
      {challenge, options} = Passkeys.registration_options(user)

      {:ok, _passkey} =
        Passkeys.register(user, challenge, SoftAuthenticator.attest(auth, options),
          impersonated: false,
          session_token: Auth.generate_user_session_token(user)
        )

      auth
    end

    defp host(conn, session \\ %{}) do
      live_isolated(conn, SignInOptionsHostLive, session: session)
    end

    defp passkey(view), do: element(view, "#auth-methods-passkey")

    test "the page defines no handle_event of its own" do
      refute function_exported?(SignInOptionsHostLive, :handle_event, 3)
    end

    test "draws the passkey button with the hook, and no suggestions flag", %{conn: conn} do
      {:ok, view, html} = host(conn)

      assert html =~ "data-passkey-sign-in"
      assert html =~ ~s(phx-hook="PasskeySignInComponent")
      # The name an older bundle does not know, so a stale tab sends nothing.
      refute html =~ ~s(phx-hook="PasskeySignIn")
      refute html =~ "data-passkey-suggestions"
      refute html =~ "data-remember-me"
      assert has_element?(view, "#host-page #auth-methods")
    end

    test "the log-in page asks for the suggestions in its email field", %{conn: conn} do
      {:ok, _view, html} = live(conn, Routes.path("/users/log-in"))

      assert html =~ "data-passkey-suggestions"
      assert html =~ ~s(data-remember-me="#user_remember_me")
      assert html =~ ~s(autocomplete="username webauthn")
    end

    test "a passkey signs in through the one-time token and log_in_user", %{conn: conn} do
      user = user()
      auth = add_passkey(user)
      {:ok, view, _html} = host(conn, %{"return_to" => "/shop/checkout"})

      render_hook(passkey(view), "passkey_options", %{})
      assert_reply(view, %{options: options})

      render_hook(
        passkey(view),
        "passkey_sign_in",
        SoftAuthenticator.assert(auth, options, user.uuid)
      )

      {path, _flash} = assert_redirect(view)

      assert path =~ Routes.path("/users/passkey/finish/")
      assert path =~ "return_to=%2Fshop%2Fcheckout"

      conn = get(recycle(conn), path)
      assert get_session(conn, :user_token)
      assert redirected_to(conn) == "/shop/checkout"

      # The link works once.
      assert redirected_to(get(build_conn(), path)) == Routes.path("/users/log-in")
    end

    test "a return_to that is not local never reaches the finish link", %{conn: conn} do
      user = user()
      auth = add_passkey(user)
      {:ok, view, _html} = host(conn, %{"return_to" => "//evil.example"})

      render_hook(passkey(view), "passkey_options", %{})
      assert_reply(view, %{options: options})

      render_hook(
        passkey(view),
        "passkey_sign_in",
        SoftAuthenticator.assert(auth, options, user.uuid)
      )

      {path, _flash} = assert_redirect(view)

      refute path =~ "return_to"
      refute path =~ "evil"
    end

    test "a wrong answer is shown under the button and the challenge is spent", %{conn: conn} do
      user = user()
      auth = add_passkey(user)
      {:ok, view, _html} = host(conn)

      render_hook(passkey(view), "passkey_options", %{})
      assert_reply(view, %{options: options})
      bad = SoftAuthenticator.assert(auth, options, user.uuid, user_verified: false)

      assert render_hook(passkey(view), "passkey_sign_in", bad) =~ "That passkey did not work"
      assert has_element?(view, "#auth-methods-passkey-error[role=alert]")

      good = SoftAuthenticator.assert(auth, options, user.uuid)
      assert render_hook(passkey(view), "passkey_sign_in", good) =~ "That passkey did not work"
    end

    test "a failure stays on screen when the suggestions restart after it", %{conn: conn} do
      {:ok, view, _html} = host(conn)

      assert render_hook(passkey(view), "passkey_failed", %{}) =~ "That passkey did not work"

      # The hook starts a suggestion request after a failed prompt.
      render_hook(passkey(view), "passkey_options", %{"conditional" => true})
      assert_reply(view, %{options: _})
      assert has_element?(view, "#auth-methods-passkey-error")

      # Pressing the button again clears it.
      render_hook(passkey(view), "passkey_options", %{"conditional" => false})
      assert_reply(view, %{options: _})
      refute has_element?(view, "#auth-methods-passkey-error")
    end

    test "answers are rate limited before anything is looked up", %{conn: conn} do
      {:ok, view, _html} = host(conn)

      htmls =
        for _ <- 1..11, do: render_hook(passkey(view), "passkey_sign_in", %{"rawId" => "AA"})

      assert List.last(htmls) =~ "Too many attempts"
    end

    test "options asked outside mount carry no address, so the limit does not count", %{
      conn: conn
    } do
      {:ok, view, _html} = host(conn, %{"late" => true})
      # The late options arrive with the connected mount.
      assert render(view) =~ "data-passkey-sign-in"

      htmls =
        for _ <- 1..15, do: render_hook(passkey(view), "passkey_sign_in", %{"rawId" => "AA"})

      refute Enum.any?(htmls, &(&1 =~ "Too many attempts"))
      assert List.last(htmls) =~ "That passkey did not work"
    end

    test "with no checkbox on the page the site's remember-me default applies", %{conn: conn} do
      user = user()
      auth = add_passkey(user)

      # A forged "true" is ignored: the page has no checkbox to have ticked.
      disable("remember_me_default")
      {:ok, view, _html} = host(conn)
      render_hook(passkey(view), "passkey_options", %{})
      assert_reply(view, %{options: options})
      answer = SoftAuthenticator.assert(auth, options, user.uuid)
      render_hook(passkey(view), "passkey_sign_in", Map.put(answer, "remember_me", "true"))
      {path, _flash} = assert_redirect(view)
      refute path =~ "remember_me"

      enable("remember_me_default")
      {:ok, view, _html} = host(conn)
      render_hook(passkey(view), "passkey_options", %{})
      assert_reply(view, %{options: options})
      answer = SoftAuthenticator.assert(auth, options, user.uuid)
      render_hook(passkey(view), "passkey_sign_in", answer)
      {path, _flash} = assert_redirect(view)
      assert path =~ "remember_me=true"
    end

    test "switched off after the page opened, no challenge is handed out", %{conn: conn} do
      {:ok, view, _html} = host(conn)
      disable("passkey_login_enabled")

      render_hook(passkey(view), "passkey_options", %{})
      assert_reply(view, reply)
      assert reply == %{}
    end

    test "a site with passkey off shows no passkey button on the page", %{conn: conn} do
      disable("passkey_login_enabled")
      {:ok, view, html} = host(conn)

      refute html =~ "data-passkey-sign-in"
      refute has_element?(view, "#auth-methods-passkey")
    end
  end
end
