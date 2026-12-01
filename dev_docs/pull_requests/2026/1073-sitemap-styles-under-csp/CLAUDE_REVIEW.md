# PR #1073 — Fix the sitemap in a browser losing its styles under a nonce Content-Security-Policy

**Author:** timujinne · **State:** merged 2026-11-30 (`c5b33c698`) · **Reviewed:** 2026-11-30 at `e45b92596` (base `02d19efc8`)

**Verdict:** ready to merge. No bug found. One note for the release, two nitpicks.

Read from the diff and the surrounding code; the branch's tests were read, not run. No browser
run here (the PR reports one in Chromium).

## Checked, fine

- **`:style` never reaches a file path.** `css_style/1` accepts exactly `table.css` and
  `minimal.css`; `html.css` is matched literally and only under `/assets/sitemap/`. `TABLE.CSS`,
  `table.css.css`, `other.css` and `html.css` under `sitemap-index` answer 404. A name that does
  not end in `.css` gets the table XSL, as on main.
- **Headers.** `text/css; charset=utf-8`, so `nosniff` is no problem. `max-age=86400`, no
  `immutable`: a stale `?v=` heals within a day.
- **No cached body goes stale.** The HTML sitemap is cached in ETS only, so no body from before
  the upgrade survives the restart. Sitemap XML files already on disk point at the same XSL URL
  as before and pick up the new XSL without regeneration.
- **`Routes.path("/assets/…", locale: :none)`** takes the reserved-path branch: no locale, no
  database read, no request state. Safe in the generator's Oban job and at boot.
- **The CSS is the old CSS.** Compared rule by rule with the inline styles at `02d19efc8`,
  whitespace-normalised: identical in all five files, the `\:` selectors of `sitemap-html.css`
  included. The one addition, `.note`, is the removed `style="…"` attribute of the two table
  XSLs.
- **XSL.** Well-formed after substitution, one placeholder each, `<link/>` is a void element under
  `method="html"`. The `.xsl` files are read in one place (`serve_xsl_file/3`); nothing copies or
  serves them raw, so the literal `__SITEMAP_CSS__` never reaches a browser.
- **Routing.** No new route; `hidden?()` covers the CSS branches. A kit mounted at `/` with a
  `root:` list lacking `:sitemap_assets` gets an unstyled HTML sitemap, which the PR documents.
- **Docs and lint agree.** `CLAUDE.md` is a symlink to `AGENTS.md`; the text, the guide and
  `@exempt` in `csp_inline_tags_test.exs` now name one exempt document (the public API guide).
- The new tests would fail on main.

## Findings

1. **IMPROVEMENT - MEDIUM (release note only) — a rolling deploy behind a shared cache.** During
   a mixed-version deploy an old node answers `/assets/sitemap/table.css?v=<new>` with the table
   XSL (`200`, `application/xslt+xml`, `max-age=86400`): on main an unknown `:style` falls through
   to `serve_xsl_file(conn, "sitemap-table.xsl")`. A CDN or proxy can keep that body for a day and
   browsers refuse it as a stylesheet. Single-node and cache-less hosts are not affected. Nothing
   to change in the code; a line in the CHANGELOG entry ("purge `/assets/sitemap*` after a rolling
   deploy") is enough.
2. **NITPICK — `test/phoenix_kit/package_contents_test.exs:34-36`** lists all five CSS files but
   two of the four XSL files (`sitemap-minimal.xsl` and `sitemap-index-table.xsl` are missing).
   The test is real (it reads the tarball of `mix hex.build`); list all four.
3. **NITPICK — `controller.ex:482-485`** writes the href into the XSL without XML attribute
   escaping. Only the configured URL prefix and the app version reach it, and `generator.ex`
   already writes the same prefix unescaped into `<?xml-stylesheet?>`, so a prefix with `&` or
   `"` breaks both alike. Optional.

## Merge order

Merges cleanly onto main and onto #1072. #1075 and #1077 then conflict in
`guides/content-security-policy.md` (each edits the "What a nonce does not cover" list this PR
also edits). Text-only conflicts; whoever merges second resolves them.

## After the merge

Merged on GitHub with a merge commit, no conflict. No code was changed on main after the
merge; findings 1–3 are open.

## Other agents' fixes, re-checked 2026-12-01

Read at `4ef2bc20f`; all hold.

- **`.columns-1` moved above the media-query rules** (`3b5a82d3c`). Right: same specificity, so the
  later rule wins, and the base rule came last. The inline style on main before this PR had the
  same order, so the one-column HTML sitemap predates the PR; I missed it in the rule-by-rule
  comparison, which only checked that nothing changed.
- **The prefix is XML-escaped in all three hrefs** (`ddb038645`, my finding 3) and **braces are
  doubled in the XSL href only** (`4ef2bc20f`): the XSL `<link>` is a literal result element, so
  its attribute is a value template; the HTML page's link and the `<?xml-stylesheet?>` line are
  not, and are left alone. The order (braces, then entities) is right.
- **Finding 2** is fixed (all four XSL files listed). **Finding 1** is still owed at release.

Sitemap, CSP and package tests: part of a 266-test run, 0 failures.
