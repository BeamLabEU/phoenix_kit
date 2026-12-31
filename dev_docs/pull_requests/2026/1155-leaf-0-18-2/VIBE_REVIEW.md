# PR #1155: Update leaf to 0.18.3

- **Author:** alexdont
- **Reviewer:** Mistral Vibe (re-review of the merged work)
- **Reviewed:** 2026-12-31, merge c1f7d36fe, tree at bac482e70
- **Verdict:** correct; one comment reworded, one cross-repo risk recorded for the maintainer.

## Checked

- The requirement `{:leaf, ">= 0.18.3 and < 1.0.0"}` (mix.exs) and the lock (0.18.3) are consistent; the range admits every 0.x from the floor and excludes the broken 0.18.1/0.18.2, which the old `~> 0.17` did not.
- The stale comment the first review flagged (still explaining `~> 0.17`) is rewritten and now documents the range form and the 0.18.3 floor.
- Leaf 0.18.3's own changelog confirms the 0.18.1/0.18.2 document-replacement regressions and the revert; the locked dependency set satisfies 0.18.3's requirements.
- No live file in this repo pins an older Leaf, and core renders no `phx-hook="Leaf"` template itself, so the `document_key` contract below does not affect core.

## Findings

### NITPICK: the floor comment read backwards (fixed in 302aa422d)
"a host with an older Leaf locked keeps it through `mix deps.update phoenix_kit` otherwise" read as if the old Leaf survived *because of* the update. Reworded to "otherwise a host with an older Leaf locked keeps it even through `mix deps.update phoenix_kit`".

### IMPROVEMENT - MEDIUM: 0.18.3's new `document_key` contract is unchecked by either review (recorded, not fixable here)
0.18.3 did not merely revert 0.18.1: `content` is the starting document again, and a page that opens another record under the same editor `id` must say so with the new `document_key` attribute — when it changes, `content` replaces the document. A page that reuses one editor id across records without `document_key` shows the previous record's text — the exact bug 0.18.1 was fixing. Core is not affected (no Leaf hook in core templates); the affected pages live in `phoenix_kit_comments` / `phoenix_kit_publishing`, which are not in this repo. **Action for the maintainer:** confirm with the module authors that their editors pass `document_key` (or per-record ids) on 0.18.3.

### Not a finding: no CHANGELOG entry for the floor move
One subreview flagged the missing Unreleased entry. Checked: no PR of this batch adds CHANGELOG entries, and the repo convention writes them against the bumped version at release time (historical floor moves were recorded that way, CHANGELOG.md:522, 666). The floor move belongs to the next release commit.

## Runs

- `mix precommit`: passed (compile warnings-as-errors, `deps.unlock --check-unused`, `test.compile`, format, credo --strict, dialyzer, 1791 JavaScript tests).
- Full `mix test` on a fresh scratch database (the shared `phoenix_kit_test` holds leftovers from earlier runs and fails ~1900 clean-DB assertions): 20,776 tests, 3 failures — all three terminal-detection tests in test/mix/tasks/ that pass when stdin is a real non-terminal (14/14 verified with stdin from /dev/null); at the default max-cases 32 this shared Postgres flakes ~1900 tests, 1887 of which pass on re-run, so the suite was run bounded (PGPOOL=20 --max-cases 8) on a fresh database per the AGENTS.md shared-server note.
- Method note: five independent read-only subagent reviews plus the reviewer's own diff pass; across the batch, every code fix was proven by a test that fails on the pre-fix code (this PR's only fix is a comment reword, which needs none).
