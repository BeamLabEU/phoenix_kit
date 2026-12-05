# PR #1087 — Add the close guard to the media viewers: leaving with unsaved text asks first

**Author:** timujinne · **State:** merged at `f683a49df` · **Reviewed:** 2026-12-05 at `4762ffc15`, after the Gemini, Mistral and Codex rounds

**Verdict:** no new defect in what the guard covers. I traced Escape, the marked controls, the
arrows, the answers of the question and the relay from a host dialog through the code as it
stands after Codex's last change (`d31782e0c`). Three ways out of the viewer are not asked about;
they are on record below (finding 1) and I changed nothing for them.

Run at this head: `node --test test/js/*.cjs` 1367 passed (`viewer_close_guard`, `close_ask`,
`dialog_open_attr` among them); the three guard test files and the rest of
`test/phoenix_kit_web/components` with the browser's integration tests on a scratch database:
2100 tests and 14 doctests, 0 failures.

## Findings

### 1. NITPICK (not changed) — three exits lose typed text without the question

- **The browser's Back button.** On the Media page the open file is in the URL, so Back closes
  the viewer from the server (`sync_viewer_from_params/2`). The guard runs in the browser on
  clicks and keys and never hears of it. LiveView gives a page no way to refuse a `popstate`, so
  a fix would have to restore the entry after the fact.
- **Move to trash, Delete forever and Restore** in the viewer's details. Each closes the viewer
  (`close_viewer_on/2`) and none carries `data-pk-leaves`. With a removal guard configured the
  removal dialog asks first; without one the trash is immediate. Asking twice there would be
  noise, and the person has just chosen to remove the file.
- **A reload or a closed tab.** No `beforeunload` is installed. `PkDialog` does not install one
  either, so the viewers match the other dialogs.

### 2. NITPICK (not changed) — a host dialog's relay now reaches every open popover

- **Where:** `priv/static/assets/phoenix_kit.js`, `stackedTopLayer/1` (added in the Mistral round).
- A `cancel` on a host `<.modal>` is relayed to its last open `dialog` or `[popover]` descendant.
  Besides the picker's viewer that can be a date popup or a search picker's list, which the relay
  would hide while keeping the dialog open. I could not reach it with a keyboard: both take Escape
  on `keydown` and prevent it, and both close when focus leaves. A `cancel` that is not a key
  press (Android's back gesture) can get there. The popup hooks read `:popover-open` and recover.

## Checked, fine

- **The saved signal names a real form.** `pk:dialog-saved` carries
  `media-meta-form-<file uuid>` and `annotation-composer-<uuid>-form`, each through
  `viewer_dom_id/2`, and those are the ids the templates render (a picker's scope suffix
  included). It clears only a form the person submitted and has not typed in since.
- **"Leave" does what was stopped, once.** The pending step is dropped if the viewer shows
  another file by then, and the control is clicked again with the guard switched off for that
  click only.
- **A second attempt without the question.** Where no `<.close_ask>` is in the document the first
  attempt shakes the box and the second, within four seconds, goes through.
- **A host dialog asks its viewer first**, on Escape and on a backdrop click, through
  `_pkRefuseUnsaved`. A clean picker viewer is closed on the server too (`close_viewer`), so its
  next patch does not show it again.
- **The server is still the boundary.** The guard only decides whether a click or key is sent.
  `save_media_details` checks the file is writable on the row as it is now.
- **One set of listeners.** The guard's window listeners are installed once by the admin bundle;
  a second answer to the same question finds nothing pending.
