# PR #1072 — recheck after the merge (`34cbb6e36`)

Rechecked `PhoenixKitWeb.CSP.stamp_styles/2`, both preview iframes, and the guide
section against the merged code. `csp_stamp_styles_test.exs` passes (29 tests).
The lexbor fuzz named in `CLAUDE_REVIEW.md` was not repeated.

## Confirmed

The nonce is written only onto a `<style>` opening tag, and only after
`leave_alone?/1` has rejected a document that contains `<script`, `<svg`,
`<math`, `<iframe`, `<frame`, `<object`, `<embed`, `<select` or `<template`.
The page's nonce is escaped and placed first, so it wins over a nonce the
message brought. Both previews call `stamp_styles/1` in the `srcdoc` attribute
and keep `sandbox=""`. Assigns hold the unstamped HTML. A missing nonce returns
the HTML unchanged.

Claude's findings 1–4 match the code. No further bug showed up in the tokenizer
or the two call sites.

## Fixed on main

Findings 1–3 were guide and `@doc` gaps, and the review already said to close
them there.

- The preview section of `guides/content-security-policy.md` now says the check
  is a substring, and names a `<script type="application/ld+json">` block, an
  inline `<svg>`, and the letters `<script` inside a comment. It also says the
  kit's own layouts style with `style="…"` attributes, which need
  `style-src-attr 'unsafe-inline'` and which `stamp_styles/2` does not touch.
- The same section says the nonce is text of the admin page's `srcdoc`
  attribute, and shows a separate script and style nonce. `CSP.stamp_styles/2`'s
  `@doc` says the same.

## Left

Finding 4 stands: a multi-megabyte token-dense body is linear and slow in the
LiveView process. A realistic mail is milliseconds. No size cap.
