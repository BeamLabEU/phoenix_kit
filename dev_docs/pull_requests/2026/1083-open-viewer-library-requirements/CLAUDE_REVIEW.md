# PR #1083 — Update the fresco, etcher and tessera requirements: open to the end of 0.x

**Author:** alexdont · **State:** open · **Reviewed:** 2026-12-02 at `056b2a736` (base `3bd66f8b1`)

**Verdict:** the change is correct and can merge as it is. Like #1077 for Leaf, it reverses the
"closed ceilings" rule on purpose; that policy is the maintainer's call: finding 1.

Run in a scratch worktree with #1081, #1082 and #1083 merged onto main `8ab6d745c` (own copy of
`deps`): `mix deps.get` fetched etcher 0.29.4 and tessera 0.3.13 and left `mix.lock` unchanged,
`mix deps.get --check-locked` passed, `mix compile --warnings-as-errors` (test env) passed,
`node --test test/js/*.cjs` 1117 passed, and
`mix test test/phoenix_kit/install test/phoenix_kit_web/components/media_canvas_viewer_csp_test.exs`
(with #1082's test file) 675 tests, 0 failures. `mix precommit` and the full suite were not run here.

## Checked, fine

- **The requirements parse as meant.** `>= 0.17.1 and < 1.0.0` and its two siblings are the same
  spelling as Leaf's tail; Hex resolves without pre-releases, so a `1.0.0-rc` is not picked up.
- **The locked etcher and tessera are the ones described.** In `mix.lock` both now end their own
  fresco requirement with `>= 0.17.0 and < 1.0.0`; nothing else in the lock moves.
- **Nothing in core names a version to load.** The only other mention of a floor was the
  comment in `assets_controller.ex`, updated here. `Etcher.offline_worker/0`, the function
  that comment is about, was already under the old floor, and raising it to 0.29.4 keeps the direct call safe.
- **No package under `/workspace` pins any of the three itself**, so nothing outside core holds
  a new Fresco minor back once this is in.

## Findings

### 1. IMPROVEMENT - MEDIUM — the ceiling is now a promise, with no test behind it

The removed comment said why the ceilings were closed: `phoenix_kit.js` is written against the
exact browser API of each library, and a host could float past what it was tested with. The new
comment replaces that with the libraries' promise to stay additive through 0.x. Core's use of
the three is far larger than its use of Leaf (the viewer handles, Etcher's tools, offline
start, the tile overlay), so a non-additive 0.x release would now reach every host through
`mix deps.update` with no core release to stop it. The three are maintained in-house, which is
what makes the promise credible; nothing enforces it. Recorded, not changed: the decision was
already made for Leaf in #1077 and this PR applies it consistently.

### 2. NITPICK — the note above `{:tessera, …}` still reads "0.3.12 is the first tessera that admits fresco 0.17"

True, and the reason for 0.3.13 is given at the top of the block and at the etcher line, but
the line a reader lands on when asking "why this floor" does not mention 0.3.13. One sentence
there would do.
