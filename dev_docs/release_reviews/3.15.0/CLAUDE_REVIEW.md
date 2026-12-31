# Release review for 3.15.0 (Claude review)

**Scope:** the fixes of the Gemini release review (`480311645`), its riskier parts line by line: opening a notification while acting for a company, who sees annotations, the upload queue; then crash redaction, security notices, digests, storage and the other JavaScript. Not a second review of the whole `v3.14.1..` range. · **Reviewed:** 2026-12-31

## Verdict

Good after the fixes below. Most of the change holds. One of its fixes did not work, two covered only part of the case, and one had broken the Telegram card (fixed earlier, `0fda1309d`).

## Findings (fixed)

### BUG - MEDIUM: a partial upload was still shown as "Uploaded"
- **Files:** `priv/static/assets/phoenix_kit_upload_manager.js` and its copy in `phoenix_kit_admin.js`
- `MediaBrowser` learns of an `:incomplete_upload` through a message to its page, so the refused row is rendered one update after the entry has gone. The panel watches the DOM, reads the missing entry as saved at once, then ignored the late row and cancelled it. The flash said the upload failed, the panel said it was uploaded, with no Retry. Reproduced with the shipped script.
- **Fix:** a refused row (the only kind with an error and no uuid) for a file that reads as uploaded turns it to failed. An entry LiveView puts back under a finished file's ref still does not.

### BUG - MEDIUM: a personal push could not be opened while acting for a company
- **File:** `lib/phoenix_kit_web/controllers/push_open_controller.ex`
- The "switch back first" page was added for `a…`/`n…` links only. A push carries an encrypted handle, and with `multi_session_enabled` off (the default) the person got "This notification can't be opened here" for their own notification. The gap is older than the Gemini change. With the setting on it worked.
- **Fix:** both kinds of link ask the same question and leave the organization on the POST. A push for anyone else still gets the page that names no one.

### BUG - MEDIUM: a connection check that exits still logged the call's arguments
- **File:** `lib/phoenix_kit/integrations/probe.ex`
- Raises and throws were covered, exits were not: `{:timeout, {GenServer, :call, [pool, request, 5000]}}` was logged with the request. A named secret was masked, one in a URL or a bare argument was not.
- **Fix:** an exit keeps its reason, module, function and arity. Any other detail is replaced by `:details_not_logged`.

### NITPICK: stack traces ran into the exception's name
- **File:** `lib/phoenix_kit/mailer.ex`: six new log lines had no line break before the trace.

### BUG - MEDIUM: the Telegram card switched off the types it shows as headings
- Found by the test suite, fixed in `0fda1309d`.

## Checked and sound

- **Annotations:** user libraries (public ones too), hidden, trashed and suspended libraries all go to `Libraries.can?/3`; site libraries keep the `media` rule. A trashed or suspended library does not open to its former readers.
- **`decide/3`:** the host's `render` runs only after access is decided. An account that lost its link to the company is no longer offered.
- **Upload queue `release()`:** 4,000 random runs of the old and the new version (limits 1 to 5, skips, pauses, slow cancels, entries the page keeps): no stuck file in either, the same number finished. A `stale` failed row lets an immediate Retry through.
- **Security notices tied to their activity:** text, icon and link are the same for all three actions, now in the reader's language. The unique index cannot collide (the activity's own fan-out skips a self-action) and digests do not count them twice.
- **Storage:** a row with no checksum now blocks a restore over its key, the safe side. `RemakeLostSizesJob` never answers `:gone` without asking a bucket.
- **Integration ownership in `ResourceLinks`** matches `Integrations.owner_of/1`.
- **The owner's own passkey removal**, now rendered from its activity, keeps its own text (`own_action/2`) and does not say an administrator did it.
- **Cancelling a refused row:** the browser's clear hook runs before `UploadManager` halts the event, because `attach/1` always puts its hook last.
- **`AnnotationThumbnail`:** the recheck after a publish reads the file again, so a deleted file or a switched-off setting ends the work.
- **`SortableGrid`, charts, `TimeAgo`, date input:** read only, no problem found.

## Not fixed

- **NITPICK:** a `notification_organization/2` that raises is read as "personal". Someone already acting for the right company is then asked to switch back, where the record opened before. It needs a failing host handler, and the failure is logged.
- **NITPICK:** `PhoenixKit.Test.CSP` is fast on real pages (1.8 MB in 0.1 s) but quadratic on markup where no tag is ever closed (90 KB took 46 s). It is a test helper and rendered pages do not look like that.
- **NITPICK:** the `stat_card` info popover lost its `tabindex`, so by reading the code a click on its text (to select it) should close it. Links inside still take focus. Not tried in a browser.
- **Behaviour to know:** security notices now belong to their activity, so when a site turns activity pruning on they are deleted with it, as other notifications already are.
- **NITPICK:** `MediaFiltersTest` "moving around keeps the filter" gives the page 100 ms after a bare `send`, and failed once on a busy machine. It passed 12 of 12 alone.

## Verification

- Compile with warnings as errors (dev, test, prod), format, credo, dialyzer, gettext, docs: pass. JS: 1,799 passed.
- Full suite in four partitions on fresh databases: 20,790 tests, 1 failure, the timing one above; its whole partition passed when run again.
- Not run: `mix test.browser`. The upload panel fix was checked with the shipped script, not in a real browser.
