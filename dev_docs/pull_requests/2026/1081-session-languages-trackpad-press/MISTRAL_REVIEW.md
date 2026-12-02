# PR #1081 — Fix the account menu's language submenu on an iPad with a trackpad

**Author:** timujinne · **State:** merged at `61dc0ebcd` · **Reviewed:** 2026-12-02 by Mistral Vibe

**Verdict:** the state machine is sound; every exit from the press hold is covered
(click, `pointercancel`, the 700 ms timer, `close()`), and the preview/pinned
distinction behaves as before for mouse-only and touch-only input. One small
gap fixed here: a mouse's own `pointerup` could start the held press's wait
(finding 1). Verified with `node --test test/js/*.cjs`: 1118 passed, 0 failed
(14 in `session_languages.test.cjs`, including the new one). Not checked: a real
iPad/WebKit — the event sequence is the PR's report.

## Checked, fine

- **The hold covers the Safari sequence.** Touch down → up → leave, then the
  hovering mouse's leave, then the click last: neither leave closes the preview
  while `pressed` is set; the click clears the hold and closes on a language.
- **Touch only:** no mouse `pointerenter`, so no preview; the hold has nothing to
  keep and `endPress` closes only when a preview existed and the mouse left.
- **Mouse only:** its `pointerdown` is ignored, so a press dragged off the row
  still closes on leave; `close()` clears the timer before its early return, so a
  disconnected element leaves no timer behind.
- **Re-entry resets `mouseLeft`**, so the timer does not close a panel the pointer
  is over again; the pinned panel (`preview == false`) is never closed by a
  click-less press.
- **One definition:** behind `PhoenixKitInitialized` and `customElements.get`, so a
  second bundle load adds no second listener set.
- **Markup contract holds:** `account_menu.ex` renders `details > summary + div`,
  matching the `details` / `panel` getters (`lastElementChild`).

## Findings

### 1. IMPROVEMENT - MEDIUM (fixed) — `pointerup` started the wait for any pointer

`pointerdown` ignored a mouse's press, but `pointerup` started the 700 ms timer
for any `pointerup` while `pressed` was set — on a device with a finger and a
mouse at once, the mouse's lift started the held touch's wait early, and the
preview could close before the touch's click arrived. Now `pointerup` returns
early for `pointerType === "mouse"`, mirroring `pointerdown`: only the held
press's own lift starts the wait. A press whose down and up report different
types simply gets no hold — the pre-PR behavior for that press. Locked by the new
test "a mouse's own lift does not start the held press's wait"
(`test/js/session_languages.test.cjs`).

### 2. NITPICK — a press that ends with neither `pointerup` nor `pointercancel` keeps the hold

`pressed` stays set until the next click or `close()`; a mouse leaving meanwhile
only sets `mouseLeft`, which nothing reads without the timer. Touch pointers are
captured by their target, so the browser should always deliver one of the two.
Left as is.
