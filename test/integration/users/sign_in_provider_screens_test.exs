defmodule PhoenixKit.Integration.Users.SignInProviderScreensTest do
  @moduledoc """
  The pages that show a sign-in provider draw what its declaration says: the log-in and sign-up
  pages, "Add account", the profile and Settings → Authorization; what a fault in a module's
  part leaves of them; what the Authorization page writes of the keys; and who may switch a
  sign-in module on.
  """
  use PhoenixKitWeb.ConnCase, async: false

  @moduletag :capture_log

  import ExUnit.CaptureLog
  import Phoenix.LiveViewTest

  import PhoenixKit.Test.OAuthSignInHelpers,
    only: [setup_providers: 0, set: 2, without_handler: 1]

  alias PhoenixKit.ModuleRegistry
  alias PhoenixKit.Settings
  alias PhoenixKit.SignInOptions
  alias PhoenixKit.SignInProvider
  alias PhoenixKit.Test.RateLimitIsolation
  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Users.OAuthAvailability
  alias PhoenixKit.Users.OAuthProvider
  alias PhoenixKit.Users.Permissions
  alias PhoenixKit.Users.Roles
  alias PhoenixKit.Utils.Routes
  alias PhoenixKitWeb.Components.AccountMenu
  alias PhoenixKitWeb.Components.OAuthButtons
  alias PhoenixKitWeb.Live.Components.UserSettings

  # What `setup_providers/0` stores.
  @github_secret "github-client-secret-0123456789"

  defmodule ModuleParts do
    @moduledoc false
    use Phoenix.Component

    def logo(assigns), do: ~H|<svg class={@class} data-logo="module"></svg>|
    def steps(assigns), do: ~H|<li data-step="module">Enter {@callback_url}</li>|

    def broken_logo(assigns), do: ~H|<svg data-logo={String.to_integer(@class)}></svg>|
    def broken_steps(assigns), do: ~H|<li>{String.to_integer(@callback_url)}</li>|
    def not_a_template(_assigns), do: :the_secret_value
    def thrown(_assigns), do: throw(:the_secret_value)
    def exits(_assigns), do: exit(:the_secret_value)
    def unsafe(_assigns), do: {:safe, [:the_secret_value]}
    def not_text(_assigns), do: {:safe, ["<li data-step>", <<255>>]}

    def steps_with_assign(assigns) do
      assigns = Phoenix.Component.assign(assigns, :word, "assigned")
      ~H|<li data-step="assigned">{@word}</li>|
    end

    def declaration(overrides) do
      field = fn name ->
        %{name: name, label: fn -> "Module #{name}" end, hint: fn -> "Hint for #{name}" end}
      end

      Map.merge(
        %{
          id: :github,
          name: "Module GitHub",
          icon: &__MODULE__.logo/1,
          handler: PhoenixKit.SignInProvider.Github,
          credentials: [field.(:client_id), field.(:client_secret)],
          setup: &__MODULE__.steps/1
        },
        overrides
      )
    end
  end

  # Answers for GitHub when PhoenixKit does not. Nothing here calls it.
  defmodule OtherHandler do
    @moduledoc false
    @behaviour PhoenixKit.SignInProvider.Handler

    @impl true
    def request(conn, _context), do: conn
    @impl true
    def callback(conn, _context), do: {:error, conn, :cancelled}
  end

  # A sign-in module as the modules page sees it: its switch is the provider's.
  defmodule GithubModule do
    @moduledoc false
    use PhoenixKit.Module

    alias PhoenixKit.Integration.Users.SignInProviderScreensTest.ModuleParts

    @impl PhoenixKit.Module
    def module_key, do: "test_auth_github"
    @impl PhoenixKit.Module
    def module_name, do: "Test GitHub sign-in"
    @impl PhoenixKit.Module
    def enabled?, do: PhoenixKit.Settings.get_boolean_setting("oauth_github_enabled", false)
    @impl PhoenixKit.Module
    def enable_system, do: write("true")
    @impl PhoenixKit.Module
    def disable_system, do: write("false")
    @impl PhoenixKit.Module
    def sign_in_providers do
      overrides = Application.get_env(:phoenix_kit, :test_sign_in_declaration, %{})
      [ModuleParts.declaration(overrides)]
    end

    defp write(value),
      do: PhoenixKit.Settings.update_setting("oauth_github_enabled", value)
  end

  setup %{conn: conn} do
    setup_providers()

    for {{SignInProvider, :logged, _} = key, _} <- :persistent_term.get(),
        do: :persistent_term.erase(key)

    {:ok, conn: conn}
  end

  defp register_module do
    :ok = ModuleRegistry.register(GithubModule)
    on_exit(fn -> ModuleRegistry.unregister(GithubModule) end)
  end

  # What the module declares from now on, in every process: a LiveView is one of its own.
  defp declares(overrides) do
    Application.put_env(:phoenix_kit, :test_sign_in_declaration, overrides)
    on_exit(fn -> Application.delete_env(:phoenix_kit, :test_sign_in_declaration) end)
  end

  defp html(component, assigns), do: render_component(component, assigns)
  defp parsed(html), do: LazyHTML.from_fragment(html)
  defp found(html, selector), do: html |> parsed() |> LazyHTML.query(selector)
  defp count(html, selector), do: html |> found(selector) |> Enum.count()
  defp text_of(html, selector), do: html |> found(selector) |> LazyHTML.text()

  defp buttons, do: html(&OAuthButtons.oauth_buttons/1, %{})

  defp add_account,
    do: html(&AccountMenu.add_account_modal/1, %{id: "add", current_path: "/"})

  defp linked_user do
    {:ok, user} =
      Auth.register_user(
        %{
          email: "screens_#{System.unique_integer([:positive])}@example.com",
          password: "ValidPassword123!"
        },
        RateLimitIsolation.unique_ip()
      )

    %OAuthProvider{}
    |> OAuthProvider.changeset(%{
      user_uuid: user.uuid,
      provider: "github",
      provider_uid: "4711"
    })
    |> Repo.insert!()

    user
  end

  defp profile(user),
    do: render_component(UserSettings, id: "profile", user: user, sections: [:oauth])

  # ── What a declaration puts on the pages ───────────────────────────

  describe "a module's provider" do
    setup do
      register_module()
    end

    test "has its name and logo on the buttons and in \"Add account\"" do
      for {page, label} <- [
            {buttons(), "Continue with Module GitHub"},
            {add_account(), "Add Module GitHub account"}
          ] do
        link = ~s(a[href*="/users/auth/github"])
        assert text_of(page, link) =~ label
        assert count(page, link <> ~s( svg[data-logo="module"])) == 1
        # Google beside it is PhoenixKit's.
        assert text_of(page, ~s(a[href*="/users/auth/google"])) =~ "Google"
      end
    end

    test "has its name and logo on the sign-in and sign-up pages", %{conn: conn} do
      for path <- ["/users/log-in", "/users/register"] do
        page = conn |> get(Routes.path(path)) |> html_response(200)
        link = ~s(a[href*="/users/auth/github"])

        assert text_of(page, link) =~ "Module GitHub", path
        assert count(page, link <> ~s( svg[data-logo="module"])) == 1
      end
    end

    test "has its name and logo in the profile, linked or to connect" do
      page = profile(linked_user())

      assert count(page, ~s(svg[data-logo="module"])) == 1
      assert page =~ "Module GitHub"
      assert text_of(page, ~s(button[phx-value-provider="google"])) =~ "Connect Google"
      # Facebook is not offered for connecting.
      assert count(page, ~s(button[phx-value-provider="facebook"])) == 0

      {:ok, other} =
        Auth.register_user(
          %{email: "other@example.com", password: "ValidPassword123!"},
          RateLimitIsolation.unique_ip()
        )

      assert text_of(profile(other), ~s(button[phx-value-provider="github"])) =~
               "Connect Module GitHub"
    end

    test "is drawn on the Authorization page from its declaration", %{conn: conn} do
      view = authorization(conn)
      page = render(view)

      assert page =~ "Module GitHub Sign-In"
      assert page =~ "Module GitHub OAuth Credentials"
      assert page =~ "Module client_id"
      assert has_element?(view, ~s(input[placeholder="Hint for client_id"]))
      assert count(page, ~s(h3 svg[data-logo="module"])) == 1
      # The steps are the module's, the list and the address around them PhoenixKit's, once.
      assert count(page, ~s(ol li[data-step="module"])) == 1
      assert text_of(page, ~s(li[data-step="module"])) =~ "/users/auth/github/callback"
      assert count(page, ~s(button[data-pk-copy$="/users/auth/github/callback"])) == 1
      assert count(page, "ol") == 3
    end
  end

  # ── A provider nobody serves ───────────────────────────────────────

  # Switched on and with keys, but nothing answers for it: PhoenixKit's handler has left and no
  # module brings one.
  describe "a provider without a handler" do
    test "has no button in any list", %{conn: conn} do
      without_handler(PhoenixKit.SignInProvider.Github)
      github = ~s(a[href*="/users/auth/github"])
      google = ~s(a[href*="/users/auth/google"])

      assert OAuthAvailability.configured_providers() == [:google, :facebook]
      assert SignInOptions.for_page(:login).oauth_providers == [:google, :facebook]
      assert SignInOptions.for_page(:register).oauth_providers == [:google, :facebook]

      for page <- [
            buttons(),
            add_account(),
            conn |> get(Routes.path("/users/log-in")) |> html_response(200),
            conn |> get(Routes.path("/users/register")) |> html_response(200)
          ] do
        assert count(page, github) == 0
        assert count(page, google) == 1
      end

      {:ok, user} =
        Auth.register_user(
          %{email: "unserved@example.com", password: "ValidPassword123!"},
          RateLimitIsolation.unique_ip()
        )

      assert count(profile(user), ~s(button[phx-value-provider="github"])) == 0
      assert count(profile(user), ~s(button[phx-value-provider="google"])) == 1
      # A link made earlier keeps its name.
      assert profile(linked_user()) =~ "GitHub"
    end

    # A module comes or goes with no setting written, so a cached list must not hold either.
    test "the cached list follows who serves, with no setting written" do
      start_supervised!({PhoenixKit.Cache.Registry, []})
      start_supervised!({PhoenixKit.Cache, name: :settings})
      without_handler(PhoenixKit.SignInProvider.Github)
      declares(%{handler: OtherHandler})

      assert OAuthAvailability.configured_providers_cached() == [:google, :facebook]
      register_module()
      assert OAuthAvailability.configured_providers_cached() == [:google, :github, :facebook]
      :ok = ModuleRegistry.unregister(GithubModule)
      assert OAuthAvailability.configured_providers_cached() == [:google, :facebook]
    end
  end

  # ── A module's fault ───────────────────────────────────────────────

  describe "a part of a module that fails" do
    setup do
      register_module()
    end

    for {kind, icon, setup} <- [
          {"raises", :broken_logo, :broken_steps},
          {"returns no template", :not_a_template, :not_a_template},
          {"throws", :thrown, :thrown},
          {"exits", :exits, :exits},
          {"returns what cannot be written", :unsafe, :unsafe},
          {"returns bytes that are not text", :not_text, :not_text}
        ] do
      test "the logo or the steps that #{kind}: the pages stand", %{conn: conn} do
        declares(%{
          icon: Function.capture(ModuleParts, unquote(icon), 1),
          setup: Function.capture(ModuleParts, unquote(setup), 1)
        })

        {pages, log} = with_log(fn -> [buttons(), add_account(), profile(linked_user())] end)

        for page <- pages, do: assert(page =~ "Module GitHub")
        # The general icon in the place of the logo.
        assert count(hd(pages), ~s(a[href*="/users/auth/github"] .hero-link)) == 1
        assert log =~ "the icon of the github sign-in provider"
        if unquote(kind) == "raises", do: assert(log =~ "raised ArgumentError")
        refute log =~ "the_secret_value"

        assert conn |> get(Routes.path("/users/log-in")) |> html_response(200) =~ "Module GitHub"

        page = conn |> authorization() |> render()
        assert page =~ "Module GitHub OAuth Credentials"
        assert count(page, "li[data-step]") == 0
      end
    end

    test "steps that use assign/3 are drawn", %{conn: conn} do
      declares(%{setup: &ModuleParts.steps_with_assign/1})

      page = conn |> authorization() |> render()
      assert text_of(page, ~s(li[data-step="assigned"])) == "assigned"
    end

    test "a label or a hint that cannot be had gives way to the field's name", %{conn: conn} do
      bad = fn name, label, hint -> %{name: name, label: label, hint: hint} end

      declares(%{
        credentials: [
          bad.(:client_id, fn -> raise "the_secret_value" end, fn -> 42 end),
          bad.(:client_secret, fn -> <<255>> end, fn -> throw(:the_secret_value) end)
        ]
      })

      {view, log} = with_log(fn -> authorization(conn) end)

      for {name, type} <- [client_id: "text", client_secret: "password"] do
        input = ~s(input[type="#{type}"][name="settings[oauth_github_#{name}]"])
        assert has_element?(view, input)
        assert render(view) =~ ~s(>#{name}<) or text_of(render(view), "label") =~ "#{name}"
      end

      assert has_element?(view, ~s(input[placeholder="client_id"]))
      assert log =~ "the label of the github sign-in provider"
      refute log =~ "the_secret_value"
    end
  end

  # ── What the Authorization page writes ─────────────────────────────

  defp authorization(conn) do
    {admin, _token} = create_admin_user()

    {:ok, view, _html} =
      conn |> log_in_user(admin) |> live(Routes.path("/admin/settings/authorization"))

    view
  end

  defp settings_form(view, params),
    do: form(view, "#authorization_settings_form", %{"settings" => params})

  defp edit(view, params), do: view |> settings_form(params) |> render_change()

  defp save(view, params \\ %{}) do
    page = view |> settings_form(params) |> render_submit()
    assert page =~ "Authorization settings updated successfully"
    page
  end

  defp stored(key), do: Settings.get_settings_direct([key])[key]

  defp secret_input(provider, name),
    do: ~s(input[name="settings[oauth_#{provider}_#{name}]"])

  describe "the secrets of the Authorization page" do
    test "the field of a provider that is off is not on the page", %{conn: conn} do
      set("oauth_github_enabled", false)
      view = authorization(conn)

      refute has_element?(view, secret_input(:github, :client_secret))
      assert has_element?(view, ~s(input[name="settings[oauth_github_client_id]"]))
      assert has_element?(view, secret_input(:google, :client_secret))

      edit(view, %{"oauth_github_enabled" => "true"})
      assert has_element?(view, secret_input(:github, :client_secret))
    end

    test "a secret field asks the browser for no stored password", %{conn: conn} do
      view = authorization(conn)

      for {provider, name} <- [
            google: :client_secret,
            github: :client_secret,
            facebook: :app_secret
          ] do
        assert has_element?(
                 view,
                 secret_input(provider, name) <> ~s([autocomplete="new-password"])
               )
      end
    end

    # The browser puts into an input without focus what the page rendered, so a typed secret
    # is lost at the next change unless the page gives it back.
    test "typed before another field is changed: it stays in its field and is saved", context do
      view = authorization(context.conn)
      typed = "typed-github-secret-0123456789"

      edit(view, %{"oauth_github_client_secret" => typed})
      edit(view, %{"oauth_github_client_id" => "another-github-id"})
      edit(view, %{"oauth_google_client_id" => "another-google-id"})
      assert has_element?(view, secret_input(:github, :client_secret) <> ~s([value="#{typed}"]))

      refute save(view) =~ typed
      assert stored("oauth_github_client_secret") == typed
      assert stored("oauth_github_client_id") == "another-github-id"
    end

    test "half-typed: a refused save keeps it in its field", %{conn: conn} do
      view = authorization(conn)
      before = stored("oauth_github_client_secret")

      page = view |> settings_form(%{"oauth_github_client_secret" => "abc"}) |> render_submit()

      refute page =~ "Authorization settings updated successfully"
      assert has_element?(view, secret_input(:github, :client_secret) <> ~s([value="abc"]))
      assert stored("oauth_github_client_secret") == before
    end

    test "typed and erased again: the stored one stays", %{conn: conn} do
      view = authorization(conn)
      edit(view, %{"oauth_github_client_secret" => "half"})
      edit(view, %{"oauth_github_client_secret" => ""})
      save(view)

      assert stored("oauth_github_client_secret") == @github_secret
    end

    test "typed and erased again: the test button tries the stored one", %{conn: conn} do
      view = authorization(conn)
      edit(view, %{"oauth_github_client_secret" => "half"})
      edit(view, %{"oauth_github_client_secret" => ""})

      page = view |> element(~s(button[phx-value-provider="github"])) |> render_click()
      assert page =~ "GitHub OAuth credentials are properly formatted"
    end

    test "typed half and the switch turned off: the stored one stays", %{conn: conn} do
      for switch <- ["oauth_enabled", "oauth_github_enabled"] do
        set("oauth_enabled", true)
        set("oauth_github_enabled", true)
        view = authorization(conn)
        edit(view, %{"oauth_github_client_secret" => "half"})
        edit(view, %{switch => "false"})
        save(view)

        assert stored("oauth_github_client_secret") == @github_secret, switch
        assert stored(switch) == "false"
      end
    end

    test "typed in full and the switch turned off: it is saved with its ID", %{conn: conn} do
      for switch <- ["oauth_enabled", "oauth_github_enabled"] do
        set("oauth_enabled", true)
        set("oauth_github_enabled", true)
        typed = "typed-before-#{switch}-0123456789"
        view = authorization(conn)
        edit(view, %{"oauth_github_client_id" => switch, "oauth_github_client_secret" => typed})
        edit(view, %{switch => "false"})
        save(view)

        assert stored("oauth_github_client_id") == switch
        assert stored("oauth_github_client_secret") == typed
      end
    end

    test "typed and the switch turned off and on again: it is still in its field", context do
      view = authorization(context.conn)
      typed = "typed-github-secret-0123456789"

      for switch <- ["oauth_enabled", "oauth_github_enabled"] do
        edit(view, %{"oauth_github_client_secret" => typed})
        edit(view, %{switch => "false"})
        edit(view, %{"qr_login_enabled" => "true"})
        refute has_element?(view, secret_input(:github, :client_secret))
        edit(view, %{switch => "true"})

        assert has_element?(view, secret_input(:github, :client_secret) <> ~s([value="#{typed}"]))
      end
    end

    test "typed and the switch turned off and on again: the test button tries it", %{conn: conn} do
      view = authorization(conn)
      edit(view, %{"oauth_github_client_secret" => "half"})
      edit(view, %{"oauth_github_enabled" => "false"})
      edit(view, %{"oauth_github_enabled" => "true"})

      page = view |> element(~s(button[phx-value-provider="github"])) |> render_click()
      assert page =~ "GitHub secret looks too short to be real"
    end

    test "a page left open does not put an old secret over a newer one", %{conn: conn} do
      view = authorization(conn)
      set("oauth_github_client_secret", "newer-github-secret-9876543210")
      save(view)

      assert stored("oauth_github_client_secret") == "newer-github-secret-9876543210"
    end

    test "a new one is written, and the page knows of it after the save", %{conn: conn} do
      set("oauth_github_client_secret", "")
      view = authorization(conn)
      save(view, %{"oauth_github_client_secret" => "  a-new-github-secret-123456  "})
      assert stored("oauth_github_client_secret") == "a-new-github-secret-123456"

      # The field is empty again; the page still holds a secret, for its placeholder and the
      # test button, and a second save keeps the stored one.
      assert has_element?(
               view,
               secret_input(:github, :client_secret) <> ~s([placeholder*="already configured"])
             )

      page = view |> element(~s(button[phx-value-provider="github"])) |> render_click()
      assert page =~ "GitHub OAuth credentials are properly formatted"

      save(view)
      assert stored("oauth_github_client_secret") == "a-new-github-secret-123456"
    end

    test "a save that does not touch a secret keeps the placeholder and the test button",
         %{conn: conn} do
      view = authorization(conn)
      save(view)

      assert has_element?(
               view,
               secret_input(:github, :client_secret) <> ~s([placeholder*="already configured"])
             )

      page = view |> element(~s(button[phx-value-provider="github"])) |> render_click()
      assert page =~ "GitHub OAuth credentials are properly formatted"
    end
  end

  # ── The languages ──────────────────────────────────────────────────

  # A name put into a sentence of PhoenixKit's must not bring the sentence back in English.
  test "the sentences that name a provider are translated in every language" do
    sentences = [
      "Continue with %{provider}",
      "Add %{provider} account",
      "%{provider} Sign-In",
      "%{provider} OAuth Credentials",
      "Copy this URL to the %{provider} app settings",
      "Sign-in with this provider is not available."
    ]

    locales = Gettext.known_locales(PhoenixKitWeb.Gettext) -- ["en"]
    assert length(locales) >= 9

    for locale <- locales, msgid <- sentences do
      Gettext.with_locale(PhoenixKitWeb.Gettext, locale, fn ->
        text = Gettext.gettext(PhoenixKitWeb.Gettext, msgid, provider: "Xyz")

        assert text != String.replace(msgid, "%{provider}", "Xyz"), "#{locale}: #{msgid}"
        if msgid =~ "%{provider}", do: assert(text =~ "Xyz", "#{locale}: #{msgid}")
      end)
    end
  end

  # ── The client IDs of the Authorization page ───────────────────────

  # An ID and its secret are one pair: a page left open must not put its old ID beside a
  # secret saved since.
  describe "the client IDs of the Authorization page" do
    test "a page left open writes no ID it did not change", %{conn: conn} do
      view = authorization(conn)
      set("oauth_github_client_id", "newer-github-id")
      set("oauth_github_client_secret", "newer-github-secret-9876543210")
      save(view)

      assert stored("oauth_github_client_id") == "newer-github-id"
      assert stored("oauth_github_client_secret") == "newer-github-secret-9876543210"
    end

    test "a secret typed on a page left open is written with the ID it was typed for", context do
      view = authorization(context.conn)
      google = stored("oauth_google_client_id")
      set("oauth_google_client_id", "newer-google-id")
      set("oauth_github_client_id", "newer-github-id")
      set("oauth_github_client_secret", "newer-github-secret-9876543210")
      save(view, %{"oauth_github_client_secret" => "rotated-github-secret-0123456789"})

      assert stored("oauth_github_client_id") == "github-client-id"
      assert stored("oauth_github_client_secret") == "rotated-github-secret-0123456789"
      # Another provider's pair is not touched.
      refute google == "newer-google-id"
      assert stored("oauth_google_client_id") == "newer-google-id"
    end

    test "spaces around an ID are no change, also on the next save", %{conn: conn} do
      view = authorization(conn)
      set("oauth_github_client_id", "newer-github-id")
      edit(view, %{"oauth_github_client_id" => "github-client-id  "})

      for _ <- 1..2 do
        save(view)
        assert stored("oauth_github_client_id") == "newer-github-id"
      end
    end

    test "a changed one is written, and an emptied one", %{conn: conn} do
      view = authorization(conn)
      save(view, %{"oauth_github_client_id" => " another-github-id "})
      assert stored("oauth_github_client_id") == "another-github-id"

      save(view, %{"oauth_github_client_id" => ""})
      assert stored("oauth_github_client_id") == ""
    end
  end

  # ── Who may switch a sign-in module ────────────────────────────────

  describe "the switch of a sign-in module on the modules page" do
    setup do
      register_module()
      set("oauth_github_enabled", false)
    end

    defp as_role(conn, permissions) do
      {:ok, role} = Roles.create_role(%{name: "Modules#{System.unique_integer([:positive])}"})
      for key <- permissions, do: {:ok, _} = Permissions.grant_permission(role.uuid, key)

      {:ok, user} =
        Auth.register_user(
          %{
            email: "role_#{System.unique_integer([:positive])}@example.com",
            password: "ValidPassword123!"
          },
          RateLimitIsolation.unique_ip()
        )

      {:ok, user} = Auth.admin_confirm_user(user)
      {:ok, _} = Roles.assign_role(user, role.name)

      {:ok, view, _html} =
        conn |> log_in_user(user) |> live(Routes.path("/admin/modules"))

      view
    end

    defp toggle(view), do: render_click(view, "toggle_module", %{"key" => "test_auth_github"})

    test "needs settings.security besides modules", %{conn: conn} do
      view = as_role(conn, ["modules"])

      assert toggle(view) =~ "Access denied"
      assert stored("oauth_github_enabled") == "false"
    end

    test "also when the declaration is not valid", %{conn: conn} do
      declares(%{name: ""})
      assert SignInProvider.from_module(GithubModule) == []
      view = as_role(conn, ["modules"])

      assert toggle(view) =~ "Access denied"
      assert stored("oauth_github_enabled") == "false"
    end

    test "is switched with both", %{conn: conn} do
      view = as_role(conn, ["modules", "settings", "settings.security"])
      toggle(view)

      assert stored("oauth_github_enabled") == "true"
    end
  end
end
