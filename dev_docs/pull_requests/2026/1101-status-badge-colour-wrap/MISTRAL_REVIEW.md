# PR #1101 — status_badge: own colour and a one-line option

**Author:** mdon · **State:** merged at `6e5f5899d` · **Reviewed:** 2026-12-22 by Mistral Vibe
(at HEAD)

**Verdict:** clean. The earlier review's finding (`color="info"` silently colouring
nothing) is fixed and tested; no new findings.

## What was verified

- `@named_badge_colors` + `color_class/2` (`badge.ex`) map the nine bare daisyUI names to
  their `badge-*` classes (written out in full for Tailwind); `""`/`nil` keep the status
  mapping; anything else passes through.
- `badge_test.exs` pins bare names, empty-string and multi-class passthrough, the
  per-size default class lists, and `wrap={false}` swapping `h-auto` for
  `whitespace-nowrap`.
- Defaults render byte-for-byte as before, and `color` only ever lands in `class`
  (HEEx-escaped).
