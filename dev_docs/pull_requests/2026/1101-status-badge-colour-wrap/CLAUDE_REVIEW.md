# PR #1101 — status_badge: own colour and a one-line option

**Author:** timujinne · **State:** open, merged locally as `9ce5311b7` (PR head `277548341`, two commits) · **Reviewed:** 2026-12-10 onto `main` (`4fdff8580`)

**Verdict:** a sound, additive API. Existing calls render byte for byte as before. One footgun in
the new `color` attribute is fixed on top.

## What was checked and holds

- **Defaults unchanged.** With neither `color` nor `wrap`, the class list is
  `badge <mapped colour> badge-<size> h-auto <class>`, as before. The test checks it for every
  size.
- **Tailwind sees every class.** `whitespace-nowrap` and the four `badge-<size>` names are
  written out in full in `size_class/2`, and `size_class/1` is untouched for the other badges.
- **No injection.** `color` only ever lands in `class`, which HEEx escapes. A stored value can
  name a class but cannot break out of the attribute.
- **`""` counts as no colour.** That suits a value read from a form or the database.

## Findings

### IMPROVEMENT - MEDIUM — `color="info"` would silently colour nothing (fixed)

`status_badge`'s `color` takes a whole class (`"badge-info"`), while core's other `color`
attribute, `stat_card`'s, takes a bare daisyUI name (`"info"`). A caller who guessed from
`stat_card` would render `class="badge info …"`: no colour, no warning, and the mapping it
replaced is gone. For a status list a host edits in its settings, a bare name is also the
likelier stored value.

**Fix:** the nine daisyUI colour names (`neutral`, `primary`, `secondary`, `accent`, `info`,
`success`, `warning`, `error`, `ghost`) are read as their `badge-*` class, written out in full
for Tailwind. Anything else still passes through as given. Doc and a test added.

### NITPICK — The stored class must still be in the host's Tailwind sources

This is documented in the attribute's doc. Nothing core can do about it: the class is the
host's.
