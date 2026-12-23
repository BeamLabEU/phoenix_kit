# PR #1095 — Queue a file picked into a single-file upload once, not twice

**Author:** mdon · **State:** merged at `65a14a39e` · **Reviewed:** 2026-12-22 by Mistral Vibe
(at HEAD)

**Verdict:** clean, verified against the vendored LiveView 1.2.18 source. No new findings.

## What was verified

- `trackFiles` empties a `multiple` input but only `putPrivate`s a single input
  (`live_uploader.js`), so the chooser's trailing `change` re-finds the fed file on
  single inputs; the `fed` WeakSet check (captured after assignment, before dispatch)
  lets that event through, and LiveView's `prev-iteration` twin-skip discards it, with
  server-side ref dedup as backup.
- The remaining race candidates close: LiveView's form push is **synchronous** when no
  `phx-debounce` attribute is present (`dom.ts`; PhoenixKit's upload forms carry none),
  and the queue's `START_WAIT_MS` one-batch guard in `next()` blocks any second feed for
  6 s, so two feeds can never overlap inside a debounce window.
- Test 3's mixed-event double-queue (`upload_manager_single_pick.test.cjs`) is the
  deliberate `every`-not-`some` trade-off already recorded in the earlier review.
