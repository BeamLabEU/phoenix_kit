# PR #1120: Depend on MDEx 0.16 and its parser

**Author:** timujinne · **State:** open · **Reviewed:** 2026-12-26 by Claude, at `afe044979`

**Verdict:** approve, no defects found. It is worth releasing soon after the merge: the
published 3.13.0 allows MDEx 0.16, so any host that runs `mix deps.update` today loses every
markdown and sanitized page. Nothing was changed on the branch.

## What was checked

- Merges cleanly onto `main` (`3d5fbf3c5`), together with #1119. `mix deps.get
  --check-locked`, `deps.unlock --check-unused`, compile with warnings as errors, format,
  credo --strict, dialyzer (with the `html_sanitizer.ex` ignore entry gone) and `hex.audit`
  all pass.
- **Output is the same** on 0.15.4 + native 0.4.1 and 0.16.0 + native 0.5.0, compared by a
  script of my own: `HtmlSanitizer.sanitize/1` on 11 inputs (script, `javascript:` links,
  SVG/MathML/noscript tricks, unsafe styles), the `markdown` component on 8 documents, and
  `Email.Markdown` HTML and text on 9 documents, variables and invalid UTF-8 included.
- **Full suite**, on the merge, against fresh databases: 19,821 tests and 103 doctests, 2 failures.
  Both (`api_body_guard_endpoint_test.exs:184`, `public_api_end_to_end_test.exs:378`) fail
  the same way on plain `main`. The two `file_repair_test.exs` failures in the PR
  description did not happen here.
- **The parser is found at runtime** (`MDEx.ParserChoice` calls `Code.ensure_loaded?/1` on
  first use), so MDEx not listing `mdex_native` as a dependency makes no compile-order
  problem on an upgrade.
- **Requirements of the others:** leaf and the local module packages that declare `mdex`
  use `~> 0.13` or `>= 0.15.2 and < 1.0.0`; all allow 0.16.0.
- Not checked: the update of a real host. The commands in the CHANGELOG are the
  contributor's, tested by the earlier review on the PR in a simulation.

## Notes

- Pinning both to one minor is right, because MDEx does not state which parser version it
  needs. The cost is that a new MDEx minor needs a core release, as the PR says.
- **#1118** (draft, left alone) holds `mdex` below 0.16. After this merge its cap and the
  comment beside it have to go when it is brought up to date, or it undoes this change
  while keeping the 0.16 lock.
