# PR #1075 — recheck after the merge (`a6fc32717`)

Rechecked `pkStyleNonce`/`pkAdoptStyle` in `phoenix_kit.js`, the `WaveformPlayer` hook in
`phoenix_kit_admin.js`, the vendored WaveSurfer option and the guide sentence against merged
main. `node --test test/js/*.test.cjs`: 1066 passed, 0 failed (includes
`waveform_nonce.test.cjs`, 4 tests, and the admin-split inventory). The
`viewer_libraries_test.exs` assertion passes (in the 151-test CSP/sitemap run).

## Confirmed

- One lookup: `PhoenixKitInternals.styleNonce` is `pkStyleNonce` — a nonced `<style>`
  already on the page wins (so a per-kind nonce map is honoured), the loading script's
  nonce is only the fallback. The hook reads it when it creates WaveSurfer, not at load.
- The option exists in the vendored `wavesurfer.esm.js` (7.12.12, checksum-pinned): it
  reads `options.cspNonce`, strips `"` and writes `<style nonce="…">` into the shadow
  root. The value is the page's nonce, never page content.
- `options.cspNonce` is set only when the nonce is non-empty — a page without a policy gets
  exactly the options it got before. The admin file guards an older public bundle
  (`PK.styleNonce ? … : ""`). This is the only `WaveSurfer.create` in the two bundles, and
  nothing was added to `window.PhoenixKitHooks` / `ADMIN_HOOKS`.
- The guide's calendar sentence matches the merge resolution ("only in browsers without
  constructed stylesheets").

## Left

The nitpick stands: `viewer_libraries_test.exs` pins the option by the substring
`options.cspNonce`. The vendored file's checksum already pins its bytes, so the substring
only catches an upgrade that drops the option name — enough, as recorded. No code change;
no new finding in the hook's failure path (the native-controls fallback still works
without the library).
