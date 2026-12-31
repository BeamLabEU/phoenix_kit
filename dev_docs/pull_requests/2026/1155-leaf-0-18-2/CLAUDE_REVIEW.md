# PR #1155: Update leaf to 0.18.2

**Author:** alexdont
**Reviewer:** Claude
**Date:** 2026-12-30
**Reviewed at:** 7fe0a2bf2 (open)
**Verdict:** hold until Leaf is fixed

The change in core (requirement and lock) is correct. The version it requires breaks two sibling packages. ddon reported both on the PR on 2026-12-30; this review checked them against the source of Leaf 0.18.0 and 0.18.2, publishing and comments.

## BUG - HIGH: publishing loses a text put back into the editor, live editing off

Since 0.18.1 a changed `content` attribute replaces the document (`new_document/2`, then `replace_document(socket, new_document, true)`), always with `mark_saved: true`.

Publishing's `Helpers.set_editor_content/2` assigns `@content` and also sends `set_content` with `mark_saved: false` when the text is unsaved. The browser gets two commands:

1. the attribute's, `mark_saved: true`: `leaf.js` sets `_savedContent` to the new text;
2. publishing's own, `mark_saved: false`: `leaf.js` leaves `_savedContent` alone.

The unsaved text is now the saved baseline, so Leaf reports `dirty: false`, and publishing takes a clean report as "the surface holds the stored document". The restored text can be dropped. On 0.18.0 only the second command is sent.

**Fix, in Leaf:** a `set_content` with `mark_saved: false` that follows an attribute replacement with the same text has to restore the earlier baseline.

## BUG - MEDIUM: comments replaces the text while it is typed

`CommentsComponent` passes the editor's text back through `unescape_mention_tokens/1`. When that changes the text, the result is not among Leaf's `recent_texts`, so `echo?/2` is false and the document is replaced under the caret. It needs an escaped mention token in the text.

**Fix, in Leaf:** a way for a host to hand back a rewritten version of the current text without it being a new document.

## NITPICK: the comment above the requirement

The comment in `mix.exs` still explains `~> 0.17`, which is no longer the requirement. Reword it when the floor moves to the fixed version.

## Not only this PR

Core's present `~> 0.17` already admits 0.18.2, so a host that runs `mix deps.update leaf` has both problems today. Holding the PR stops core from requiring them; only a Leaf release removes them.

## Verification

By reading the source. Neither problem was reproduced in a browser here, and the PR's own test run was not repeated.

## Second review, after the update to 0.18.3 (2026-12-31)

- **Reviewed:** 2026-12-31, head `37746f18c`
- **Verdict:** merged as is; the hold is lifted.

### What it does

Requires `leaf >= 0.18.3 and < 1.0.0`. 0.18.1 and 0.18.2 replaced the document
whenever `content` changed, which undid restored text in publishing and rewrote
comments under the caret (reported on this PR on 2026-12-30). In 0.18.3 `content`
is the starting document again; only a changed `document_key` replaces it.

### Checked

- The range is right: `~> 0.17` would let a host keep a broken 0.18.1 or 0.18.2.
  The modules that name Leaf ask for `~> 0.15`, which admits 0.18.3.
- Publishing's editor and Leaf tests on 0.18.3, in a scratch copy: 35 tests, 0
  failures, the one that failed on 0.18.2 (`editor_switch_content_test.exs`) included.
- Not repeated here: the comments case, which Alex checked in a real browser.

### Findings

None.

### Runs

With the eight PRs of this batch (#1155, #1165 to #1171) merged together:

- Full suite in five parts: 20,763 tests. Two sitemap tests failed because parts
  running side by side write to one folder; their files pass on their own.
- `mix precommit`: passed, 1789 JavaScript tests included.
- Not checked: a real browser.
