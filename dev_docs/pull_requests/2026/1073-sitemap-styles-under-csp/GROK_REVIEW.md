# PR #1073 — recheck after the merge (`c5b33c698`)

Rechecked the stylesheet routes, the HTML sitemap head, the five CSS files and
the guide note. `sitemap_stylesheets_test.exs` passes (6 tests). No browser.

## Confirmed

`css_style/1` accepts only `table.css` and `minimal.css`. `html.css` is a
literal match and only on `/assets/sitemap/`. Any other `*.css` name is 404,
including `TABLE.CSS` and `html.css` under `sitemap-index`. An unknown name
that does not end in `.css` still gets the table XSL. The CSS responses are
`text/css` with `charset=utf-8` (Plug's default) and `max-age=86400`. The XSL
files are read in `serve_xsl_file/3` and the `__SITEMAP_CSS__` placeholder is
replaced there; the files on disk still contain the placeholder. The HTML
sitemap links to `Routes.path("/assets/sitemap/html.css", locale: :none)` and
has no inline `<style>`. `/assets` is a reserved prefix, so the path takes no
locale segment.

The guide's "What a nonce does not cover" list matches the merge resolutions
described for #1075 and #1077: one exempt document (the public API guide), the
module bullet ending at "carry no nonce.", the calendar bullet limited to
browsers without constructed stylesheets, and no CDN-libraries bullet.

## BUG - MEDIUM — the two-column rules never won

`sitemap-html.css` had a valid `.md\:columns-2` and `.lg\:columns-3` after
`4629925b9` fixed the doubled backslash. `.columns-1 { column-count: 1 }` came
later in the file and has the same specificity, so a window of any width stayed
on one column. The same order was already in the inline `<style>` this file was
copied from, so the layout was one column before the move as well. The
selector fix did not make the responsive rules apply.

`.columns-1` now sits above those media queries. The HTML sitemap test asserts
that order.

## Fixed on main

Claude's finding 2: `package_contents_test.exs` now lists all four XSL files
(`sitemap-minimal.xsl` and `sitemap-index-table.xsl` were missing). The
assertion was not run here; it builds a Hex tarball.

## Left

- Finding 1 stands, and it belongs in the CHANGELOG at release: during a
  rolling deploy an old node answers `/assets/sitemap/table.css?v=<new>` with
  the table XSL (`200`, `application/xslt+xml`, `max-age=86400`). Purge
  `/assets/sitemap*` after that deploy.
- Finding 3 stands. `serve_xsl_file/3` writes the href without XML escaping.
  `Generator` already writes the same prefix unescaped into
  `<?xml-stylesheet?>`. Only the configured prefix and the app version reach
  either string.
