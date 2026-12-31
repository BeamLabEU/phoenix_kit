defmodule PhoenixKit.Test.CSP do
  @moduledoc """
  Content-Security-Policy checks for the tests of host applications.

  > #### Tests only {: .warning}
  >
  > It ships in `lib/` so a host can reach it, like `PhoenixKit.Test.Fixtures`. Nothing here is
  > a supported thing to call from application code.

  An inline `<script>` or `<style>` without the nonce of the policy renders fine in a test and is
  refused in a browser, where nothing but the console says so. `assert_nonced/1` says it in the
  test:

      test "every inline tag of the page is allowed by the policy", %{conn: conn} do
        conn |> get(~p"/") |> PhoenixKit.Test.CSP.assert_nonced()
      end

  The page has to be requested through the pipeline that sets the policy. For the HTML of a
  connected LiveView, pass the first response, which holds the policy:

      conn = get(conn, ~p"/dashboard")
      {:ok, _view, html} = live(conn)
      PhoenixKit.Test.CSP.assert_nonced(html, conn)

  Only opening tags are read. Inline event handlers and `style="…"` attributes, which no nonce
  covers, scripts loaded with `src` and tags a script adds later are not checked.

  Two limits of the reading, both loud rather than silent:

  - The header is split on `,` and `;` as written, so a `report-uri` URL containing a comma
    reads as several policies and raises — a false alarm, not a missed check.
  - A page over 2 MB raises instead of being scanned: past that size one element's body can
    exceed the regex engine's match limit, which fails as an empty scan and would pass
    everything unread. Check a large page in pieces — `assert_nonced/2` takes any HTML
    string — or in a browser.
  """

  @header "content-security-policy"

  # `<script type="…">` a browser runs; any other type is a data block, which no policy
  # refuses. A browser matches the MIME essence — the part before any `;` parameter —
  # against the HTML standard's JavaScript MIME list, so the comparison is on the essence.
  @script_types ["", "module", "importmap", "speculationrules"] ++
                  ~w(application/ecmascript application/javascript application/x-ecmascript
                     application/x-javascript text/ecmascript text/javascript text/javascript1.0
                     text/javascript1.1 text/javascript1.2 text/javascript1.3 text/javascript1.4
                     text/javascript1.5 text/jscript text/livescript text/x-ecmascript
                     text/x-javascript)

  # Above this many bytes a page is refused rather than scanned: one element's lazy body
  # scan can then pass the regex engine's match limit, which fails as an EMPTY scan
  # (Regex.scan answers [] instead of raising), so everything would pass unread — a big
  # data block hides the real scripts after it. Measured on this regex: 4.5 MB still
  # scans, 5 MB does not; the limit is per match, so many medium elements are fine. The
  # threshold stays well under the boundary because it moves with the engine's build.
  @max_bytes 2_000_000

  # A comment (including HTML5 short forms `<!-->` / `<!--->`), an RCDATA
  # element (`<textarea>` / `<title>`, whose body is text, not tags), an inline
  # `<script>` or `<style>` element (self-closing `/>` or with its body), or
  # any other opening tag (so `<!--` or `<script>` inside a quoted attribute is
  # consumed and cannot mislead the scan). An end tag closes its element as a
  # browser honors it: `</name` followed by whitespace, `/` or `>` —
  # `</script x>` and `</style/>` are parse errors a browser still honors, and
  # a stricter pattern here would run the body scan past them and hide every
  # tag after (a silent green). `</scriptx>` closes nothing.
  @element ~r{<!--(?:>|->|.*?(?:-->|\z))|<(textarea|title)(?=[\s/>])(?:"[^"]*"|'[^']*'|[^'"<>])*(?:/\s*>|>.*?(?:</\1(?=[\s/>])[^>]*>|\z))|<(script|style)(?=[\s/>])((?:"[^"]*"|'[^']*'|[^'"<>])*?)(?:(/\s*>)|>.*?(?:</\2(?=[\s/>])[^>]*>|\z))|<[a-z](?:"[^"]*"|'[^']*'|[^'"<>])*>}is
  @attribute ~r{([^\s"'>/=]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+)))?}

  @type policy :: Plug.Conn.t() | String.t()
  @type kind :: :script | :style

  @doc """
  The policy of a `conn` (its `content-security-policy` response header) or of a header value, as
  a map of directive to its list of sources. A `conn` without the header gives `%{}`.

  Of a directive written twice the first is kept, as in a browser. Several policies, in headers
  of their own or in one separated by commas, raise: a browser applies all of them, which one map
  cannot say.

  ## Examples

      iex> PhoenixKit.Test.CSP.directives("default-src 'self'; img-src 'self' data:")
      %{"default-src" => ["'self'"], "img-src" => ["'self'", "data:"]}
  """
  @spec directives(policy) :: %{String.t() => [String.t()]}
  def directives(%Plug.Conn{} = conn) do
    case Plug.Conn.get_resp_header(conn, @header) do
      [] -> %{}
      [header] -> directives(header)
      _several -> raise_several()
    end
  end

  def directives(header) when is_binary(header) do
    policies = header |> String.split(",") |> Enum.reject(&(String.trim(&1) == ""))
    if length(policies) > 1, do: raise_several()

    for policy <- policies,
        directive <- String.split(policy, ";"),
        [name | sources] <- [String.split(directive)],
        reduce: %{} do
      acc -> Map.put_new(acc, String.downcase(name), sources)
    end
  end

  defp raise_several, do: raise("there are several #{@header} policies; check each on its own")

  @doc """
  The nonce the policy allows inline tags of `kind` with, or `nil` when it names none.

  Read from the directive a browser asks for such a tag: `script-src-elem`, else `script-src`,
  else `default-src` (and the same for `:style`). Of several nonces in it this is the first, and
  `assert_nonced/1` accepts that one only.

  ## Examples

      iex> PhoenixKit.Test.CSP.nonce("script-src 'self' 'nonce-abc'")
      "abc"

      iex> PhoenixKit.Test.CSP.nonce("script-src 'self' 'nonce-abc'", :style)
      nil
  """
  @spec nonce(policy, kind) :: String.t() | nil
  def nonce(policy, kind \\ :script) when kind in [:script, :style] do
    policy |> sources(kind) |> nonce_source()
  end

  @doc """
  The opening tags of the inline `<script>` and `<style>` elements of `html`, in their order.

  Left out: a script with `src`, a data block (`type="application/json"`, `"application/ld+json"`)
  and anything in an HTML comment.

  ## Examples

      iex> PhoenixKit.Test.CSP.inline_tags(~s(<script src="/app.js"></script><style>p {}</style>))
      ["<style>"]
  """
  @spec inline_tags(String.t()) :: [String.t()]
  def inline_tags(html) when is_binary(html),
    do: Enum.map(inline_elements(html), fn {_kind, tag, _nonce} -> tag end)

  @doc """
  Checks that the policy of the response lets every inline tag of its page through, and returns
  the `conn`.

  Raises when the response has no policy (there is nothing to check against then), or with the
  list of the tags a browser would refuse. A kind the policy allows with `'unsafe-inline'` and no
  nonce is not checked. A tag allowed by its hash only is reported: this knows nonces.
  """
  @spec assert_nonced(Plug.Conn.t()) :: Plug.Conn.t()
  def assert_nonced(%Plug.Conn{} = conn) do
    conn.resp_body |> IO.iodata_to_binary() |> assert_nonced(conn)
    conn
  end

  @doc """
  Checks the inline tags of `html` against the policy of `conn`, as `assert_nonced/1` does for
  its own page, and returns `html`.

  Instead of a `conn` it takes one nonce for both kinds, or a map with one for each to check:
  `%{script: "abc", style: "def"}`.
  """
  @spec assert_nonced(
          String.t(),
          Plug.Conn.t() | String.t() | %{optional(kind) => String.t() | nil} | nil
        ) :: String.t()
  def assert_nonced(html, %Plug.Conn{} = conn) when is_binary(html) do
    if directives(conn) == %{} do
      raise "the response has no #{@header} header: request the page through the pipeline that sets it"
    end

    nonces =
      for kind <- [:script, :style], not all_inline_allowed?(conn, kind), into: %{} do
        {kind, nonce(conn, kind)}
      end

    assert_nonced(html, nonces)
  end

  def assert_nonced(html, nonces) when is_binary(html) and is_map(nonces) do
    html |> inline_elements() |> check!(nonces)
    html
  end

  def assert_nonced(html, nonce) when is_binary(html) and (is_binary(nonce) or is_nil(nonce)),
    do: assert_nonced(html, %{script: nonce, style: nonce})

  defp check!(elements, nonces) do
    refused =
      for {kind, tag, nonce} <- elements,
          is_map_key(nonces, kind),
          reason = refusal(nonce, nonces[kind]),
          do: "  #{tag}\n    #{reason}"

    if refused != [] do
      raise "inline tags a browser would refuse under the page's Content-Security-Policy:\n\n" <>
              Enum.join(refused, "\n")
    end

    :ok
  end

  defp refusal(_nonce, nil), do: "the policy names no nonce for it"
  defp refusal(nil, _expected), do: "it has no nonce"
  defp refusal(nonce, nonce), do: nil
  defp refusal(_other, _expected), do: "its nonce is not the one of the policy"

  defp inline_elements(html) do
    if byte_size(html) > @max_bytes do
      raise "the page is too large to check reliably (#{byte_size(html)} bytes, over #{@max_bytes}): " <>
              "one element's body can then exceed the regex engine's match limit, which fails " <>
              "as an empty scan and passes everything unread — check this page in pieces " <>
              "(assert_nonced/2 takes any HTML string) or in a browser"
    end

    for [_element, "", name, attributes | tail] <- Regex.scan(@element, html),
        name != "",
        kind = kind(name),
        attributes_map = attributes(attributes),
        inline?(kind, attributes_map) do
      close =
        case tail do
          [self_close] when is_binary(self_close) and self_close != "" -> self_close
          _ -> ">"
        end

      {kind, "<#{name}#{attributes}#{close}", attributes_map["nonce"]}
    end
  end

  defp kind(name), do: if(String.downcase(name) == "script", do: :script, else: :style)

  defp inline?(:style, _attributes), do: true

  defp inline?(:script, attributes) do
    type =
      attributes
      |> Map.get("type", "")
      |> String.split(";", parts: 2)
      |> hd()
      |> String.trim()
      |> String.downcase()

    not is_map_key(attributes, "src") and type in @script_types
  end

  # The first of two attributes with one name is the one a browser reads.
  # `List.last(values)`: the three value alternatives of @attribute are mutually
  # exclusive, and PCRE omits trailing groups that did not participate, so the
  # one that matched is always the last capture returned.
  defp attributes(text) do
    for [_match, name | values] <- Regex.scan(@attribute, text), reduce: %{} do
      acc -> Map.put_new(acc, String.downcase(name), List.last(values) || "")
    end
  end

  # With a nonce or a hash in the directive a browser ignores `'unsafe-inline'`; for
  # scripts it also ignores it beside `'strict-dynamic'`, which trusts only nonced
  # scripts and what they load (style-src takes no 'strict-dynamic').
  defp all_inline_allowed?(policy, kind) do
    case sources(policy, kind) do
      nil ->
        true

      sources ->
        downcased = Enum.map(sources, &String.downcase/1)

        "'unsafe-inline'" in downcased and
          not Enum.any?(sources, &(&1 =~ ~r/\A'(?:nonce|sha256|sha384|sha512)-/i)) and
          not (kind == :script and "'strict-dynamic'" in downcased)
    end
  end

  # `nil`: no directive of the policy speaks of these tags, so it allows them all.
  defp sources(policy, kind) do
    directives = directives(policy)

    Enum.find_value(["#{kind}-src-elem", "#{kind}-src", "default-src"], &directives[&1])
  end

  defp nonce_source(sources) do
    Enum.find_value(sources || [], fn source ->
      case Regex.run(~r/\A'nonce-(.+)'\z/i, source) do
        [_source, nonce] -> nonce
        nil -> nil
      end
    end)
  end
end
