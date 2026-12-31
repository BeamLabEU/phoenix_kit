# PR #1169: Add the picture hosts of OAuth sign-in to the CSP guide, and a nonce check for tests

- **Author:** Tim (timujinne)
- **Reviewer:** Mistral Vibe (re-review of the merged work)
- **Reviewed:** 2026-12-31, merge 60075bb39
- **Verdict:** the helper's core claims verified; three false-pass gaps in the security check fixed (each confirmed empirically against the real code first), plus the guide's host list completed.

## Checked

- Directive lookup order (`-src-elem` → the kind's own → `default-src`, both kinds), `'unsafe-inline'` ignored beside nonce/hash, no-policy and several-policies raise, data-block exclusion, comment consumption, whole-name attribute reading, first-attribute-wins — verified by reading and by running the committed tests.
- The helper does not trip `csp_inline_tags_test.exs`' static scans (its literal tag text sits in doc heredocs), and shipping it in `lib/` follows the `PhoenixKit.Test.Fixtures` / `TestSupport` precedent.
- Empirical probes (`mix run`) confirmed each false pass below against the real code before fixing, and each new test was proven to fail on the pre-fix helper (4 failures on the old csp.ex).

## Findings

### IMPROVEMENT - MEDIUM: script `type` matching was stricter than browsers — false pass (fixed in 302aa422d)
`inline?/:script` compared the whole lowercased `type` attribute against a short list. Browsers match the MIME *essence* (parameters ignored) and accept more legacy JS types, so `<script type="text/javascript; charset=utf-8">` or `type="text/x-javascript"` without a nonce is blocked by a browser but was treated as a data block and never checked (probed: `inline_tags` answered `[]`). Fixed: essence comparison (split at `;`) against the HTML standard's full JavaScript MIME list; data blocks with parameters stay excluded. Tests pin both directions.

### IMPROVEMENT - MEDIUM: `'strict-dynamic'` not honored — false pass (fixed in 302aa422d)
`script-src 'strict-dynamic' 'unsafe-inline' https:` (no nonce) was treated as allow-all; CSP3 browsers ignore `'unsafe-inline'` beside `'strict-dynamic'` and refuse the nonce-less inline script (probed: the helper passed it). Fixed in `all_inline_allowed?/2`, for `:script` only — `style-src` takes no `'strict-dynamic'`, and a test pins that, plus nonce-still-works beside it.

### IMPROVEMENT - MEDIUM: a large page passed unread, silently (fixed in 302aa422d)
The lazy `.*?` body scan exceeds the regex engine's match limit on one big element — measured here: 4.5 MB still scans, 5 MB does not — and `Regex.scan` answers an empty list instead of raising (the `match_limit:` keyword is silently ignored; Erlang wants tuple options). Worst case probed: an 11 MB `application/ld+json` data block made the scan give up and hide a real script after it — everything passed unchecked. The other review judged this a NITPICK ("no real page is near that size"); for a security check a silent green is the worst failure mode. Fixed with a proactive guard: pages over 2 MB raise a clear error (well under the measured boundary, which moves with the engine build; the limit is per match, so many medium elements are fine), with the moduledoc telling the operator to check in pieces or in a browser.

### NITPICK: the guide's picture-host list was incomplete vs the provider registry (fixed in 302aa422d)
The guide named Google/GitHub/Facebook only; the registry supports twitter and microsoft too, and `maybe_save_oauth_avatar` stores `auth.info.image` for any provider. Added Twitter `https://pbs.twimg.com` and Microsoft `https://graph.microsoft.com` (Apple hands over no picture) to guides/content-security-policy.md.

### NITPICKs fixed cheaply (in 302aa422d)
- `List.last(values)` in the attribute parser now carries a comment explaining why it is safe (mutually exclusive alternatives + PCRE omitting trailing non-participating groups), so a future edit adding a capture group cannot silently break nonce parsing.
- Missing branch pins added: `style-src-elem` lookup, duplicate-attribute first-wins, type-with-parameters checked, strict-dynamic (script raises / style unaffected / nonce still works), large page raises while an under-threshold page scans.

### Deferred (recorded)
- Naive policy splitting: a `report-uri` URL containing a comma reads as several policies and raises — a false alarm, not a missed check; now documented in the moduledoc rather than parsed properly.
- Several nonces in one directive: the helper accepts the first only while browsers accept any — a false *refusal* on rotation pages (safe direction); already documented in `nonce/2`'s doc.
- `PhoenixKit.TestSupport` is HexDocs-hidden while `PhoenixKit.Test.*` is doc-visible — pre-existing inconsistency, not introduced here.

## Runs

- `mix precommit`: passed (compile warnings-as-errors, `deps.unlock --check-unused`, `test.compile`, format, credo --strict, dialyzer, 1791 JavaScript tests).
- Full `mix test` on a fresh scratch database (the shared `phoenix_kit_test` holds leftovers from earlier runs and fails ~1900 clean-DB assertions): 20,776 tests, 3 failures — all three terminal-detection tests in test/mix/tasks/ that pass when stdin is a real non-terminal (14/14 verified with stdin from /dev/null); at the default max-cases 32 this shared Postgres flakes ~1900 tests, 1887 of which pass on re-run, so the suite was run bounded (PGPOOL=20 --max-cases 8) on a fresh database per the AGENTS.md shared-server note.
