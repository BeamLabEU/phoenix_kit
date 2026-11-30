# PR #1072 — Fix e-mail previews losing their `<style>` under a nonce Content-Security-Policy

**Author:** timujinne · **State:** merged 2026-11-30 (`34cbb6e36`) · **Reviewed:** 2026-11-30 at `b5548ba05` (base `02d19efc8`)

**Verdict:** ready to merge. No bug found. Two points for the guide, two nitpicks.

Read from the diff and the surrounding code. The helper's regexes were copied into scratch
scripts and probed (spec walk, a differential fuzz against lexbor, multi-MB inputs). The
project's suite and a browser were not run here; the browser behaviour named below (nonce
hiding, `srcdoc` inheriting the policy) is from the specification.

## Checked, fine

- **The nonce lands only on `<style>` elements.** Every case where a browser's parser and the
  regex could disagree (foreign content, `<select>`, frameset, `<template>`, `<iframe>`,
  `<script>`) is caught by `leave_alone?/1` first (`<frameset` contains `<frame`). Comments
  (`<!-->`, `--!>`, unterminated), bogus comments, DOCTYPE, CDATA, attribute states, `<style/>`
  and NUL in a tag name match the spec in spot checks. Fuzz: 700k random token-soup documents,
  about 52k stamps; in each, the number of insertions equalled the number of `<style>` elements
  lexbor found carrying that nonce. None on another element, in an attribute or in text.
- **Escaping.** The nonce goes through `Plug.HTML.html_escape`; HEEx escapes the whole `srcdoc`
  value. Written first, it overrides a nonce the message brought.
- **PCRE's match limit.** Nothing raises and nothing is half-rewritten: when the limit hits, the
  rest stays unstamped, as the `@doc` says. No quadratic input found.
- **Who writes the HTML.** Raw HTML comes from host files and module defaults. What a
  `settings.messages` holder types goes through MDEx (`unsafe: false`), `HtmlSanitizer` and
  escaped substitution, so that person cannot write a `<style>`.
- **Both iframes keep `sandbox=""`.** The nonce grants styles only, inside an opaque-origin frame
  without script.
- **LiveView.** `stamp_styles/1` reads the process dictionary that `on_mount PhoenixKitWeb.CSP`
  fills, so the connected render and every patch carry the document's nonce. The expression
  depends only on `@preview`; `srcdoc` is re-sent only when the preview changes. Assigns keep the
  unstamped HTML, and nothing on the send path is touched.
- **Tests.** The LiveView tests assert the nonce in `srcdoc` on the connected render and after
  patches; they fail without the template change. The new regexes do not trip
  `csp_inline_tags_test.exs`.

## Findings

1. **IMPROVEMENT - MEDIUM (guide) — the nonce is now attribute text of the admin page.**
   `email_preview.html.heex:90` and `notification_messages.ex:686` put
   `nonce="…"` inside the parent document's `srcdoc` attribute. Browsers hide `nonce` from
   attribute selectors, not `srcdoc`: `iframe[srcdoc*='nonce="a']` can read it. With the
   single-atom setting (`csp_nonce_assign_key: :csp_nonce`), `assign_keys/0` gives both kinds the
   same assign, so that value is also the script nonce.
   - It needs CSS injection into the admin page, which the nonce'd `style-src` already blocks, and
     the nonce was already in the DOM inside the signed LiveView session attribute. A wider
     exposure, not a new one. No exploit was built.
   - No code change. Add a sentence to the guide and the `@doc`: a host that shows these previews
     is better off with separate script and style nonces (`%{script: …, style: …}`).
2. **IMPROVEMENT - MEDIUM (guide or UI) — mail that bails out previews with no styles and no
   explanation.** The bail-out is a substring match, so a template with Gmail markup
   (`<script type="application/ld+json">`), an inline `<svg>` icon, `<img alt="<svg>">` or
   `<!-- <script> -->` is left unstamped. The guide lists the tags and calls the cost cosmetic,
   which is accurate and easy to miss. Name the ld+json and svg cases in the guide, or show a
   "styles are not previewed under this policy" hint when the stamped HTML equals the input and
   the input holds a `<style`.
3. **NITPICK — the new guide section does not mention `style="…"` attributes.** The kit's own
   e-mail layouts have no `<style>` element; they style with attributes, which need
   `style-src-attr 'unsafe-inline'` (the guide says so elsewhere). Link it from the preview
   section, or a reader concludes the helper makes a preview complete under a strict policy.
4. **NITPICK — speed on token-dense input.** 24 MB of `<p>x</p>` takes about 7 s, linear, in the
   LiveView process; a realistic mail takes milliseconds. A size cap that skips stamping would
   bound it. No change needed.

## Merge order

Merges cleanly onto main.

## After the merge

Merged on GitHub with a merge commit, no conflict. No code was changed on main after the
merge; findings 1–4 are open.
