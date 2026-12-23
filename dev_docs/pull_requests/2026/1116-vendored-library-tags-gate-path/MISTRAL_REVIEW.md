# PR #1116 — Warn about stale vendored library tags; fix the access gate leaking publishing's internal path

**Author:** mdon · **State:** merged at `be5d83a6f` · **Reviewed:** 2026-12-22 by Mistral Vibe
(at HEAD, immediately after the merge)

**Verdict:** the gate fix is correct for every **rewritten** request — the internal plug
restores `request_path`/`path_info` first, before `:browser`, so the website-access gate's
`/access?to=` and the redirect-to-production `Location` now carry the real path; the
return leg still passes `Routes.local_path?/1`, no authorization check was removed or
weakened (the gate still runs for unauthorized users), and the locale plug is not
regressed (its redirects are built positionally from the now-original `path_info`). The
detection tests are real and can fail. What the PR does **not** do is compare versions:
the "stale tag" detection is purely positional, and all of it is read-only, so a stale
tag cannot cause wrong bytes to be served through this PR. Four findings fixed, two
recorded.

## Findings

### 1. BUG - MEDIUM — the doctor printed a clean bill for a check that never ran (fixed)
- **Where:** `lib/mix/tasks/phoenix_kit.doctor.ex` (`legacy_library_tags_verdict/2`)
- **Problem:** every `nil` from `ViewerLibraries.legacy_library_tags_notice/2` mapped to
  `{:pass, "no root layout loads a vendored library with a tag of its own"}` — but `nil`
  covers four situations: no app, **no layout found at either installer path**, a read
  error, and genuinely no tags. Only the last justifies that sentence. A host whose root
  layout lives anywhere else (umbrella, custom path) got an affirmative clean bill while
  the stale tag kept pinning the old library in every browser — the exact "clean vs
  never-looked must not print the same text" defect this file's own comments say was
  fixed repeatedly in the other checks. The sibling `facts_tag_verdict/2` already had
  honest branches; this one did not. The test pinned only `{:pass, _}`, message unpinned.
- **Fix applied:** the verdict now looks the layout up itself, the way
  `facts_tag_verdict/2` does: no app / no layout / unreadable each answer "not checked"
  with the reason; a read layout answers "loads no vendored library…" only when it
  really has no own-tags. The warning text moved into a public
  `ViewerLibraries.legacy_tag_notice/2` so the doctor does not re-read the file.
- **Tests:** the "no layout to read, or no app" test now asserts the "not checked"
  wording, and the clean case asserts "loads no vendored library with a tag of its own".

### 2. IMPROVEMENT — a `data-src` attribute was reported as a tag that loads the library (fixed)
- **Where:** `lib/phoenix_kit/install/viewer_libraries.ex` (`legacy_library_tags/1`)
- **Problem:** the tag regex used `\bsrc`, and a word boundary also sits between the `-`
  and the `src` of `data-src="…/leaf.js"` — lazy-loading markup was reported as a loading
  tag (false positive), teaching operators to ignore the warning.
- **Fix applied:** `[\s]src` — attributes are whitespace-separated, so a real `src` is
  still caught (including the multi-line tag the tests pin) and `data-src` is not.
- **Tests:** new "a data-src attribute is not a tag that loads the library" (alone → no
  match; next to a real `src` → the real one is caught).

### 3. NITPICK — the daisyUI comment sat above the wrong function (fixed)
- **Where:** `lib/mix/tasks/phoenix_kit.update.ex`
- **Problem:** the comment block above `warn_if_legacy_library_tags/0` described the
  daisyUI heads-up and its once-per-{kit, daisyUI} ledger; it belonged to
  `warn_if_daisyui_outdated/0`, which had none, and the described dedup does not exist
  for the legacy-tags warning (it prints every run).
- **Fix applied:** the comment moved to the daisyUI function; the legacy-tags function
  got its own one-line comment saying it prints every run.

### 4. NITPICK — the doctor moduledoc's check 29 predates the sub-checks (recorded)
The moduledoc still describes "Viewer Libraries" as only the compiler + bundle-on-disk
check; the facts-file, admin-bundle, facts-tag and legacy-tag sub-checks are undocumented
there. Recorded for the next doctor touch.

### Recorded, not fixed
- **The `with` chain masks warnings** (`check_viewer_libraries/0`): five sub-checks
  return the first non-pass, and only when the compiler/bundle verdict is already
  `:pass`, so the headline legacy-tag warning is the most-masked and a host without the
  `:phoenix_kit_js_sources` compiler gets no sub-checks at all. Changing the chain's
  shape is a doctor-wide design decision, not this review's to make.
- **Direct requests to the internal prefix still echo it** (`integration.ex`): the
  restore is fail-closed only for requests `maybe_rewrite/2` rewrote; a direct
  `GET /__phoenix_kit_publishing_dispatch/root/...` matches the internal scope's routes
  with no rewrite marker, and a forged `/access?to=` of that prefix passes
  `Routes.local_path?/1` (it is a local path). Low: the prefix is echoed only to someone
  who already knows it and is not a secret (documented, visible in `mix phx.routes`);
  no authorization is bypassed. Hardening (404 internal-prefix requests lacking the
  rewrite marker) belongs with the publishing dispatch's owner.
- **Positional detection has other edges** (recorded): it fires on any own-tag even
  byte-identical to the vendored copy (defensible per the moduledoc's "pins the version
  for good", but the PR title says "stale"); a hand-kept versioned filename
  (`leaf-0.17.0.js`) is missed; any path containing `/vendor/lib/` is excluded; only the
  first of the two layout paths is read by `find_root_layout/2` (the doctor's verdict
  now reads the first *existing* one, as `facts_tag_verdict/2` does).
