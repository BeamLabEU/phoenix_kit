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

---

## Second pass, before publishing (2026-12-31)

**Scope:** the work done after the first pass: the Gemini follow-up (`3a12a8de7`), the Vibe fixes (`3f966fe27`) and the Grok fixes, which were uncommitted (`GROK_REVIEW.md`). Read line by line, run, and the whole gate run on the result. Not another review of the `v3.14.1..` range.

### Verdict

Ready to publish. The three sets of fixes hold. The Grok set needed three corrections, below. They are in the same commit as the Grok fixes.

### Findings (fixed)

#### BUG - MEDIUM: dialyzer failed on the `:short` number change
- **File:** `lib/phoenix_kit_web/components/core/number_formatter.ex`
- `if decimals >= 0 and abs(rounded) < 1_000` came after `Float.round(number, decimals)`, which takes `0..15` only, so the first half was always true and `quality.ci` stopped on `pattern_match`. Neither the Vibe nor the Grok pass ran dialyzer, so `mix precommit` and `mix prerelease` would both have failed.
- **Fix:** the check is gone. A negative `decimals` is refused by `Float.round/2` before that line, as before.

#### BUG - LOW: a blank order input stayed beside the real ids
- **File:** `priv/static/assets/phoenix_kit_admin.js` (`SortableGrid.reordered`)
- The new blank input of an empty form-mode list (`[""]`) was added but never taken away. An item dropped into a list rendered empty posted `["", "a"]` until the server rendered the list again, and for good under `phx-update="ignore"`, which the component's own doc offers.
- **Fix:** `dropBlankOrderInput/1` removes it from the list an item arrives in, before the `input` event. Two JS tests.

#### BUG - LOW: an emptied list's form was not told when the destination was in no form
- **File:** the same function.
- The blank's `input` event was sent only when the moved item's input had a form (`input.form && …`). With the destination outside any form the source form heard nothing and kept the item. The branch beside it, for a list that still has items, has no such condition.
- **Fix:** `blank.form !== input.form`. One JS test, which fails on the old condition.

#### NITPICK: which of `"email"` and `:email` wins depended on map order
- **File:** `lib/phoenix_kit/notifications/types.ex` (`host_defaults/1`)
- The channel keys of one type were stringified with `Map.new/2`, so the documented "a string key wins" held only because a small map lists atoms first. Sorted now, and tested.

### Checked and sound

- **Short numbers and byte sizes:** run over the edges (`999_949`, `999_950`, `999_999_999`, `1_023_948`, `1_023_949`, 2 TB, `decimals: 0` and `2`, base 1000 and 1024, a `Decimal`). No scientific notation left. Two changes of output to know: a size of 1000 to 1023 units now steps up (`1005.9 KB` is `1.0 MB`), and `decimals: 0` prints `2 KB`, where it printed `2.0 KB`.
- **The empty-mount check:** asks local buckets only, so no extra HEAD. It covers the duplicate re-upload path, not a first upload, which still writes into an empty folder. The uploader sees the general "The server could not save it"; the log names the bucket and `empty_folder`.
- **`DigestDeliveryWorker`** is new in this release, so cancelling a job with no expiry cannot meet jobs queued by an older version.
- **The bell and the open controller:** a company notice with no record no longer switches and then opens `/`. `OpenLink.path/3` is `nil` without a record link, as the inbox already relied on.
- **Vibe's fixes** (`fail_closed/1`, `actions/1`, the `:type` path of standalone notices, `ask/4` answering `:failed`, the storage page asking the library) and **Gemini's follow-up** (`safe_frame/1`, the CSP scan, `doneBytes`): no problem found.

### Not fixed

- **NITPICK:** `in_order/1` calls `to_string/1` on every `notification_type_order` entry, so an entry that is neither an atom nor a string (a tuple) raises. It is the host's own config, and `hidden_keys/0` does the same.
- **NITPICK:** a first upload into an empty local folder that records say holds files is still written. Only the duplicate path refuses it.
- The three owner decisions Vibe recorded in `dev_docs/todos.md` stand.

### Verification

- `mix precommit` parts: compile with warnings as errors, unused deps, `test.compile`, format, credo (no issues), dialyzer (passed, after the fix above), JS (1,804 passed).
- Full suite on a fresh database, `--max-cases 8`: 139 doctests, 20,805 tests, 0 failures, 34 skipped, 2 excluded (both `:requires_createrole`).
- `mix prerelease` on the committed tree: passed, release check 7 of 7, no vulnerabilities, no retired packages. The browser test needs Chromium's system libraries, which this container lacks; it passed with them on `LD_LIBRARY_PATH`.
