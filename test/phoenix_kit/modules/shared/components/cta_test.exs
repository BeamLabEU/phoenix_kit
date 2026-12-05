defmodule PhoenixKit.Modules.Shared.Components.CTATest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest, only: [render_component: 2]

  alias PhoenixKit.Modules.Shared.Components.CTA

  defp cta(attributes, content \\ "Start free trial") do
    render_component(&CTA.render/1, content: content, attributes: attributes)
  end

  defp button_class(html) do
    [class] =
      html
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("a")
      |> LazyHTML.attribute("class")

    String.split(class)
  end

  test "the default is an outline button of the middle size, as before" do
    html = cta(%{"action" => "/signup"})
    classes = button_class(html)

    assert "btn-outline" in classes
    assert "px-8" in classes
    refute "btn-primary" in classes
    assert html =~ ~s(href="/signup")
    assert html =~ ~s(data-cta-style="outline")
  end

  test "primary=\"true\" still means the primary style" do
    classes = button_class(cta(%{"primary" => "true"}))

    assert "btn-primary" in classes
    refute "btn-outline" in classes
  end

  test "style wins over the older primary attribute" do
    classes = button_class(cta(%{"primary" => "true", "style" => "ghost-that-is-unknown"}))
    assert "btn-outline" in classes

    classes = button_class(cta(%{"primary" => "true", "style" => "accent"}))
    assert "btn-accent" in classes
    refute "btn-primary" in classes
  end

  for {style, class} <- [
        {"primary", "btn-primary"},
        {"secondary", "btn-secondary"},
        {"accent", "btn-accent"},
        {"outline", "btn-outline"},
        {"soft", "btn-soft"},
        {"link", "btn-link"}
      ] do
    test "style=#{style} gives #{class}" do
      html = cta(%{"style" => unquote(style)})

      assert unquote(class) in button_class(html)
      assert html =~ ~s(data-cta-style="#{unquote(style)}")
    end
  end

  test "an unknown style is the outline one" do
    html = cta(%{"style" => "sparkly"})

    assert "btn-outline" in button_class(html)
    assert html =~ ~s(data-cta-style="outline")
  end

  test "sizes, and an unknown size is the middle one" do
    assert "btn-sm" in button_class(cta(%{"size" => "sm"}))
    assert "btn-lg" in button_class(cta(%{"size" => "lg"}))

    for size <- ["md", "huge"] do
      classes = button_class(cta(%{"size" => size}))
      refute "btn-sm" in classes
      refute "btn-lg" in classes
      assert "px-8" in classes
    end
  end

  test "banner: a full-width panel with the title and a primary button" do
    html =
      cta(%{
        "style" => "banner",
        "title" => "Ready to try it?",
        "action" => "/signup",
        "size" => "lg"
      })

    panel = html |> LazyHTML.from_fragment() |> LazyHTML.query(~s([data-cta-style="banner"]))
    [panel_class] = LazyHTML.attribute(panel, "class")

    assert "rounded-box" in String.split(panel_class)
    assert "bg-primary/10" in String.split(panel_class)
    assert LazyHTML.text(LazyHTML.query(panel, "p")) =~ "Ready to try it?"
    classes = button_class(html)
    assert "btn-primary" in classes
    assert "btn-lg" in classes
    assert html =~ "Start free trial"
  end

  test "a banner without a title shows the button alone" do
    html = cta(%{"style" => "banner", "title" => "  "})

    assert html =~ ~s(data-cta-style="banner")
    refute html =~ "<p"
  end

  test "the title is ignored outside the banner" do
    refute cta(%{"style" => "primary", "title" => "Heading"}) =~ "Heading"
  end

  test "an empty or # action is no link" do
    for action <- ["", "#"] do
      refute cta(%{"action" => action}) =~ "href="
    end
  end

  test "the content is escaped" do
    html = cta(%{"style" => "banner", "title" => "<b>x</b>"}, "<i>go</i>")

    refute html =~ "<b>x</b>"
    refute html =~ "<i>go</i>"
  end

  test "styles/0 and sizes/0 list the values, the defaults known" do
    assert CTA.styles() == ~w(outline primary secondary accent soft link banner)
    assert CTA.sizes() == ~w(sm md lg)
  end

  describe "forgiving input (review)" do
    test "case and spaces are forgiven in style and size" do
      html = cta(%{"style" => " Primary ", "size" => "LG"})
      assert html =~ ~s(data-cta-style="primary")
      assert "btn-lg" in button_class(html)
    end

    test "an empty style counts as not given, so primary=\"true\" still applies" do
      assert cta(%{"style" => "", "primary" => "true"}) =~ ~s(data-cta-style="primary")
      assert cta(%{"style" => "  ", "primary" => "TRUE"}) =~ ~s(data-cta-style="primary")
    end

    test "an action that is not text renders no link instead of crashing" do
      for action <- [%{url: "/x"}, true, 5, nil] do
        html = cta(%{"action" => action})
        refute html =~ "href="
      end
    end

    test "a banner without a title keeps its button centred" do
      html = cta(%{"style" => "banner"})
      refute html =~ "sm:justify-between"
      assert cta(%{"style" => "banner", "title" => "Ready?"}) =~ "sm:justify-between"
    end
  end

  describe "the action's scheme" do
    test "relative paths, anchors, http(s), mailto and tel are links" do
      for action <- [
            "/signup",
            "signup",
            "./pricing",
            "../up",
            "?plan=pro",
            "#pricing",
            "https://example.com/x",
            "HTTP://example.com",
            "//example.com/x",
            "mailto:hi@example.com",
            "tel:+3725551234",
            "/path/with:colon"
          ] do
        assert cta(%{"action" => action}) =~ "href=", "expected a link for #{inspect(action)}"
        assert cta(%{"style" => "banner", "action" => action}) =~ "href="
      end
    end

    test "any other scheme, however it is spelled, renders no link" do
      for action <- [
            "javascript:alert(1)",
            "JavaScript:alert(1)",
            " javascript:alert(1)",
            "java\tscript:alert(1)",
            "java\nscript:alert(1)",
            "\u0000javascript:alert(1)",
            "\u0001javascript:alert(1)",
            "javascript\u0000:alert(1)",
            "&#106;avascript:alert(1)",
            "&#x6A;avascript:alert(1)",
            "&#0000106avascript:alert(1)",
            "javascript&colon;alert(1)",
            "java&Tab;script:alert(1)",
            "java&NewLine;script:alert(1)",
            "data:text/html,<script>alert(1)</script>",
            "vbscript:msgbox(1)",
            "file:///etc/passwd",
            "blob:https://example.com/x"
          ] do
        refute cta(%{"action" => action}) =~ "href=", "expected no link for #{inspect(action)}"
        refute cta(%{"style" => "banner", "action" => action}) =~ "href="
      end
    end

    test "an action that is not valid UTF-8 is no link, not a crash" do
      assert CTA.safe_action(<<"/path", 0xFF>>) == nil
      refute cta(%{"action" => <<"https://example.com/", 0xC3>>}) =~ "href="
    end
  end
end
