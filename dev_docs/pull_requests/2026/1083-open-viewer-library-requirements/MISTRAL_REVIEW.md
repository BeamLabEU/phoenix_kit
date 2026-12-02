# PR #1083 — Update the fresco, etcher and tessera requirements: open to the end of 0.x

**Author:** alexdont · **State:** merged at `d53c80855` · **Reviewed:** 2026-12-02 by Mistral Vibe

**Verdict:** correct and consistent. The requirements parse as meant
(`>= 0.17.1 and < 1.0.0` etc. — same spelling as Leaf's tail; Hex resolves without
pre-releases, so a `1.0.0-rc` is not picked up). The lock moved exactly as
described: etcher 0.29.4 and tessera 0.3.13, both ending their own fresco
requirement with `>= 0.17.0 and < 1.0.0`; fresco itself stays at 0.17.1. One
comment gap fixed here (finding 1). Verified: `Etcher.offline_worker/0` exists in
the locked etcher 0.29.4 (`deps/etcher/lib/etcher.ex:118`), so the direct call in
`assets_controller.ex` is safe at the new floor; no other place in `lib/`,
`config/`, `guides/` or `test/` pins any of the three versions.

## Checked, fine

- **The floor claim is true in the lock.** etcher 0.29.4 and tessera 0.3.13 are
  the first whose own fresco requirement is open the same way, so a new Fresco
  minor now resolves through `mix deps.update fresco` with no core release and
  no unresolvable pair.
- **Nothing in core names a version to load.** The browser files are copied from
  the consumer's installed dep at install time (`ViewerLibraries.vendor!/1`,
  versioned by the consumer's app version), and the checksum test covers only the
  core-committed npm libraries, so no vendored file needed to move with the lock.
- **The one other floor mention** was the comment in `assets_controller.ex`, and
  this PR updated it to 0.29.4.
- **The removed "closed ceilings" rationale** is replaced by the libraries'
  additivity promise through 0.x, with 1.0.0 as the breaking-change line the
  requirements exclude — the same policy #1077 already set for Leaf.

## Findings

### 1. NITPICK (fixed) — the tessera floor comment still named 0.3.12 as the reason

The paragraph above `{:tessera, ...}` explained why 0.3.12 admits fresco 0.17 but
never said why the floor is 0.3.13. It now says so in its first sentence (0.3.13 is
the first tessera whose own fresco requirement is open to the end of 0.x), keeping
the 0.3.12 history after it.

### 2. IMPROVEMENT - MEDIUM (recorded, not changed) — the open ceiling is a promise with no test behind it

`phoenix_kit.js` and core's markup are written against the exact browser API of
each library, and a non-additive 0.x release would now reach every host through
`mix deps.update` with no core release to stop it. The three libraries are
maintained in-house, which is what makes the promise credible; nothing enforces
it. Consistent with the decision #1077 already made for Leaf — recorded, not
changed.

### 3. NITPICK (pre-existing, not from this PR) — the etcher floor history sits above `{:tessera, ...}`

The comment block directly above the tessera entry narrates the etcher floors
(0.23–0.28) while the tessera entry's own justification is its first paragraph, and
the etcher entry below carries 0.29+. That layout predates this PR (present at
`cb7a7b9cb`); reordering comment blocks is a larger cosmetic change than a review
fix, so it is left alone — flagged here so the next editor of the block knows it is
deliberate-looking but not intentional.
