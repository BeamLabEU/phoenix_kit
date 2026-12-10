defmodule PhoenixKitWeb.Components.LanguageSwitcherItemsTest do
  @moduledoc """
  The headless switcher (`language_switcher_items/1`) and `hreflang_tags/1`.
  """
  use ExUnit.Case, async: false

  import Phoenix.Component
  import Phoenix.LiveViewTest

  alias PhoenixKit.Test.LanguageSettings
  alias PhoenixKitWeb.Components.Core.LanguageSwitcher

  setup do
    LanguageSettings.multilingual!(languages: ~w(en-US et ru), no_prefix: true)
  end

  defp builder(nil), do: "/products"
  defp builder(segment), do: "/#{segment}/products"

  test "the :let inner block renders the host's markup per language" do
    assigns = %{url: &builder/1}

    html =
      rendered_to_string(~H"""
      <LanguageSwitcher.language_switcher_items
        :let={link}
        url={@url}
        current_locale="et"
        class="langs"
      >
        <a href={link.url} data-current={to_string(link.current?)}>{link.code}</a>
      </LanguageSwitcher.language_switcher_items>
      """)

    assert html =~ ~s(<nav class="langs">)
    assert html =~ ~s(<a href="/products" data-current="false">en</a>)
    assert html =~ ~s(<a href="/et/products" data-current="true">et</a>)
    assert html =~ ~s(<a href="/ru/products" data-current="false">ru</a>)
    refute html =~ "btn"
  end

  test "an :item slot with precomputed links and a custom tag" do
    assigns = %{
      links: PhoenixKit.I18n.language_links(%{current_locale: "ru"}, url: &builder/1)
    }

    html =
      rendered_to_string(~H"""
      <LanguageSwitcher.language_switcher_items links={@links} tag="ul" aria-label="Language">
        <:item :let={link}>
          <li class={link.current? && "on"}>{link.hreflang}</li>
        </:item>
      </LanguageSwitcher.language_switcher_items>
      """)

    assert html =~ ~s(<ul aria-label="Language">)
    assert html =~ ~s(<li class="on">ru</li>)
    assert html =~ ~s(>en</li>)
    refute html =~ ~s(<li class="on">en</li>)
  end

  test "without a slot it renders plain links" do
    assigns = %{url: &builder/1}

    html =
      rendered_to_string(~H"""
      <LanguageSwitcher.language_switcher_items url={@url} current_locale="et" hide_current />
      """)

    assert html =~ ~s(href="/ru/products")
    assert html =~ ~s(hreflang="ru")
    refute html =~ ~s(href="/et/products")
  end

  test "the plain links show a sole variant without its region" do
    assigns = %{url: &builder/1}

    html =
      rendered_to_string(~H"""
      <LanguageSwitcher.language_switcher_items url={@url} current_locale="et" />
      """)

    assert html =~ ~r{hreflang="en"[^>]*>\s*English\s*</a>}
    refute html =~ "English (US)"
  end

  test "strategy: :path builds from the current path" do
    assigns = %{}

    html =
      rendered_to_string(~H"""
      <LanguageSwitcher.language_switcher_items
        strategy={:path}
        current_path="/et/about"
        current_locale="et"
      />
      """)

    assert html =~ ~s(href="/about")
    assert html =~ ~s(href="/ru/about")
  end

  test "hreflang_tags/1 renders alternate links with x-default" do
    assigns = %{url: &builder/1}

    html =
      rendered_to_string(~H"""
      <LanguageSwitcher.hreflang_tags url={@url} base_url="https://example.com" />
      """)

    assert html =~ ~s(<link rel="alternate" hreflang="et" href="https://example.com/et/products">)

    assert html =~
             ~s(<link rel="alternate" hreflang="x-default" href="https://example.com/products">)
  end

  describe "a strategy with no page to rebuild" do
    # `PhoenixKit.I18n` reads the path from the context and falls back to "/": every language
    # would link to its home page.
    for strategy <- [:path, :query, :kit] do
      test "language_switcher_items raises for strategy #{strategy}" do
        assigns = %{strategy: unquote(strategy)}

        assert_raise ArgumentError,
                     ~r/language_switcher_items.*needs `context`.*`current_path`/s,
                     fn ->
                       rendered_to_string(~H"""
                       <LanguageSwitcher.language_switcher_items strategy={@strategy} current_locale="et" />
                       """)
                     end
      end

      test "hreflang_tags raises for strategy #{strategy}" do
        assigns = %{strategy: unquote(strategy)}

        assert_raise ArgumentError, ~r/hreflang_tags.*needs `context`.*`current_path`/s, fn ->
          rendered_to_string(~H"""
          <LanguageSwitcher.hreflang_tags strategy={@strategy} base_url="https://example.com" />
          """)
        end
      end
    end

    test "a context or a current path is enough" do
      assigns = %{context: %{url_path: "/et/about", current_locale: "et"}}

      html =
        rendered_to_string(~H"""
        <LanguageSwitcher.language_switcher_items strategy={:path} context={@context} />
        <LanguageSwitcher.hreflang_tags
          strategy={:path}
          current_path="/et/about"
          base_url="https://example.com"
        />
        """)

      assert html =~ ~s(href="/ru/about")
      assert html =~ ~s(<link rel="alternate" hreflang="ru" href="https://example.com/ru/about">)
    end

    test "a host URL builder needs no page, whatever strategy is given beside it" do
      assigns = %{url: &builder/1}

      html =
        rendered_to_string(~H"""
        <LanguageSwitcher.language_switcher_items url={@url} strategy={:path} />
        <LanguageSwitcher.hreflang_tags url={@url} strategy={:path} base_url="https://example.com" />
        """)

      assert html =~ ~s(href="/ru/products")
      assert html =~ ~s(href="https://example.com/ru/products")
    end
  end
end
