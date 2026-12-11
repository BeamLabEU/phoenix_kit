# PR #1107 — Update leaf to 0.15.0

**Author:** alexdont · **State:** merged 2026-12-11 (`4bc83805c`; head `ad9a7e25a`, base `808e84555`) · **Reviewed:** 2026-12-11 against main `888c5bfb6`

**Verdict:** safe to merge. The requirement change is right. The comment it rewrites now
states a contract 0.15 itself does not keep (finding 1). 0.15 also changes what every module's
editor offers, which the module packages have to decide on, not core (finding 2).

Not run here: `mix precommit` and the suite. The change is one version requirement plus a
comment, and the lock it needs is already on main. The PR reports format, compile, credo and
dialyzer green, and `mix test` at 19211 tests with 5 failures (`V227Test`, `JobsPageTest` ×2,
`FileRepairTest` ×2), all also failing on main with leaf 0.14.2.

## Checked, fine

- **It merges cleanly, and only `mix.exs` changes.** Main's `888c5bfb6` ("Lib upgrades") already
  locks leaf 0.15.0 with the same checksum as this branch. `git merge-tree main pr/1107` merges
  with no conflict, and the merged tree differs from main in `mix.exs` alone. (`git apply` of the
  PR's diff fails on `mix.lock` only because that line is already applied.)
- **`~> 0.15` is `>= 0.15.0 and < 1.0.0`**, and the comment's example (`~> 0.15.1` would stop at
  0.16.0) is correct.
- **Raising the floor is justified by the comment's own rule** ("the FLOOR moves by hand, when a
  fix must reach every host"), although the PR gives a different reason ("so every host gets
  0.15"). 0.15 fixes a bug that changed saved content: Backspace at the start of a line used to
  save the joined line's markers escaped (`\*\*bold\*\*`). A host with 0.14 locked would keep that
  bug through `mix deps.update phoenix_kit` otherwise.
- **The HTML-tab claim holds.** `Leaf` counts an editor as opted in when
  `html_mode == true or mode == :html` (`deps/leaf/lib/leaf.ex:4264`), so a site whose
  `editor_default_mode` is `"html"` keeps the tab, as the PR says.
- **What core relies on is unchanged.** The browser half still comes from the installed package
  (`ViewerLibraries`, `source: {:leaf, "static/assets/leaf.js"}`, copied, not checksum-pinned), and
  `phoenix_kit.js` looks up `window.LeafHooks.Leaf`. Core renders no `<.leaf_editor>` itself. The
  only mention is the `@doc` example in `Settings.get_editor_mode/0`.

## Findings

### 1. IMPROVEMENT - MEDIUM — the comment still calls every 0.x release additive, and 0.15 is not

The open-to-1.0 requirement rests on the sentence "Leaf keeps every 0.x release additive". The PR
updates the second half of that sentence (features on by default now have an attribute to turn
them off) and keeps the first. 0.15 takes things away and changes behaviour:

- **The HTML tab is opt-in.** Before, every editor had one.
- **The inline mode buttons and the toolbar's fullscreen button moved** into the "⋮" menu.
- **Some edits behave differently.** Bullet and Numbered now convert only the selected items, and
  pasted text with blank lines becomes separate paragraphs.

None of it touches what *core* uses, so "nothing core uses is renamed or removed" is still true.
The problem is that the next person reading this comment uses it to decide whether a Leaf release
needs review, and it tells them none does unless it is 1.0. Suggested wording for the
requirement comment:

> Leaf's 0.x releases rename or remove nothing core uses (`window.LeafHooks.Leaf`, the documented
> attributes); they can still change what an editor shows. 0.15 turned on the slash menu and table
> controls (`slash_menu={false}`, `table_controls={false}` turn them off) and made the HTML tab
> opt-in (`html_mode={true}`).

**Fixed** after the merge: the requirement comment now says 0.x releases rename or remove nothing
core uses, that a release can still change what an editor shows (read its CHANGELOG for the
modules' sake), and names the 0.15 changes with the attributes that undo them.

### 2. IMPROVEMENT - MEDIUM — the modules' editors change on the next deps update (for the module packages)

No editor in the workspace passes `html_mode`, `slash_menu` or `table_controls` (grep over
`phoenix_kit_*/lib`). The editors in posts (`web/edit.html.heex`), publishing (`web/editor.ex`) and
the comments composer (`comments_component.ex`, `preset={:advanced}`, no `chrome={:minimal}`) will
therefore all:

- **lose the HTML tab** unless the site's Default Editor Mode is "HTML (raw markup)". That
  setting now also decides whether any editor offers HTML at all. Its help text ("Mode every content
  editor opens in") does not say so.
- **gain a slash menu and table controls.** These are fine in a post editor, but questionable in a
  4.5rem comment box.

This is not core's to fix, because core does not render these editors. Each module package
decides per editor (`html_mode={true}` where admins edit raw HTML, `slash_menu={false}` /
`table_controls={false}` or `chrome={:minimal}` for the comment composer). Note that comments,
dashboards and the knowledge base already feature-detect Leaf's attributes through
`Leaf.__components__()`. A module that has to keep working on an older Leaf can detect a 0.15-only
attribute the same way, or use `live_component` as dashboards does: there an unknown assign is
ignored, while with `<.leaf_editor>` it is an undeclared-attribute compile warning, which fails
`--warnings-as-errors`.
