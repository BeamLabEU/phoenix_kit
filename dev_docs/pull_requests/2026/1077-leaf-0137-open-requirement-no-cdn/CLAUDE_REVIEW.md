# PR #1077 — Update leaf to 0.13.7, open its requirement to 0.x, remove the CDN fallback

**Author:** alexdont · **State:** merged 2026-11-30 (`09ed58fa8`) · **Reviewed:** 2026-11-30 at `b09f9d3e8` (base `84ccf905e`)

**Verdict:** the code is sound and can merge as it is. Commit 2 (the open requirement) reverses
an earlier decision and is the maintainer's call: finding 1.

Run on the branch (scratch worktree, deps of the main tree, leaf 0.13.7):
`node --test test/js/*.test.cjs`, 1059 passed, 0 failed;
`mix test test/phoenix_kit/install/viewer_libraries_test.exs test/phoenix_kit_web/vendored_cdn_pins_test.exs`,
37 tests, 0 failures. `mix precommit` and the full suite were not run here.

## Checked, fine

- **The requirement parses as meant.** `and` binds tighter than `or`:
  `… or ~> 0.12.0 or >= 0.13.7 and < 1.0.0` admits 0.12.x, 0.13.7, 0.14.0, 0.99.0 and refuses
  0.13.5 and 1.0.0. Hex resolves without pre-releases, so `1.0.0-rc.1` is refused there
  (`Version.match?/2` with its default `allow_pre: true` accepts it; Hex does not use that).
- **0.13.6 is not on Hex** (releases: 0.13.7, 0.13.5, 0.13.4 …), as the comment says.
- **`mix.lock` moves only leaf.** The lock in the maintainer's working tree already equals this
  branch's.
- **The loader has one URL.** `pkLibUrls/1` returns only `local`, `loadLibrary` no longer reads
  `opts.fallback`, and a facts file from an older compile that still carries `cdn` is not
  followed (tested). The nonce on the injected script tag is kept.
- **Etcher.** `sortableUrl` and `loadSortableFromCdn = false` are still set before Etcher loads;
  only the branch that pre-loaded SortableJS for opted-in hosts is gone.
- **Nobody here uses the setting.** No host under `/workspace` sets `library_cdn_fallback`, and
  no module package passes `fallback:` to the loader. A host that does set it is told at each
  compile that it does nothing.
- **What core uses of Leaf is small**, as the PR says: `window.LeafHooks.Leaf` in
  `phoenix_kit.js`; no call into Leaf's Elixir API from `lib/`.

## Findings

1. **IMPROVEMENT - MEDIUM (a decision, not a defect) — the open ceiling.** Core closed the
   ceilings of all four sibling libraries on purpose (2.22.24), and the comment this PR deletes
   said why: the browser half is the host's own copy of the package, so "an open ceiling lets a
   host float past the API phoenix_kit.js was written against". The PR replaces that guard with a
   promise from Leaf (every 0.x release additive, a break goes out as 1.0.0). What changes in
   practice:
   - a new Leaf minor reaches every host, and every module that renders the composer through
     core's dep, on `mix deps.update` with no core release and no run of core's tests against it;
   - nothing in core holds the promise. The JS and Elixir suites run against the locked Leaf only.
   The trade is reasonable while the same person maintains Leaf and the surface core uses stays
   this small, and Fresco, Etcher and Tessera keep their closed requirements. It should be
   accepted knowingly, not as part of a version bump. If accepted, the memory of the old rule
   ("a ceiling per minor") no longer applies to Leaf.
2. **IMPROVEMENT - MEDIUM — owed at release, not in this PR.** The CHANGELOG entry has to say:
   the Leaf floor inside 0.13 moved from 0.13.5 to 0.13.7, so a host locked on 0.13.5 is moved up
   by a core update; `library_cdn_fallback` is removed and ignored (a host that relied on the
   fallback now gets the load-failure notice instead of a second attempt).
3. **NITPICK — `priv/static/assets/phoenix_kit_sortable.js`, the failed-load path.** The callback
   is pushed onto `sortableCallbacks` before the load, and neither failure branch clears it. On
   main a failure was final (`sortableLoading` stayed true). Now a later mount can retry, and a
   retry that succeeds runs every queued callback, those of hooks destroyed in between included.
   Harmless on a detached element; clear the queue in the failure branches to keep it tidy.
4. **NITPICK — the legacy file reaches a host only by hand.** Nine hosts under `/workspace` carry
   their own copy in `assets/js/vendor/phoenix_kit_sortable.js`, and nothing in `lib/` copies it.
   Those copies keep loading SortableJS from jsDelivr until someone replaces them, so "core names
   no third-party script origin" holds for the package, not yet for those hosts. The new copy
   also needs `phoenix_kit.js` and the install facts on the page, which the old one did not. Worth
   one line in the release notes.

## Merge order

Conflicts in `guides/content-security-policy.md` with the other open CSP PRs (#1073 edits the
same list). Text-only.

## After the merge

Merged locally (`git merge --no-ff`) because of the conflict named above, then pushed.
Resolution in `guides/content-security-policy.md`, "What a nonce does not cover": the bullet
"The public API guide" is kept as main has it (from #1073, without the HTML sitemap), and the
bullet "Libraries fetched from a CDN" is removed, as this PR intends. Nothing else was edited.
On merged main: JS suite 1063 passed; `viewer_libraries_test.exs`, `vendored_cdn_pins_test.exs`
and `csp_inline_tags_test.exs`, 45 tests, 0 failures. Findings 1–4 are open; merging accepted
the open ceiling of finding 1.

## Other agents' fixes, re-checked 2026-12-01

Read at `4ef2bc20f`; holds.

- **Finding 3 is fixed, and it was worse than I rated it** (`3b5a82d3c`, `4ef2bc20f`): a retry
  that succeeded called `initSortable` on hooks already destroyed, and one throwing init stopped
  the rest. The queue is now a set of hooks; a destroyed hook leaves it, each init is wrapped,
  and grids left waiting by a failed load are initialised by the next mount that finds
  `window.Sortable`. `test/js/sortable_grid.test.cjs` covers it (4 tests).
- With no loader on the page the queue is dropped, mounted grids included. That page has no
  `phoenix_kit.js`, so nothing would ever have loaded for them; a test pins it.
- The Fresco/Etcher/Tessera comment in `mix.exs` no longer says their ceilings follow Leaf's.
- Findings 1, 2 and 4 are unchanged: still owed at release.

JS suite: 1067 passed, 0 failed.
