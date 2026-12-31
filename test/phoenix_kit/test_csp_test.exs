defmodule PhoenixKit.TestCSPTest do
  @moduledoc """
  `PhoenixKit.Test.CSP`, the check a host runs over its own pages: what it reads as an inline tag
  and what it says about one the policy would refuse.
  """
  use ExUnit.Case, async: true

  alias PhoenixKit.Test.CSP

  doctest CSP

  defp page(policy, body) do
    conn = Plug.Test.conn(:get, "/")

    conn =
      if policy,
        do: Plug.Conn.put_resp_header(conn, "content-security-policy", policy),
        else: conn

    Plug.Conn.send_resp(conn, 200, body)
  end

  describe "directives/1" do
    test "reads a conn and a header value the same way" do
      policy = "default-src 'self'; Script-Src 'self'  'nonce-abc' ;; upgrade-insecure-requests"

      expected = %{
        "default-src" => ["'self'"],
        "script-src" => ["'self'", "'nonce-abc'"],
        "upgrade-insecure-requests" => []
      }

      assert CSP.directives(policy) == expected
      assert CSP.directives(page(policy, "")) == expected
    end

    test "keeps the first of a directive written twice, and is empty without a header" do
      assert CSP.directives("img-src 'self'; img-src *") == %{"img-src" => ["'self'"]}
      assert CSP.directives(page(nil, "")) == %{}
    end

    test "raises for a response with several policies" do
      conn =
        Plug.Test.conn(:get, "/")
        |> Plug.Conn.prepend_resp_headers([
          {"content-security-policy", "default-src 'self'"},
          {"content-security-policy", "img-src *"}
        ])

      assert_raise RuntimeError, ~r/several/, fn -> CSP.directives(conn) end

      # The same two in one header.
      joined = "default-src 'self', script-src 'unsafe-inline'"
      assert_raise RuntimeError, ~r/several/, fn -> CSP.directives(joined) end

      assert_raise RuntimeError, ~r/several/, fn ->
        CSP.assert_nonced(page(joined, "<script>1</script>"))
      end
    end
  end

  test "nonce/2 reads the directive a browser asks: -elem, the kind's own, default-src" do
    assert CSP.nonce("default-src 'nonce-d'") == "d"
    assert CSP.nonce("default-src 'nonce-d'; style-src 'nonce-s'", :style) == "s"
    assert CSP.nonce("script-src 'nonce-a'; script-src-elem 'nonce-e'") == "e"
    assert CSP.nonce("style-src 'nonce-a'; style-src-elem 'nonce-e'", :style) == "e"
    # The kind has a directive of its own, so `default-src` is not asked.
    assert CSP.nonce("default-src 'nonce-d'; script-src 'self'") == nil
    assert CSP.nonce("img-src 'self'") == nil
    assert CSP.nonce(page(nil, "")) == nil
  end

  describe "inline_tags/1" do
    test "finds a tag over several lines, in capitals and with a `>` in an attribute" do
      html = """
      <script
        nonce="a"
      >1</script>
      <STYLE>p {}</STYLE>
      <script data-x="a > b">2</script>
      """

      assert CSP.inline_tags(html) == [
               ~s(<script\n  nonce="a"\n>),
               "<STYLE>",
               ~s(<script data-x="a > b">)
             ]
    end

    test "leaves out what no policy refuses as an inline tag" do
      html = """
      <script defer src="/app.js"></script>
      <script type="application/ld+json">{}</script>
      <!-- <script>old()</script> -->
      <scripted-element></scripted-element>
      <script type="module">document.write("<style>")</script>
      """

      assert CSP.inline_tags(html) == [~s(<script type="module">)]
    end

    # `data-src` is not `src`: the script is inline.
    test "reads attributes by their whole name" do
      assert CSP.inline_tags(~s(<script data-src="/a.js">1</script>)) ==
               [~s(<script data-src="/a.js">)]
    end

    test "matches a script type by its MIME essence, as a browser does" do
      # Parameters do not make a script a data block, and the legacy names are
      # JavaScript too: a browser runs all of these and applies script-src.
      for type <- ["text/javascript; charset=utf-8", "text/x-javascript", "text/livescript"] do
        assert CSP.inline_tags(~s(<script type="#{type}">1</script>)) ==
                 [~s(<script type="#{type}">)]
      end

      # A data block with parameters is still a data block.
      assert CSP.inline_tags(~s(<script type="application/ld+json; charset=utf-8">{}</script>)) ==
               []
    end
  end

  describe "assert_nonced/1" do
    @policy "script-src 'self' 'nonce-abc'; style-src 'nonce-def'"

    test "passes a page whose tags carry the nonce of their kind, and returns the conn" do
      conn =
        page(@policy, ~s(<style nonce="def">p {}</style><script nonce='abc'>1</script>))

      assert CSP.assert_nonced(conn) == conn
    end

    test "names each refused tag and why" do
      conn =
        page(@policy, """
        <script nonce="abc">1</script>
        <script id="forgotten">2</script>
        <style nonce="abc">p {}</style>
        """)

      error = assert_raise RuntimeError, fn -> CSP.assert_nonced(conn) end

      assert error.message =~ ~s(<script id="forgotten">\n    it has no nonce)
      assert error.message =~ ~s(<style nonce="abc">\n    its nonce is not the one of the policy)
      refute error.message =~ ~s(<script nonce="abc">)
    end

    test "a `data-nonce` is no nonce" do
      conn = page(@policy, ~s(<script data-nonce="abc">1</script>))
      assert_raise RuntimeError, ~r/it has no nonce/, fn -> CSP.assert_nonced(conn) end
    end

    test "the first of two attributes with one name is the one read" do
      conn = page(@policy, ~s(<script nonce="abc" nonce="other">1</script>))
      assert CSP.assert_nonced(conn) == conn
    end

    test "refuses an inline tag under a policy that names no nonce" do
      conn = page("default-src 'self'", "<script>1</script>")
      assert_raise RuntimeError, ~r/names no nonce/, fn -> CSP.assert_nonced(conn) end
    end

    test "does not check a kind the policy lets through whole" do
      html = "<style>p {}</style>"

      assert CSP.assert_nonced(page("script-src 'nonce-abc'", html))
      assert CSP.assert_nonced(page("style-src 'unsafe-inline'", html))

      # A browser ignores 'unsafe-inline' beside a nonce.
      assert_raise RuntimeError, ~r/it has no nonce/, fn ->
        CSP.assert_nonced(page("style-src 'unsafe-inline' 'nonce-abc'", html))
      end
    end

    test "a response without a policy is an error, not a pass" do
      assert_raise RuntimeError, ~r/no content-security-policy header/, fn ->
        CSP.assert_nonced(page(nil, "<p>nothing inline</p>"))
      end
    end

    test "a script type with parameters is checked like the script it is" do
      conn = page(@policy, ~s(<script type="text/javascript; charset=utf-8">1</script>))
      assert_raise RuntimeError, ~r/it has no nonce/, fn -> CSP.assert_nonced(conn) end
    end

    test "'strict-dynamic' ignores 'unsafe-inline' for scripts, as a browser does" do
      html = "<script>1</script>"

      # Beside 'strict-dynamic' a browser refuses an inline script with no nonce,
      # even with 'unsafe-inline' present.
      assert_raise RuntimeError, ~r/names no nonce/, fn ->
        CSP.assert_nonced(page("script-src 'strict-dynamic' 'unsafe-inline' https:", html))
      end

      # 'unsafe-inline' alone still lets it through, as before.
      assert CSP.assert_nonced(page("script-src 'unsafe-inline' https:", html))

      # A nonce still works beside 'strict-dynamic'.
      assert CSP.assert_nonced(
               page(
                 "script-src 'strict-dynamic' 'nonce-abc' 'unsafe-inline'",
                 ~s(<script nonce="abc">1</script>)
               )
             )

      # 'strict-dynamic' is a script directive: a style keeps its 'unsafe-inline'.
      assert CSP.assert_nonced(
               page("style-src 'strict-dynamic' 'unsafe-inline'", "<style>p {}</style>")
             )
    end
  end

  test "a page too large to scan reliably raises instead of passing unread" do
    # Past the threshold one element's body can exceed the regex engine's match
    # limit, which fails as an empty scan — everything would pass unchecked.
    html = "<script>var a = \"" <> String.duplicate("x", 2_100_000) <> "\";</script>"

    assert_raise RuntimeError, ~r/too large to check reliably/, fn ->
      CSP.assert_nonced(html, %{script: "abc"})
    end

    assert_raise RuntimeError, ~r/too large/, fn -> CSP.inline_tags(html) end

    # Under the threshold the same shape scans normally.
    small = "<script>var a = \"" <> String.duplicate("x", 1_000) <> "\";</script>"
    assert CSP.inline_tags(small) == ["<script>"]
  end

  test "assert_nonced/2 takes one nonce, or one per kind" do
    html = ~s(<script nonce="a">1</script><style nonce="b">p {}</style>)

    assert CSP.assert_nonced(html, %{script: "a", style: "b"}) == html
    assert CSP.assert_nonced(html, %{script: "a"}) == html
    assert_raise RuntimeError, ~r/<style nonce="b">/, fn -> CSP.assert_nonced(html, "a") end
    # A nonce that was looked up and not found must not let everything through.
    assert_raise RuntimeError, ~r/names no nonce/, fn -> CSP.assert_nonced(html, nil) end
  end

  test "assert_nonced/2 with a conn checks other HTML against its policy" do
    policy = "script-src 'nonce-a'; style-src 'nonce-b'"
    html = ~s(<script nonce="a">1</script><style nonce="b">p {}</style>)

    assert CSP.assert_nonced(html, page(policy, "")) == html
    assert CSP.assert_nonced("<script>1</script>", page("script-src 'unsafe-inline'", ""))

    assert_raise RuntimeError, ~r/it has no nonce/, fn ->
      CSP.assert_nonced("<script>1</script>", page(policy, ""))
    end

    assert_raise RuntimeError, ~r/no content-security-policy header/, fn ->
      CSP.assert_nonced(html, page(nil, ""))
    end
  end

  test "self-closing SVG style, short HTML5 comments, attributes, and RCDATA are handled accurately" do
    # Self-closing <style/> in SVG must not swallow a following <script>.
    assert CSP.inline_tags("<svg><style/></svg><script>alert(1)</script>") == [
             "<style/>",
             "<script>"
           ]

    assert_raise RuntimeError, ~r/<script>/, fn ->
      CSP.assert_nonced(
        "<svg><style/></svg><script>alert(1)</script>",
        page("style-src 'unsafe-inline'; script-src 'nonce-abc'", "")
      )
    end

    # HTML5 short comments `<!-->` and `<!--->` end immediately.
    assert CSP.inline_tags("<!--><script>1</script>-->") == ["<script>"]
    assert CSP.inline_tags("---><!---><script>1</script>-->") == ["<script>"]

    # `<!--` inside a quoted attribute is not an HTML comment.
    assert CSP.inline_tags(~s(<input value="<!--"><script>1</script><!-- -->)) == ["<script>"]

    # `<script>` / `<style>` inside quoted attributes or RCDATA are text, not live tags.
    assert CSP.inline_tags(~s(<div data-x="<script>1</script>"></div>)) == []
    assert CSP.inline_tags("<textarea><script>1</script></textarea>") == []
    assert CSP.inline_tags("<title><style>p{}</style></title>") == []

    # Unclosed opening tags stay linear-time rather than rescanning to EOF quadratically.
    unclosed = String.duplicate("<div a=\"b\" ", 10_000) <> "<script>1</script>"
    {elapsed_us, tags} = :timer.tc(fn -> CSP.inline_tags(unclosed) end)
    assert tags == ["<script>"]
    assert elapsed_us < 1_000_000
  end

  test "an end tag with attributes or a slash closes its element, as a browser honors it" do
    # `</script x>` and `</style/>` are parse errors a browser still honors. A
    # stricter close pattern runs the body scan past them and hides every tag
    # after — a silent green.
    assert CSP.inline_tags("<script nonce=\"abc\">var a=1;</script x><script>evil()</script>") ==
             [
               "<script nonce=\"abc\">",
               "<script>"
             ]

    assert CSP.inline_tags("<style>p{}</style/><script>evil()</script>") == [
             "<style>",
             "<script>"
           ]

    assert_raise RuntimeError, ~r/<script>/, fn ->
      CSP.assert_nonced(
        "<style>p{}</style/><script>evil()</script>",
        page("style-src 'unsafe-inline'; script-src 'nonce-abc'", "")
      )
    end

    # RCDATA ends the same way.
    assert CSP.inline_tags("<textarea>text</textarea x><script>evil()</script>") == ["<script>"]

    # `</scriptx>` is text, not an end tag: the body scan continues past it.
    assert CSP.inline_tags("<script>var s = \"</scriptx>\";</script><style>p{}</style>") == [
             "<script>",
             "<style>"
           ]
  end
end
