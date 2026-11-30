# PR #1075 — recheck after the merge (`a6fc32717`)

Rechecked `pkStyleNonce`, the `WaveformPlayer` hook, and the vendored
WaveSurfer option. `test/js/waveform_nonce.test.cjs` passes (4 tests). The
`viewer_libraries_test.exs` assertion that the vendored file contains
`options.cspNonce` passed with the library suite. No browser.

## Confirmed

`PhoenixKitInternals.styleNonce` is `pkStyleNonce`: a nonced `<style>` already
on the page, otherwise the nonce of the script that loaded `phoenix_kit.js`.
The hook reads it when it creates WaveSurfer. The options gain `cspNonce` only
when that value is non-empty, so a page without a policy is unchanged. The
admin file guards a missing getter (`PK.styleNonce ? … : ""`). This is the only
`WaveSurfer.create` in the two bundles. The guide's calendar sentence matches
the resolution recorded for this merge ("only in browsers without constructed
stylesheets").

## Left

The nitpick stands. `viewer_libraries_test.exs` pins `options.cspNonce` as a
substring. The file's checksum already pins the bytes; the substring only
catches an upgrade that drops the option name.
