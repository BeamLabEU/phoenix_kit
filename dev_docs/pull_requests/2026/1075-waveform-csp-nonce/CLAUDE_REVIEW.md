# PR #1075 — Fix WaveSurfer's shadow-root style under a nonce style-src

**Author:** timujinne · **State:** merged 2026-11-30 (`a6fc32717`) · **Reviewed:** 2026-11-30 at `7b9795c61` (base `02d19efc8`)

**Verdict:** ready to merge. No bug found, one nitpick.

Run on the branch: `node --test test/js/*.test.cjs`, 1063 passed, 0 failed. The Elixir assertion
added to `viewer_libraries_test.exs` was checked by hand against the vendored file. No browser run
here (the PR reports one in Chromium).

## Checked, fine

- **One lookup.** `PhoenixKitInternals.styleNonce` is `pkStyleNonce`, the function `adoptStyle`
  already uses: a nonced `<style>` on the page first, the loading script's nonce as the fallback.
  The hook reads it when it creates WaveSurfer, not at load.
- **The option exists in the vendored library.** `wavesurfer.esm.js` (7.12.12) reads
  `this.options.cspNonce`, strips `"` from it and writes `<style nonce="…">` into the shadow root.
  The value is the page's own nonce, never page content.
- **This is the only `WaveSurfer.create` in the two bundles.**
- **No nonce, no key.** A page without a policy gets the options it got before. An older
  `phoenix_kit.js` without the getter is guarded (`PK.styleNonce ? … : ""`), and the fourth JS
  test fails without that guard.
- **`AGENTS.md` rules.** Nothing is added to `window.PhoenixKitHooks`; `ADMIN_HOOKS` and
  `admin_split.test.cjs` are untouched; shared code reaches the admin file through
  `PhoenixKitInternals`.
- **The Cally sentence in the guide is right.** The vendored `cally.js` uses
  `adoptedStyleSheets` and only falls back to `createElement("style")`.

## Findings

1. **NITPICK — `viewer_libraries_test.exs`** pins the option by the substring `options.cspNonce`.
   It guards an upgrade that drops the option, not one that renames how it is applied. Enough for
   a file whose checksum is pinned anyway.

## Merge order

Conflicts with #1073 in `guides/content-security-policy.md` (both edit the "What a nonce does not
cover" list). `phoenix_kit.js` and `viewer_libraries_test.exs` are also touched by #1077, without
conflict.

## After the merge

Merged locally (`git merge --no-ff`) because of the conflict named above, then pushed.
Resolution in `guides/content-security-policy.md`, "What a nonce does not cover": the module
bullet ends "carry no nonce." (main, from #1073: the sitemap is no longer an example) and the
calendar bullet takes this PR's wording ("only in browsers without constructed stylesheets").
Nothing else was edited. On merged main: JS suite 1063 passed; `csp_inline_tags_test.exs`,
`viewer_libraries_test.exs`, `sitemap_stylesheets_test.exs` and `csp_stamp_styles_test.exs`,
74 tests, 0 failures. Finding 1 is open.
