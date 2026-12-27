# PR #1127: the console's site side leaves core (part of the split of #1118)

- Author: mdon
- Reviewed: 2026-12-27, merged onto `main` at `5d619c793` in a scratch worktree, together with BeamLabEU/phoenix_kit_console#3
- Head: `0f1d2f805`

Verdict: sound. The merge needed one conflict resolved, and one line of the README was fixed. The defect found is in the console package and is fixed there.

## Findings of the #1118 review that belong here

M1, M2, M10 and L1 concern code that now lives in `phoenix_kit_console`. M2, M10 and L1 are fixed there. M1 was fixed only in part: an error in the last step of `notify/2` still lost the host's transaction. Fixed during this review, see that package's `dev_docs/pull_requests/2026/3-site-side/CLAUDE_REVIEW.md`.

## Fixed

- **Merge conflict in `phoenix_kit.doctor.ex`:** the "Automatic Deletion" check of #1123 and the "Console Link" check of this PR were added at the same place. Both are kept.
- **NITPICK:** the README still listed Settings → Console among core's own pages.

## Checked and found sound

- **An existing site keeps its link.** V240 and its table stay, and the package adopts the table as it is. The package takes over the check-ins core had scheduled.
- **A site that upgrades core without adding the package** stops checking in. Both `mix phoenix_kit.update` and the doctor say so. Nothing is deleted.
- **The old crontab line** does not stop Oban from starting, because a worker of that name remains and does nothing. The update removes the line only when the file still parses afterwards, and otherwise names it.
- **Key rotation** still covers the link's private key when the package is not installed.
- **The wake-up route** went through an empty pipeline in core, so nothing is lost by the package mounting it without one.

## To know before the release

- `phoenix_kit_console` 0.2 must be published together with this core release, with its core floor raised to it. The published 0.1.0 accepts any core below 4.0 and breaks on this one.
- CHANGELOG: a site linked to a console has to add `{:phoenix_kit_console, "~> 0.2"}`.
- `websockex` stays in core's dependencies although nothing in core uses it any more.

## Checks

- Core: 4,651 tests and 9 doctests (install, mix tasks, migrations, dashboard, integrations, settings), 0 failures, 1 excluded. Compile with warnings as errors, format, credo and dialyzer pass, catalogues are current.
- `phoenix_kit_console` with its fix: the whole suite passes on this core and on the published 3.13.0.
- Not checked: two real servers, and the pages in a browser. The full core suite runs once, on all the split PRs together.
