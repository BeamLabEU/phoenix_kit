# PhoenixKit release review since v3.7.0

The comparison starts at v3.7.0 (schema V235) and includes the published 3.8.0 and 3.9.0 snapshots (both V236) and the follow-up fixes through `792d1b06f`. The candidate schema is V238. Source inspection focused on upgrade tooling, grouped sitemaps, activity data, browser drafts and the interactions described in the two preceding reviews. The full library suite covers the wider range.

## Findings fixed

- **BUG - HIGH. Split sitemap groups could overwrite or delete one another’s chunks.** With 50,001 URLs in each of `news` and `news-2`, both writers claimed `news-2-1`. The collision suffix now stays in the same filename segment as the chunk number. Cleanup recognizes old suffixes, respects another active group’s chunks and deletes a group’s own obsolete bare file. A regression checks the XML on disk for both groups.
- **BUG - HIGH. Installation and migration generation could diverge from the configured repository.** The standalone generator, installer, status listing and wrapper consolidation now use the repository’s migration directory, as the updater does. Automatic post-install migration targets the chosen repo. The installer also reuses its fresh-install decision so an installation with squashed migration files does not receive a second initial wrapper. Tests cover a nonstandard `:priv` and the squashed case.
- **BUG - MEDIUM. Form drafts could cross record boundaries or reappear after a save.** A LiveView patch can reuse the form element for another record without remounting the hook. The hook flushes pending input before the patch, switches storage keys, and ignores a late restore reply for the previous record. Clearing a saved draft resets its baseline. Leaving the form during the debounce interval preserves the last edit.
- **BUG - MEDIUM. Activity diffs lost boolean changes and could record nested secret values.** Looking up a string field in an atom-keyed record treated `false` as a miss. Atom and string spellings also consumed two slots in the field limit. Both spellings now count once, and tuple-wrapped maps pass through the existing secret filter before serialization.

## Upgrade rehearsal

A scratch PostgreSQL database ran the migration chain to V235, then the generated-wrapper entry point to V236 and V238. The live database version was read back at each boundary. This exercises both the 3.7.0 starting point and the version reached by the two intervening releases.

## Other checks

- Four migration tests asserted a PostgreSQL 18 error code or message for a restricted delete. PostgreSQL 17 rejects the same delete under a different SQLSTATE. The tests now identify the violated constraint. All 29 tests in the three affected migration files passed on PostgreSQL 18.4.
- All 1,000 changed PO entries were checked against their source interpolation names. Every nonempty translation matched.
- `mix precommit` passed, including strict Credo, Dialyzer and 1,059 JavaScript tests.
- `mix prerelease` passed its locked-dependency check, production compilation, quality checks, dependency audits, documentation generation and package build. The V135–V238 manifest hash and package-content checks passed. The release checker correctly stopped at the existing 3.9.0 tag, the Unreleased heading, and the review branch and working tree. Tomorrow’s release needs its own version and changelog heading on main.
- The handoff documentation now links to the behaviour callbacks and spells out the excluded cookie characters. ExDoc still reports warnings elsewhere, including references to filtered modules and historical APIs.
- A separate production Mix project compiled PhoenixKit as a path dependency with Igniter absent. The first parallel dependency build reported an outdated path build. An explicit dependency compilation followed by the normal host compile and a module-load check passed.
- The final full Elixir run on PostgreSQL 17.12 reported **99 doctests, 17,690 tests, 0 failures, 34 skipped**. The database role could create roles, so the suite exercised its low-privilege adoption test. The run used seed 781898, eight concurrent cases, and a 120-second per-test timeout. An earlier run with the default timeout timed out scanning schema modules while the other gates were compiling.
