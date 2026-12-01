# PR #1072 — recheck after the merge (`34cbb6e36`, plus `3b5a82d3c`)

Rechecked `PhoenixKitWeb.CSP.stamp_styles/2`, both `srcdoc` call sites, the guide section
and the `@doc` against merged main. `csp_stamp_styles_test.exs`, `csp_test.exs` and
`csp_inline_tags_test.exs` pass (part of a 151-test run over the CSP/sitemap files, 0
failures).

## Confirmed

- The nonce is written only on `<style>` opening tags, only when `leave_alone?/1` has not
  rejected the document, and `Plug.HTML.html_escape/1` escapes it; written first, so it
  overrides a nonce the message brought. A missing/empty nonce returns the HTML unchanged.
- Both preview iframes (`email_preview.html.heex:90`, `notification_messages.ex:686`) keep
  `sandbox=""` and call `stamp_styles/1`, which reads the process dictionary that
  `on_mount PhoenixKitWeb.CSP` fills — the connected render carries the nonce too.
- Grok's post-merge doc additions are in place: the `@doc` and the guide's preview section
  name the substring bail-out (`<script type="application/ld+json">`, inline `<svg>`,
  `<script` in a comment), the `style="…"` attribute case (`style-src-attr
  'unsafe-inline'`), and the `srcdoc`-attribute exposure with the separate-nonce advice
  (`csp_nonce_assign_key: %{script: …, style: …}`).

## Finding 4 (no size cap) — deliberately left, with the reasoning on record

Claude called it a nitpick ("no change needed"), Grok left it. My own read of the input
source agrees: the stamped HTML comes from host-authored files and module defaults, not
from a request — what a `settings.messages` holder types goes through MDEx
(`unsafe: false`), `HtmlSanitizer` and escaped substitution, so that person cannot produce
a `<style>` at all. A 24 MB token-dense body costs seconds in the LiveView process, but
only a developer can put 24 MB there; the cost is linear and a realistic mail is
milliseconds. A cap that skips stamping would instead silently unstyle a large but
legitimate newsletter preview under a nonce policy — the existing tests deliberately
stamp 6–8 MB inputs, which is the current contract. No change.

## Left

Finding 4 stands as recorded above. Nothing else found in the tokenizer, the call sites or
the LiveView tests.
