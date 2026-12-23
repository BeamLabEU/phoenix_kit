# PR #1099 — Media browser: stop counting orphaned files on every load

**Author:** mdon · **State:** merged at `e4409d8c6` · **Reviewed:** 2026-12-22 by Mistral Vibe
(at HEAD)

**Verdict:** clean. No new findings.

## What was verified

- Full read of `media_browser.ex`: no `orphaned_count` assign exists anywhere;
  `init_socket/1` and `apply_nav_listing/2` no longer count orphans, and no template
  reads a removed assign (a stale reader would crash renders).
- The count is still computed only where it is actually read:
  `load_orphaned_files/4` (for the orphan view's pagination total, which the "Move all
  orphaned to trash" confirm reads via `@total_count`) and
  `mix phoenix_kit.cleanup_orphaned_files`.

## Stale review-doc note (not a code problem)

The earlier review doc says the "Delete all orphaned" action still calls
`Storage.count_orphaned_files/2`; the current handler counts via
`Storage.find_orphaned_files/1` + `length/1` instead — changed by a later PR.
`count_orphaned_files` keeps its other callers, so nothing is broken.
