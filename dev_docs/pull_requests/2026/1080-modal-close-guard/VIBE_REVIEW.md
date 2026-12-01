# PR #1080 — Ask before discarding modal changes (Vibe review of the merged state)

Reviewed the merged PR #1080 (merge `11e223495` plus the follow-up `b04ff2467`)
against `main` at `b04ff2467`. Files: `core/modal.ex`,
`core/resizable_modal.ex`, `phoenix_kit.js` (PkDialog), the JS and render
tests, gettext, the admin-split size budget.

## What I verified in the final state

- Component side: `on_close` widened to `:any` splits into `close_event`
  (binary) / `close_js` (a `JS` struct) rendered as `data-close-event` /
  `data-close-js`; `derived_id/1` raises when commands are given without an
  explicit `id`. `Phoenix.HTML.Safe` for `Phoenix.LiveView.JS` exists in the
  pinned LiveView, so the attribute carries the encoded commands, and
  `socket.execJS(el, el.dataset.closeJs)` is the public LiveSocket API the hook
  calls — both checked against `deps/phoenix_live_view`.
- `<.close_ask>` renders the question next to the dialog under
  `phx-update="ignore"` (so a patch can't strip its `open` while it is up), as a
  `confirm_modal` with `keep_in_dom`, `show={false}`, JS-command
  `on_cancel`/`on_confirm` dispatching `pk:close-ask-stay`/`-leave` on the
  guarded dialog, and button ids. `confirm_modal` gained `keep_in_dom` and
  `actions_class`, and `on_confirm`/`on_cancel` take commands.
- Hook side: the document-level bubble-phase `keydown` handler only acts for
  `close-guard="ask"` on an open dialog, lets IME/already-taken keys, an open
  popover, and a visible `phx-window-keydown` Escape through, and treats the
  key as "stay" while the question is up. The `cancel` handler now ignores
  non-own targets (file-input pickers bubble `cancel`), pushes the close when
  the browser makes `cancel` non-cancelable, and relays to stacked children via
  `pushDialogClose/2`. `_closeAsk/0` stamps the question before `close()` so
  its own `close` handler does not echo "stay" twice; `_onAskLeave` re-checks
  closeability (an upload can begin while the question is up) and closes
  through the ordinary `close` event, so the server gets `on_close` exactly
  once. All new listeners (document `keydown`, the two `pk:close-ask-*`) are
  removed in `destroyed/0`.
- The wider unsaved notion: `holdsUnsaved/1` = `_pkTouched` or
  `data-unsaved="true"`; for `:ask`, `input`/`change` are heard in the capture
  phase and any non-search field of the dialog counts, with the scripted
  `data-date-value` event of `<.date_input>` carved in (verified the value field
  really carries `data-date-value` in `date_input.ex`). `pk:dialog-saved`
  clears `_pkTouched` for `:ask` too. The post-merge fix `b04ff2467` makes
  `escapeBoundIn/2` recognize a `phx-keydown` on the event target itself, so an
  inline field's own Escape binding cancels the edit without opening the
  question while LiveView still receives the key — pinned by a hook test.
- `data-show="client"` mode leaves open/close to the page. Gettext: the two new
  strings are in `default.pot` and all ten `.po` files; the public bundle budget
  was bumped 400 → 408 KiB with a note.

## Findings

- No blocking bugs found in the merged state. The render tests
  (`modal_close_ask_test.exs`, 8 tests) and the hook tests
  (`close_ask.test.cjs`, including the `b04ff2467` Escape-binding case) pass.
- **NOTE (accepted, already listed as follow-ups in the PR):** `escapeBoundIn/2`
  recognizes a `phx-keydown` only on the event target, not on an ancestor
  element; a form-level Escape binding still lets the question open.
  Native handling of a non-cancelable close request (second Escape in one
  activation) remains a browser limitation — the hook now at least pushes
  `on_close` so the server does not keep believing the dialog is open.

## Gate

- `mix precommit`: exit 0 — format-check, `compile --warnings-as-errors`,
  `deps.unlock --check-unused`, `test.compile`, `credo --strict` (no issues),
  dialyzer (no warnings), JS tests 1097 passed / 0 failed (`node --test
  test/js/*.test.cjs`, including `close_ask.test.cjs`,
  `dialog_open_attr.test.cjs`, `admin_split.test.cjs` with the 408 KiB budget).
- `mix test` on `modal_close_ask_test.exs` + the two media browser suites in
  the same run: 97 tests, 0 failures; full
  `test/integration/phoenix_kit_web/components/` directory: 492 tests, 0
  failures. (The 8 OAuth-suite failures in a wider `test/phoenix_kit_web` run
  reproduce on the pristine tree — stale rows in the shared test DB, unrelated;
  see the #1079 review.)
