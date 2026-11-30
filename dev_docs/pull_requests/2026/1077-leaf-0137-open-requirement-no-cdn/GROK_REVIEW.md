# PR #1077 — recheck after the merge (`09ed58fa8`)

Rechecked the Leaf requirement, `pkLibUrls/1`, the Etcher sortable settings, and
`phoenix_kit_sortable.js`. `viewer_libraries_test.exs` and
`vendored_cdn_pins_test.exs` pass. `test/js/sortable_grid.test.cjs` covers the
fix below. No browser.

## Confirmed

`and` binds tighter than `or`, so the requirement admits 0.12.x and everything
from 0.13.7 up to but not including 1.0.0, and refuses 0.13.5. `pkLibUrls/1`
returns only `local`. `loadLibrary` no longer reads a fallback. Etcher still
gets `sortableUrl` from the facts and `loadSortableFromCdn = false` before it
loads. The guide no longer has a "Libraries fetched from a CDN" bullet; the
public-API-guide bullet is unchanged. `phoenix_kit.js` and the legacy sortable
file name no `cdn.jsdelivr.net` (the pin test asserts both).

Merging accepted the open Leaf ceiling. The comment above Fresco, Etcher and
Tessera still said their ceilings exist "for the same reason :leaf's do", which
is no longer true. It now says Leaf's ceiling is open on purpose and these
three stay closed.

## BUG - LOW — a retried Sortable load ran destroyed hooks

`phoenix_kit_sortable.js` used to leave `sortableLoading` true after a script
error, so a failure was final. The merge clears that flag, and a later mount
starts another load. The callbacks queued for the failed load stayed. On
success every one of them ran, including a hook destroyed in between.
`initSortable` then called `Sortable.create` on an element that had left the
document. One callback throwing also skipped the rest and left
`sortableLoading` true, so nothing drained the queue again.

The hook now sets `_pkSortableGone` in `destroyed` and skips init when that is
set or `el.isConnected === false`. The success path clears the queue and the
flag before running callbacks, and a throw in one init does not stop the
others. If `PhoenixKitLibraries` is missing the queue is dropped, because
nothing on that page can load the file; the next mount tries on its own.

## Left

- Finding 1 stands. The open 0.x ceiling is the maintainer's choice and the
  merge accepted it. Fresco, Etcher and Tessera keep closed ceilings.
- Findings 2 and 4 belong in the release notes: the Leaf floor inside 0.13
  moved from 0.13.5 to 0.13.7, `library_cdn_fallback` is ignored, and host
  copies of `assets/js/vendor/phoenix_kit_sortable.js` still load SortableJS
  from jsDelivr until someone replaces them. Nothing in `lib/` copies that file.
