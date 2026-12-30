defmodule PhoenixKitWeb.Components.CookieConsentScopeTest do
  @moduledoc """
  Core's layouts hand the signed-in user's scope to Legal's cookie banner.

  Legal's "Hide for authenticated users" setting is decided inside
  `PhoenixKit.Modules.Legal.CookieConsent.cookie_consent/1` from its
  `phoenix_kit_current_scope` attribute. A call that leaves the attribute out
  passes `nil`, which reads as a visitor, so the banner showed to signed-in
  users on every admin and dashboard page whatever the setting said.

  Legal is a separate package that core's test run doesn't load, so the
  layouts' Legal branch can't render here; this reads the templates instead.
  `assigns[...]` rather than `@...` keeps a page without a scope rendering.
  """
  use ExUnit.Case, async: true

  @layouts [
    "lib/phoenix_kit_web/components/layout_wrapper.ex",
    "lib/phoenix_kit_web/components/layouts/dashboard.html.heex",
    "lib/phoenix_kit_web/components/layouts/root.html.heex"
  ]

  @call "<PhoenixKit.Modules.Legal.CookieConsent.cookie_consent"
  @scope_attr "phoenix_kit_current_scope={assigns[:phoenix_kit_current_scope]}"

  for path <- @layouts do
    test "#{Path.basename(path)} passes the scope to every cookie banner" do
      calls =
        unquote(path)
        |> File.read!()
        |> String.split(@call)
        |> tl()
        |> Enum.map(fn rest -> rest |> String.split("/>", parts: 2) |> hd() end)

      assert calls != [], "no cookie_consent call found in #{unquote(path)}"

      for attrs <- calls do
        assert attrs =~ @scope_attr
      end
    end
  end
end
