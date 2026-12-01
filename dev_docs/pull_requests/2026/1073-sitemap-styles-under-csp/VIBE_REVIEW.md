# PR #1073 — recheck after the merge (`c5b33c698`, plus `3b5a82d3c`)

Rechecked the stylesheet routes, the HTML sitemap head, the five CSS files, the XSL
substitution and the guide against merged main. `sitemap_stylesheets_test.exs`,
`stylesheet_prefix_test.exs`, `csp_inline_tags_test.exs` and `root_routes_option_test.exs`
pass (part of the 151-test run over the CSP/sitemap files, 0 failures; the new escaping
test included).

## Confirmed

- `css_style/1` accepts only `table.css`/`minimal.css`; `html.css` is a literal match only
  under `/assets/sitemap/`; any other `.css` name (any case) is 404, not the default XSL.
  No path traversal: `serve_css_file/2` is reached only with whitelisted file names.
- CSS answers `text/css; charset=utf-8` with `max-age=86400`; XSL answers
  `application/xslt+xml` with the same header; the placeholder `__SITEMAP_CSS__` is replaced
  only in `serve_xsl_file/3` and never reaches a browser.
- Grok's post-merge fixes are in place and correct: `.columns-1` now sits above the
  media-query rules in `sitemap-html.css` (same specificity, so order decides), with a
  comment saying so and an order assertion in `sitemap_stylesheets_test.exs`;
  `package_contents_test.exs` lists all four XSL files plus the five CSS files.
- The guide's "What a nonce does not cover" matches the merge resolutions recorded for
  #1075/#1077: one exempt document (the public API guide), the module bullet ending at
  "carry no nonce.", the calendar bullet limited to browsers without constructed
  stylesheets, no CDN-libraries bullet.

## Fixed on main (this review) — Claude's finding 3, the unescaped href

The configured `:url_prefix` flows raw into every href the prefix reaches
(`Routes.prefix_base/0` does not percent-encode), and none of the three interpolation
points escaped it: a prefix containing `&`, `"` or `<` broke the XSL's `<link>`
attribute, the `<?xml-stylesheet?>` pseudo-attribute and the HTML page's `<link>`
alike. All three now go through the module's own `UrlEntry.escape_xml/1`:

- `Web.Controller.css_href/2` (the XSL's `<link href>`),
- `Generator.build_xsl_line/2` and `build_index_xsl_line/2` (the `<?xml-stylesheet?>`
  line of every generated sitemap file — files already on disk pick this up only when
  regenerated, same as before),
- `HtmlGenerator.html_head/1` (the HTML sitemap's `<link href>`).

`stylesheet_prefix_test.exs` gains a test that sets the prefix to `/a&b"c<d` and asserts
all four hrefs arrive escaped (`&amp;` `&quot;` `&lt;`) and the raw form appears nowhere.
11 tests in the two sitemap test files, 0 failures.

## Left

- Claude's finding 1 stands and belongs in the CHANGELOG at release, not in a review
  commit: during a rolling deploy an old node answers `/assets/sitemap/table.css?v=<new>`
  with the table XSL (`200`, `application/xslt+xml`, `max-age=86400`); a shared cache can
  keep that body for a day. "Purge `/assets/sitemap*` after a rolling deploy."
- Nothing else found in the controller's routing, the ETS-cached HTML path or the
  `hide_disabled_routes` gating of the CSS/XSL branches.
