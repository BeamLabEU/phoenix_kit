# PR #1077 — recheck after the merge (`09ed58fa8`, plus `3b5a82d3c`)

Rechecked the Leaf requirement in `mix.exs`, `pkLibUrls/1`/`loadLibrary`/`loadVendored` in
`phoenix_kit.js`, `ViewerLibraries` (facts, vendoring, retired-setting notice), the Etcher
sortable settings, `phoenix_kit_sortable.js` and the guide against merged main.
`viewer_libraries_test.exs` + `vendored_cdn_pins_test.exs` pass (in the 151-test run);
`node --test test/js/*.test.cjs`: 1066 passed, 0 failed (includes
`library_loader.test.cjs`, `sortable_grid.test.cjs` and the admin-split inventory).

## Confirmed

- The requirement parses as meant (`and` binds tighter than `or`): admits 0.12.x and
  `>= 0.13.7 and < 1.0.0`, refuses 0.13.5 and 1.0.0. The comment now says the ceiling is
  open on purpose and why, and the Fresco/Etcher/Tessera comment (fixed in `3b5a82d3c`)
  no longer claims their ceilings exist "for the same reason :leaf's do".
- `pkLibUrls/1` returns only `{local: …}`; `loadLibrary` never reads a fallback; a facts
  file from an older compile that still carries `cdn` is not followed (tested). The
  injected script tag keeps the loading script's nonce. A host still setting
  `library_cdn_fallback` is told once per compile that the setting does nothing.
- Etcher still gets `sortableUrl` from the facts and `loadSortableFromCdn = false` before
  it loads. Neither bundle nor `phoenix_kit_sortable.js` names a CDN origin (the pin test
  asserts it).
- Grok's sortable-retry fix is correct in `phoenix_kit_sortable.js`: a destroyed or
  detached hook bails via `_pkSortableGone`/`isConnected`; the success path clears the
  queue and the flag before running callbacks; one throwing init no longer strands the
  others or the flag; a page without `PhoenixKitLibraries` drops the queue instead of
  replaying it. The failure branch keeping the queue is right — those hooks check
  themselves on the retry.
- The guide merge resolution is coherent: no CDN bullet, the public-API-guide bullet
  intact, the draggable-list guide no longer says SortableJS comes from a CDN.

## Left (release notes, not code)

- The open 0.x ceiling is the maintainer's accepted decision (finding 1); nothing in core
  enforces Leaf's "every 0.x additive" promise — the suites run against the locked Leaf
  only. Recorded, not judged.
- Owed at release: the Leaf floor inside 0.13 moved 0.13.5 → 0.13.7 (a host locked on
  0.13.5 is moved up by a core update); `library_cdn_fallback` is ignored (a host that
  relied on it now gets the load-failure notice); host copies of
  `assets/js/vendor/phoenix_kit_sortable.js` (nine under `/workspace`) still load
  SortableJS from jsDelivr until someone replaces them — nothing in `lib/` copies that
  file, and the new copy also needs `phoenix_kit.js` and the install facts on the page.
