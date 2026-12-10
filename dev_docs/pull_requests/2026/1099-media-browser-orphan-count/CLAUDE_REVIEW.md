# PR #1099 — Media browser: stop counting orphaned files on every load (nothing reads the count)

**Author:** timujinne · **State:** open, merged locally as `e4409d8c6` (PR head `b0710b2bb`, one commit) · **Reviewed:** 2026-12-10 onto `main` (`4fdff8580`)

**Verdict:** correct, merged as is. No findings that need a change.

## What was checked and holds

- **Nothing reads `:orphaned_count`.** On the merged tree, `rg orphaned_count lib test` finds no
  reader: no template, no handler, no embedding LiveView (the browser is a LiveComponent, so a
  parent cannot read its assigns anyway). The count was left behind when f4ec18d06 moved "Find
  orphaned" to the media settings' Quick Actions.
- **`Storage.count_orphaned_files/2` keeps its callers.** `mix phoenix_kit.cleanup_orphaned_files`
  and the "Delete all orphaned" action (`media_browser.ex`, counted when it is pressed) still
  call it.
- **No variable left unused.** `scope` in `apply_nav_listing/2` and `init_socket/1`, and
  `scope_invalid` in `init_socket/1`, are still read by the remaining code. Compiles with
  warnings as errors.
- **The claim about the cost.** A scoped browser answers 0 at once (the `scope_folder_id` clause),
  so the saving is on an unscoped Media page. There the count ran on the static render, again on
  connect, and on every folder change.

## Findings

### NITPICK — Other mount-time reads stay (not changed)

`init_socket/1` still runs `Storage.buckets_available?/0`, `inbox_problems/1` and
`full_trash_count/2` on both renders. That was already so before this PR, and those values are
shown on the page, so they are out of scope here. Noted for a later pass on the media page's
first-render cost.

### NITPICK — No test pins the removal (not added)

A test that the count is not read would assert that a query does not run, which is brittle for a
one-line removal. `git grep` over `lib` and `test` is the check.
