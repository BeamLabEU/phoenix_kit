defmodule PhoenixKitWeb.Users.EmailCarryTest do
  @moduledoc """
  A typed email address follows the links between the sign-in and sign-up
  pages (`PhoenixKitWeb.Users.EmailCarry`):

  - login → magic link (and back), registration → magic-link registration
    (and back) carry it as `?email=`, next to `return_to` and in the page's
    language;
  - a username is not carried;
  - the page reached fills its field from a well-formed address only.

  `async: false`: languages are global.
  """
  use PhoenixKitWeb.ConnCase, async: false

  alias PhoenixKit.Modules.Languages
  alias PhoenixKit.Utils.Routes
  alias PhoenixKitWeb.Users.EmailCarry

  @moduletag :capture_log

  defp href(view, selector) do
    [href] =
      view
      |> element(selector)
      |> render()
      |> Floki.parse_fragment!()
      |> Floki.attribute("a", "href")

    href
  end

  defp query(href), do: href |> URI.parse() |> Map.get(:query, nil) |> decode()
  defp decode(nil), do: %{}
  defp decode(query), do: URI.decode_query(query)

  defp field_value(html, selector) do
    case html |> Floki.parse_document!() |> Floki.attribute(selector, "value") do
      [value] -> value
      [] -> nil
    end
  end

  defp type_login(view, value) do
    view
    |> element("#user_email_or_username")
    |> render_change(%{"user" => %{"email_or_username" => value}})
  end

  describe "EmailCarry" do
    test "carries a trimmed email address and nothing else" do
      assert EmailCarry.carry("  max@example.com ") == "max@example.com"
      assert EmailCarry.carry("max") == nil
      assert EmailCarry.carry("max@localhost") == nil
      assert EmailCarry.carry("a b@example.com") == nil
      assert EmailCarry.carry("a\u0000b@example.com") == nil
      assert EmailCarry.carry(<<0xFF, "@example.com">>) == nil
      assert EmailCarry.carry(String.duplicate("a", 150) <> "@example.com") == nil
      # Refused by its byte size before it is walked.
      assert EmailCarry.carry(String.duplicate("a", 1_000_000) <> "@example.com") == nil
      # Multi-byte characters within the length still pass.
      assert EmailCarry.carry("ä" <> String.duplicate("é", 100) <> "@example.com") ==
               "ä" <> String.duplicate("é", 100) <> "@example.com"

      assert EmailCarry.carry(nil) == nil
      assert EmailCarry.from_param(%{"email" => ["max@example.com"]}) == nil
    end

    test "builds the path with return_to and the address, dropping what does not belong" do
      assert EmailCarry.path("/users/log-in", nil, "max") == Routes.path("/users/log-in")

      assert query(EmailCarry.path("/users/log-in", "//evil.com", "max@example.com")) ==
               %{"email" => "max@example.com"}
    end
  end

  describe "login → magic link" do
    test "the address typed into the login form fills the magic-link page", %{conn: conn} do
      {:ok, view, _html} = live(conn, Routes.path("/users/log-in"))

      assert query(href(view, "#login-magic-link")) == %{}

      type_login(view, " max@example.com ")
      link = href(view, "#login-magic-link")
      assert query(link) == %{"email" => "max@example.com"}
      assert query(href(view, "#login-register")) == %{"email" => "max@example.com"}

      {:ok, _magic, html} = live(conn, link)
      assert field_value(html, "#magic_link_email") == "max@example.com"
    end

    test "a username is not carried, and a later username drops the address", %{conn: conn} do
      {:ok, view, _html} = live(conn, Routes.path("/users/log-in"))

      type_login(view, "maxdon")
      assert query(href(view, "#login-magic-link")) == %{}

      type_login(view, "max@example.com")
      type_login(view, "maxdon")
      assert query(href(view, "#login-magic-link")) == %{}
    end

    test "return_to and the page's language are kept", %{conn: conn} do
      {:ok, _} = Languages.enable_system()
      {:ok, _} = Languages.add_language("de-DE")
      previous = Gettext.get_locale(PhoenixKitWeb.Gettext)
      on_exit(fn -> Gettext.put_locale(PhoenixKitWeb.Gettext, previous) end)

      {:ok, view, _html} =
        live(conn, Routes.path("/users/log-in", locale: "de") <> "?return_to=%2Fshop%2Fcart")

      type_login(view, "max@example.com")
      link = href(view, "#login-magic-link")

      assert URI.parse(link).path == Routes.path("/users/magic-link", locale: "de")
      assert URI.parse(link).path =~ "/de/"
      assert query(link) == %{"email" => "max@example.com", "return_to" => "/shop/cart"}

      {:ok, magic, html} = live(conn, link)
      assert field_value(html, "#magic_link_email") == "max@example.com"
      # The way back keeps both too.
      assert query(href(magic, "#magic-link-password-sign-in")) ==
               %{"email" => "max@example.com", "return_to" => "/shop/cart"}
    end

    test "the login form keeps a plain POST and reports only its own field", %{conn: conn} do
      {:ok, _view, html} = live(conn, Routes.path("/users/log-in"))
      doc = Floki.parse_document!(html)

      assert Floki.attribute(doc, "#login_form", "action") == [Routes.path("/users/log-in")]
      assert Floki.attribute(doc, "#login_form", "phx-change") == []
      assert Floki.attribute(doc, "#login_form", "phx-submit") == []
      assert Floki.attribute(doc, "#user_email_or_username", "phx-change") == ["email_typed"]
      assert Floki.attribute(doc, "#user_password", "phx-change") == []
    end
  end

  describe "the page reached" do
    test "a junk, overlong or listed parameter fills nothing", %{conn: conn} do
      long = String.duplicate("a", 160) <> "@example.com"

      for value <- ["<script>alert(1)</script>", "max", long, "a b@example.com"] do
        path = Routes.path("/users/magic-link") <> "?" <> URI.encode_query(%{"email" => value})
        {:ok, _view, html} = live(conn, path)
        assert field_value(html, "#magic_link_email") in [nil, ""]

        path = Routes.path("/users/log-in") <> "?" <> URI.encode_query(%{"email" => value})
        {:ok, view, html} = live(conn, path)
        assert field_value(html, "#user_email_or_username") in [nil, ""]
        assert query(href(view, "#login-magic-link")) == %{}
      end

      {:ok, _view, html} = live(conn, Routes.path("/users/magic-link") <> "?email[]=a@b.co")
      assert field_value(html, "#magic_link_email") in [nil, ""]
    end

    test "an address-shaped value is escaped, never echoed raw", %{conn: conn} do
      value = ~s(x"><b>@example.com)
      path = Routes.path("/users/magic-link") <> "?" <> URI.encode_query(%{"email" => value})
      {:ok, _view, html} = live(conn, path)

      refute html =~ ~s("><b>@)
      assert field_value(html, "#magic_link_email") == value
    end

    test "the magic-link request address leaves the carried address out", %{conn: conn} do
      email = "carry_#{System.unique_integer([:positive])}@example.com"
      path = Routes.path("/users/magic-link") <> "?" <> URI.encode_query(%{"email" => email})
      {:ok, view, _html} = live(conn, path)

      view |> form("#magic_link_form") |> render_submit()
      render_async(view, 5_000)
      patched = assert_patch(view, 5_000)

      assert patched =~ "request="
      refute patched =~ "email"
      refute patched =~ URI.encode_www_form(email)
    end
  end

  describe "magic link → login" do
    test "the address typed on the magic-link page fills the login field", %{conn: conn} do
      {:ok, view, _html} = live(conn, Routes.path("/users/magic-link"))

      assert query(href(view, "#magic-link-password-sign-in")) == %{}

      view
      |> form("#magic_link_form", magic_link: %{email: "max@example.com"})
      |> render_change()

      link = href(view, "#magic-link-password-sign-in")
      assert query(link) == %{"email" => "max@example.com"}
      assert query(href(view, "#magic-link-register")) == %{"email" => "max@example.com"}

      {:ok, login, html} = live(conn, link)
      assert field_value(html, "#user_email_or_username") == "max@example.com"
      # Prefilled, so the Magic link button carries it straight back.
      assert query(href(login, "#login-magic-link")) == %{"email" => "max@example.com"}
    end
  end

  describe "registration ↔ magic-link registration" do
    test "the address typed on the sign-up form fills the magic-link sign-up", %{conn: conn} do
      {:ok, view, _html} = live(conn, Routes.path("/users/register?return_to=%2Fshop"))

      view
      |> form("#registration_form", user: %{email: "max@example.com"})
      |> render_change()

      link = href(view, "#register-magic-link")
      assert query(link) == %{"email" => "max@example.com", "return_to" => "/shop"}
      assert query(href(view, "#register-sign-in"))["email"] == "max@example.com"

      {:ok, magic, html} = live(conn, link)
      assert field_value(html, "#email") == "max@example.com"

      # Both ways back keep where the visitor was headed.
      back = href(magic, "#magic-register-password")
      assert query(back) == %{"email" => "max@example.com", "return_to" => "/shop"}

      assert query(href(magic, "#magic-register-sign-in")) ==
               %{"email" => "max@example.com", "return_to" => "/shop"}

      {:ok, _register, html} = live(conn, back)
      assert field_value(html, "#user_email") == "max@example.com"
    end

    test "the magic-link sign-up passes on what is typed there", %{conn: conn} do
      {:ok, view, _html} = live(conn, Routes.path("/users/register/magic-link"))

      view
      |> form("#registration-link-form", %{"email" => "max@example.com"})
      |> render_change()

      assert query(href(view, "#magic-register-password")) == %{"email" => "max@example.com"}
    end

    test "the magic-link sign-up keeps a local return_to only", %{conn: conn} do
      {:ok, view, _html} =
        live(conn, Routes.path("/users/register/magic-link") <> "?return_to=%2Forders%2F7")

      assert query(href(view, "#magic-register-password")) == %{"return_to" => "/orders/7"}
      assert query(href(view, "#magic-register-sign-in")) == %{"return_to" => "/orders/7"}

      {:ok, view, _html} =
        live(conn, Routes.path("/users/register/magic-link") <> "?return_to=%2F%2Fevil.example")

      assert query(href(view, "#magic-register-password")) == %{}
    end

    test "a username-like value typed on the sign-up form is not carried", %{conn: conn} do
      {:ok, view, _html} = live(conn, Routes.path("/users/register"))

      view
      |> form("#registration_form", user: %{email: "maxdon"})
      |> render_change()

      assert query(href(view, "#register-magic-link")) == %{}
    end
  end

  describe "the address leaves the address bar once read" do
    for {page, field} <- [
          {"/users/log-in", "#user_email_or_username"},
          {"/users/magic-link", "#magic_link_email"},
          {"/users/register", "#user_email"},
          {"/users/register/magic-link", "#email"}
        ] do
      test "#{page} patches ?email= away, keeping the rest and the filled field", %{conn: conn} do
        path = Routes.path(unquote(page))

        with_email = path <> "?email=max%40example.com&return_to=%2Fshop"
        {:ok, view, html} = live(conn, with_email)
        assert field_value(html, unquote(field)) == "max@example.com"

        # The connected mount patches the address in its join reply, which
        # the test client applies without telling the test; the same
        # `handle_params` hook runs on a patch, where it can be observed.
        render_patch(view, with_email)
        assert_patch(view, path <> "?return_to=%2Fshop")
        assert field_value(render(view), unquote(field)) == "max@example.com"
      end
    end

    test "with nothing else in the query the bare path stays", %{conn: conn} do
      path = Routes.path("/users/log-in")
      {:ok, view, _html} = live(conn, path)
      render_patch(view, path <> "?email=max%40example.com")
      assert_patch(view, path)
    end

    test "email[]= is taken away too (no patch loop)", %{conn: conn} do
      path = Routes.path("/users/magic-link")
      {:ok, view, _html} = live(conn, path)
      render_patch(view, path <> "?email[]=a@b.co&return_to=%2Fshop")
      assert_patch(view, path <> "?return_to=%2Fshop")
    end

    test "a page without ?email= is not patched", %{conn: conn} do
      path = Routes.path("/users/log-in")
      {:ok, view, _html} = live(conn, path)
      render_patch(view, path <> "?return_to=%2Fshop")
      # The test's own patch, and nothing after it.
      assert_patch(view, path <> "?return_to=%2Fshop")
      refute_patched(view)
    end

    test "the dead render keeps the parameter (no redirect before the field is filled)",
         %{conn: conn} do
      conn = get(conn, Routes.path("/users/log-in") <> "?email=max%40example.com")
      html = html_response(conn, 200)
      assert field_value(html, "#user_email_or_username") == "max@example.com"
    end

    test "a non-local double-slash path with ?email= does not crash LiveView", %{conn: conn} do
      url =
        "http://www.example.com/" <> Routes.path("/users/log-in") <> "?email=max%40example.com"

      {:ok, view, html} = live(conn, url)
      assert field_value(html, "#user_email_or_username") == "max@example.com"
      refute_patched(view)
    end
  end
end
