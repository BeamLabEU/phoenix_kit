# PR #1081 — Fix the account menu's language submenu on an iPad with a trackpad

**Author:** timujinne · **State:** open · **Reviewed:** 2026-12-02 at `0bf4697e9` (base `01df96dcd`)

**Verdict:** sound, can merge as it is. No bug found; two nitpicks, neither needs a change.

Run in a scratch worktree with #1081, #1082 and #1083 merged onto main `8ab6d745c` (the merge
with the paste-to-upload commit, which also touches `phoenix_kit.js`, is clean):
`node --test test/js/*.cjs`, 1117 passed, 0 failed. The PR's test file run against main's
bundle fails in 4 of its 13 tests (the recorded iPad sequence among them), so the tests do hold
the fix. Not checked here: a real iPad or WebKit; the PR reports both.

## Checked, fine

- **Every exit from the hold is covered.** `pressed` is cleared by the click, by
  `pointercancel` (a press that turns into a scroll), by the 700 ms timer after the lift, and by
  `close()`. `close()` clears the timer before its early return, so a disconnected element
  leaves no timer behind.
- **Touch only (no trackpad).** A touch `pointerenter` opens no preview, so the hold has nothing
  to keep: `endPress` closes only when `preview` is set and the mouse left during the press.
  A tap on the row and a tap on a language behave as before.
- **A real mouse.** Its `pointerdown` is ignored, so a press dragged off the row closes the
  preview on leave, as before.
- **Pinned panel.** A click on the row of a previewed panel sets `preview = false`; a later press
  with no click then closes nothing (`closePreview` asks `preview`).
- **The mouse that comes back.** `pointerenter` resets `mouseLeft`, so the timer does not close a
  panel the pointer is over again (commit 4, tested).
- **One definition.** The element is defined behind `PhoenixKitInitialized` and
  `customElements.get`, so a second load of the bundle adds no second set of listeners.

## Findings

### 1. NITPICK — a press with no `pointerup` and no `pointercancel` keeps the hold

The timer starts at `pointerup`. If a non-mouse press ends with neither event reaching the
element, `pressed` stays set and a mouse leaving the row no longer closes the preview, until the
next click on the element or the next `close()` (a press elsewhere on the page closes the panel
through `closeOutside`). Touch pointers are captured by their target, so the browser should
always send one of the two; no change proposed.

### 2. NITPICK — `pointerup` does not ask the pointer type

Any `pointerup` starts the timer while `pressed` is set, a mouse's included. On a device with a
finger and a mouse at once that can start the 700 ms earlier than the finger's own lift. The
effect is a preview closing slightly early in a case nobody will produce by accident. Left as it is.
