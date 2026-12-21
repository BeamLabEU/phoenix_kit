# PR #1112 — Update leaf to 0.17.0

**Author:** alexdont · **State:** open (head `f96330813`) · **Reviewed:** 2026-12-21 against main `632dcb0b1`

**Verdict:** safe to merge. One nitpick, in a comment.

## Checked, fine

- **Only `mix.exs` changes once merged.** Main's `632dcb0b1` ("Lib upgrades") already locks leaf 0.17.0
  with the same checksum, so what is left of the PR is the floor, `~> 0.15` to `~> 0.17`. It merges
  without a conflict.
- **The higher floor follows the rule in the requirement's comment** ("when a fix must reach every
  host"). 0.17 fixes two hybrid-mode bugs that wrote stray or split `**` markers into saved text
  (Ctrl+B / Ctrl+I to stop a format, Enter at the end of a bold run). The PR gives the AI helper as
  its reason; the fixes are the better one.
- **No sibling package blocks it.** Every direct leaf requirement in the workspace's `phoenix_kit_*`
  packages is `~> 0.15` (two segments, open to 1.0).
- **What core relies on is unchanged:** `window.LeafHooks.Leaf` and the copied `leaf.js`. By its
  changelog 0.17 changes nothing in an editor until `ai_actions` is set.

## Findings

### 1. NITPICK — the comment above the requirement still explains `~> 0.15`

"`~> 0.15` is `>= 0.15.0 and < 1.0.0`" and the `~> 0.15.1` example describe the old line. Not fixed
here, because the PR is open; it should change with the requirement.

## Verification

Tested together with #1113 and #1114, merged onto main in a scratch worktree: `mix compile
--warnings-as-errors` clean; 1,630 tests and 1 doctest that touch modals, Leaf, the viewer libraries
or CSP, 0 failures; JS suite 1,714 pass. Dialyzer and the full suite were not run.
