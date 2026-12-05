# PR #1084 — Add the admin lists' footer and a screen-fitting page size to the media browser

**Author:** timujinne · **State:** merged at `d075ff7ed` · **Reviewed:** 2026-12-05 at `4762ffc15`, after the Gemini, Mistral and Codex rounds

**Verdict:** one defect was left after three reviews, and it is fixed here: under Auto a list that
starts too low for one row paged one file at a time (finding 1). The rest is sound. The guide for
component authors did not mention any of the new options and now does (finding 2).

Run at this head with the fix: `node --test test/js/*.cjs` 1367 passed; on a scratch database
(only `:requires_createrole` excluded) `media_page_size_test`, `media_duplicate_test`,
`media_browser_link_test`, `media_browser_picker_subtree_test`, `media_browser_picker_viewer_test`
and all of `test/phoenix_kit_web/components`: 2100 tests and 14 doctests, 0 failures.

## Findings

### 1. BUG - MEDIUM — Auto paged one file at a time when the list started too low for a row

- **Where:** `priv/static/assets/phoenix_kit.js`, `PageSizeAutoFit.gridSize()`.
- **Problem:** the room for files was the scroll column's height less the grid's top and the footer.
  When that was less than one row, `fitGridSize` answered its minimum, one row. In the grid view
  that is one row of tiles. In the list view, which Auto measures as one column, it is one file a
  page. The browser's column is `72vh`, at most `48rem`, when it does not fill the page, and the
  breadcrumb, the folder's header and the toolbar scroll inside it. On a 768 px laptop screen the
  column is about 520 px high, so a folder with a large cover leaves less than a row. A phone held
  sideways gets there with no cover at all. Auto is the default for everyone who has not picked a
  size, so a 2,000-file folder became 2,000 pages. Three folders above the files gave the same
  answer.
- **Proof:** three tests added to `test/js/fit_page_size.test.cjs` failed before the fix with
  `4` for `24`, `1` for `12` and `1` for `21`.
- **Fix applied:** when less than a row of files is left under the grid's top, a page is one
  screen of rows. That is the rule the PR already had for Albums under their piles
  (`data-fit-screen`) and for folders that fill the screen: no page fits unscrolled, so a page is
  what one screen holds. Folders above the files are still counted. The author's contrast test
  ("one row is what is left") now uses a grid top that leaves exactly one row.
- **Not browser-checked.** The numbers above come from the template's classes, not from a
  measured page.

### 2. IMPROVEMENT - MEDIUM — the components guide described none of the new options

- **Where:** `dev_docs/guides/2026-09-11-core-components.md`, the guide `AGENTS.md` sends an author to
  before building a list.
- **Fix applied:** the Pagination paragraph now covers a `pagination_bar` without a URL
  (`on_page`, `target`), `ends`, and `fit={:grid}` with `fit_key` and `data-fit-taken`. A new
  "Page size" paragraph for the media browser says where the size is kept, that Auto measures in
  the browser, and what a host that wires controlled mode by hand must do with `per_page` and
  `replace`. The `fit` attribute's doc in `pagination.ex` mentions the new fallback.

### 3. NITPICK — the public bundle's size note was out of date

- **Where:** `test/js/admin_split.test.cjs`, the budget of `phoenix_kit.js`.
- **Problem:** the note said about 3.0 KB was left under 428 KiB. After the review rounds 332 bytes
  were left.
- **Fix applied:** the fix's comment was shortened to fit, and the note now gives the real figure:
  438,148 bytes, about 0.1 KB left. The next addition to the public file has to raise the budget
  on purpose.

### 4. Considered, not changed

- **Every visit under Auto lists the files more than once.** The static render and the connected
  mount list at 50, and the listing is read a third time when the measure is another number.
  Measuring in the browser makes the last one unavoidable unless the browser remembers its last
  measure (`localStorage`) and sends it with the first request. Not done: it is a design change.
- **Auto in the list view can still be a very short page.** With room for one or two rows the page
  is one or two files: an exact fit, as designed. The admin lists' Auto never goes below its
  smallest option (10). Whether the media list should have such a floor is the maintainer's call.
- **A folder's header is not in `fit_key`.** Changing the header's size or adding a cover moves
  the grid without a new measure, until the window is resized or the folder is left. Rare, and the
  rule that a page does not change size under the viewer's hand is deliberate.

## Checked, fine

- **The new events name nothing.** `change_per_page` and `show_all_folders` carry no uuid, run
  after the library-access gate, and reload through `lib_opts/1`. A picker ignores both the event
  and the URL's `per_page`.
- **A late measure cannot undo a size picked by hand.** `next_page_size/2` takes a measure only
  under Auto, and a list size only without the `auto` key.
- **The URL.** `per_page` is clamped to 200 and translated by the first file when the viewer's own
  size differs. A map (`?per_page[a]=b`) is ignored by the parser and by `Embed.put_page/3`. A page
  past the end is clamped before the stacks load and the address is corrected with a replace.
- **No host in the workspace wires the navigation by hand.** `phoenix_kit_books` and
  `phoenix_kit_open_graph` use `MediaBrowser.Embed`, which carries `per_page` and `replace`.
- **The first 50 folders.** A selection, Select all and the box select see only the folders shown.
  A new folder that the cap would hide brings them all.
- **Translations.** "Per page", "Show all folders", "Albums" and the `of a total` plural are
  translated in all nine languages.

## Seen on the way, not from this PR (fixed in a follow-up commit)

`mix gettext.extract --check-up-to-date` failed at this head. A fresh extract and merge differed
from the committed catalogues in these ways, none of them this PR's strings:

- the source line numbers, throughout;
- `"files"` was still in the catalogues; the Gemini round (`de974cc75`) removed its last use in
  the Albums view;
- four strings were in no catalogue and so showed in English in every language: "This browser
  could not save the edited photo. Upload the original, or remove it." (`file_upload.ex`,
  `d2521e919`), "This site has no owner yet, so sign-up is closed. …" in both domains
  (`auth.ex`, `magic_link_registration_request.ex`, `6364fe9e9`) and "Registration could not be
  completed. Please try again." (`auth.ex`);
- the four language-switcher strings of Settings → Authorization were translated in de, fr and
  ru only;
- "You are signed in as %{email}." carried a `fuzzy` flag in every catalogue. Its translations
  were right; only the flag was stale.

All of it is fixed after this review: the round trip was run, the strings were translated by
hand in the nine languages, and the flags were cleared. A second merge changes nothing and the
check passes.
