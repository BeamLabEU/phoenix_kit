# dev_docs

Notes for people and agents working on this repository: reviews, plans,
handoffs, investigations. Nothing here is published. The Hex package and
HexDocs are built from `lib`, `priv`, `guides`, `README.md`, `CHANGELOG.md` and
`LICENSE`; a document a host application needs goes into `guides/` at the
repository root.

## Where a document goes

| Folder | What | Name |
|--------|------|------|
| `pull_requests/` | One folder per pull request, and nothing else. The only folder with a year level. | `{year}/{pr_number}-{slug}/{AGENT}_REVIEW.md` |
| `release_reviews/` | A review of everything since the last release, made before the next one. | `{version}/{AGENT}_REVIEW.md` |
| `reviews/` | Every other review: direct commits, a batch of merges, a topic, a week. | `{YYYY-MM-DD}-{topic}/{AGENT}_REVIEW.md` |
| `handoffs/` | A note written for whoever picks the work up next: a session handoff, a bug report or a spec sent by a host application or a module. | `{YYYY-MM-DD}-{topic}.md` |
| `plans/` | The design of a change, written before or during it. | `{YYYY-MM-DD}-{topic}.md` |
| `investigations/` | The diagnosis of one bug or failure mode. | `{YYYY-MM-DD}-{topic}.md` |
| `audits/` | A pattern checked across the whole codebase at one date. | `{YYYY-MM-DD}-{topic}-audit.md` |
| `status/` | Progress of a long migration at one date. | `{YYYY-MM-DD}-{topic}-status.md` |
| `instructions/` | Step-by-step instructions for a mechanical change. | `{YYYY-MM-DD}-{topic}.md` |
| `guides/` | How a part of the kit works, for contributors. `AGENTS.md` links to them. | `{YYYY-MM-DD}-{topic}.md` |
| `changelogs/` | Changelog entries of past quarters, moved out of `CHANGELOG.md`. | `{YYYY}-Q{N}.md` |
| `squash/` | The migration manifest tooling and its evidence. | see its README |
| `bin/` | Scripts for contributors. | |

`todos.md` is the one file kept directly in `dev_docs/`: open items that are
not ready for a `# TODO` in the code. Everything else goes into a folder.

## Reviews

- **Each agent writes its own file** (`CLAUDE_REVIEW.md`, `CODEX_REVIEW.md`,
  `GEMINI_REVIEW.md`, …) and never edits another agent's. Agents reviewing the
  same thing share the folder.
- **A release review** is filed under the version it is for:
  `release_reviews/3.13.0/`. When the same agent reviews the same release a
  second time, the later file carries the date:
  `CODEX_REVIEW_2026-11-21.md`.
- **A review with no release and no single PR** is filed by the day of the
  review: `reviews/2026-11-05-direct-commits/`. No year level: only
  `pull_requests/` has enough entries to need one.
- **A review of several PRs at once** writes one file per PR under
  `pull_requests/`, and its summary under `reviews/`.
