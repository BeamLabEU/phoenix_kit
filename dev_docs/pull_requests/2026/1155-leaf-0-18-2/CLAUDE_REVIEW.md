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
