# PR #1112 — Update leaf to 0.17.0

**Author:** alexdont · **State:** merged at `107648291` · **Reviewed:** 2026-12-22 by Mistral Vibe

**Verdict:** clean bump. `mix.lock` locks leaf 0.17.0, `deps/leaf/mix.exs` is 0.17.0,
`Install.ViewerLibraries` vendors leaf as `source: {:leaf, "static/assets/leaf.js"}` with
`version: :app_vsn` (no pin, no checksum to go stale), `mix phoenix_kit.doctor` has no leaf
check among its checks, and no leaf version pin lives in the guides or the CHANGELOG. One
stale comment fixed.

## Findings

### 1. NITPICK — the comment above the requirement still explained `~> 0.15` (fixed)
- **Where:** `mix.exs`, the comment block above `{:leaf, "~> 0.17"}`
- **Problem:** the comment is the rulebook the next person uses to decide whether a Leaf
  release needs review, and it still read "`~> 0.15` is `>= 0.15.0 and < 1.0.0`", gave the
  "`~> 0.15.1` would stop at 0.16.0" example and the `">= 0.15.N and < 1.0.0"` patch-floor
  form — all describing the old floor.
- **Fix applied:** the same block now reads `~> 0.17` / `>= 0.17.0 and < 1.0.0` /
  "`~> 0.17.1` would stop at 0.18.0" / `">= 0.17.N and < 1.0.0"`. The earlier
  "0.x releases rename or remove nothing core uses" wording (from #1107) is untouched.
