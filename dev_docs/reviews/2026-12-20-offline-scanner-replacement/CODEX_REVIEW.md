# Offline Media deployment check — Codex review of `d2b1b31c7`

**Keep the browser-based approach, but address the stale saves before 3.14.0.**
The commit removes the worker's HTML scanner and fixes the three outstanding
false reload prompts. I also found four cases where the new check replaces
a working offline page with one whose script is missing. The 3.13.0 worker
refused those four saves.

## BUG - MEDIUM — The template can hide a live script after noscript

Save a page containing this markup, deploy `/build-2.js` in place of
`/build-1.js`, then save again from the original tab.

```html
<noscript><p>Enable JavaScript</noscript>
<script src="/build-1.js"></script>
```

With scripting enabled, Chromium reads the paragraph as text and runs
the script. In the [inert template](../../../priv/static/assets/phoenix_kit.js#L12617),
the paragraph stays open and the script becomes a descendant of
`noscript`. [The filter](../../../priv/static/assets/phoenix_kit.js#L12547)
drops it. The worker sees no missing URL and reports three entries kept,
zero failures. A new online tab runs build 2. The offline copy names
build 2 but runs neither build. Explicitly closing the paragraph restores
the expected reload refusal and build 1 still runs offline.

I reproduced the same loss with a comment spanning the closing tag
(`comment` in the check). The [host guide](../../../guides/offline-media.md#deployments)
acknowledges a parsing difference, but its assurance about versioned URLs
is incorrect. Both examples changed the URL.

A separate case, `svg`, places a script under an SVG element named
`noscript`. Chromium runs it. The filter ignores the namespace of the
ancestor. Limit the exclusion to HTML noscript elements wherever it is
used for files, bases and inline facts.

## BUG - MEDIUM — Moving a base can hide a changed request

On `/kit/movedBase`, move `<base href="/sub/">` from before a blocking
`<script src="build.js"></script>` to immediately after it. Chromium
requests `/sub/build.js` on the first page and `/kit/build.js` on the
second. The [check](../../../priv/static/assets/phoenix_kit.js#L12620)
uses the final base for both. It accepts the second save and the script
is missing offline. This needs unusual head ordering. A conservative
check could also verify relative references preceding a base against
the document URL.

## BUG - MEDIUM — Stylesheet detection misses rel tokens on both versions

[The selector](../../../priv/static/assets/phoenix_kit.js#L12545) matches
the entire attribute. Chromium applied both `rel="stylesheet "` and
`rel="preload stylesheet"`. Resource Timing supplied the original CSS URL
to the live tab. The fresh HTML check missed the replacement. Both versions
accepted the save, then lost the stylesheet offline. Match the token with
`link[rel~="stylesheet" i][href]`. The plain `rel="stylesheet"` control
worked on both.

## Verification and release recommendation

I ran Chromium 159 on loopback with the generated worker and public bundle.
Each extra case saves build 1, attempts another save after deployment,
checks build 2 in a separate online context, then reloads the original
tab offline and checks the script result or computed CSS property.

| Check | `v3.13.0` | `d2b1b31c7` |
| --- | --- | --- |
| [Original browser cases](browser_check.cjs) | 33/36 | 36/36 |
| [Additional browser cases](CODEX_CHECK.cjs) | 6/8 | 2/8 |

The three improvements are the encoded quote in a script URL, an escaped
inline script and `plaintext`. I also tried the old bundle with the new
worker. It refused after ten seconds. Reloading with the new bundle let
the save succeed and the script ran offline. `mix precommit` passed,
including all 1,708 JavaScript tests. I did not exercise a full host app,
the Elixir suite or other browsers.

In a temporary bundle I tried the namespace check in `pageFiles` and the
stylesheet token selector. The SVG and both CSS cases then passed. The
paragraph, comment and moved base still failed. I left the shipped assets
unchanged.

For deployments, a host-provided build identifier shared by the live page
and the fresh response would let the worker reject mismatches before
parsing. This would protect hosts that supply it even when a fragment
and a navigation produce different trees. Keep the URL checks for hosts
without one. Include real browser checks in release verification because
the simulated tests supply the parsed lists themselves.

Run from the repository root with `playwright-core` on `NODE_PATH` and
`CHROME` pointing to Chromium. The extra check exits nonzero on the
failures described above. Omit the ref to test local changes.

```sh
MIX_ENV=test mix compile
dir=dev_docs/reviews/2026-12-20-offline-scanner-replacement
node "$dir/browser_check.cjs"
node "$dir/CODEX_CHECK.cjs" v3.13.0
node "$dir/CODEX_CHECK.cjs" d2b1b31c7
```
