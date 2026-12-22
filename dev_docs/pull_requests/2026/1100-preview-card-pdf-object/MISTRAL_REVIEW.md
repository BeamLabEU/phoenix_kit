# PR #1100 — Preview card: show a PDF in an `<object>`, as the media viewer does

**Author:** mdon · **State:** merged at `74b54f76f` · **Reviewed:** 2026-12-22 by Mistral Vibe
(at HEAD)

**Verdict:** the PR itself is correct — the `<object>` shape is pinned (type/data/no
src/no iframe/no onclick), the fallback tile inside the object plus the separate
`sm:hidden` tile is right, no inline handlers, and the CSP guide now carries the
`object-src` row the earlier review asked for. The defect this round found predates the
PR (the `<iframe>` used the same call) and the PR kept it: the card mints file URLs no
caller can correct.

## Findings

### 1. BUG - MEDIUM — file URLs were minted with no `private:` flag and no way for a caller to pass a correct one (fixed as a contract)
- **Where:** `lib/phoenix_kit_web/components/core/preview_card.ex` (the `<object>`
  `data`, the file-list Open link, `file_slide_tile`'s Open link)
- **Problem:** every file URL was `URLSigner.signed_url(file.uuid, "original")` — the
  **permanent** token. A file of a private library (a user library, a hidden system
  one) refuses the permanent token at the file route, so for those files the card's
  whole media area died: the `<object>` fell back to its tile, and every Open link
  answered 401. Unlike images — whose entries already accept a pre-minted `:src` /
  `:thumb_src` (`image_url/2`) — a file entry was only `%{uuid, name, size, pdf?}`, so a
  host had **no way** to pass a correctly minted URL. The unversioned fallback also lets
  an edited/redacted PDF sit in a browser cache ~a day (`FileController.cache_mode/3`,
  `:day`). The component's own moduledoc says it is "potentially shown to a CLIENT".
  There are no in-repo callers (the card is for host modules), so nothing else changed.
- **Fix applied:** new public `file_url/1`, the same contract images have: a pre-minted
  `:url` wins, else the permanent signed URL of the `"original"`. All three render sites
  use it, and the `:files` attr doc + `file_url/1` doc say when the fallback is wrong
  and what to pass instead (`Storage.authorized_url(scope, file, "original")` checks
  access and answers a time-window token; `version: instance` for the cache).
- **Tests:** `preview_card_test.exs` ("file_url/1 picks a pre-minted :url, else signs the
  original"; "a file entry's :url is what the slide and the Open links render", which
  also refutes the fallback `/file/<uuid>/original/` shape so the assertion cannot pass
  vacuously).

### Recorded, not fixed
- A caller that passes only a uuid still gets the permanent token — correct for public
  files, wrong for private ones. The contract now makes the right thing possible; moving
  every host module's call site to `Storage.authorized_url/4` is each module's own
  change, not core's.
