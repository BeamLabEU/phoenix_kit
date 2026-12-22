# PR #1107 — Update leaf to 0.15.0

**Author:** alexdont · **State:** merged at `4bc83805c` · **Reviewed:** 2026-12-22 by Mistral Vibe
(at HEAD)

**Verdict:** clean. Both earlier findings are addressed at HEAD:

- The comment now states that 0.x releases "rename or remove nothing core uses", that a
  release "can still change what an editor shows, so read its CHANGELOG for the modules'
  sake", and names 0.15's changes with the attributes that undo them
  (`slash_menu={false}`, `table_controls={false}`, `html_mode={true}`).
- The module packages' editors are explicitly not core's to fix and live outside this
  repo.

The floor has since moved to `~> 0.17` via #1112; that PR's stale floor comment is fixed
in this batch's #1112 review.
