# PR #1105 — Edit pages named by their record, one-variant language names, in-app confirmations, site-zone date/time inputs and opening accordions

**Author:** mdon · **State:** open, merged locally as `92079fb36` (PR head `7c85ca2cf`, 30 commits) · **Reviewed:** 2026-12-11 onto `main` (`0b050b7e9`)

**Verdict:** good work, well tested where it is hard (the confirm dialog's replayed click, the
accordion's races with a patch, daylight-saving wall clocks). Three problems are fixed on top: a
confirmation that stopped being asked, a click in the dialog that closed the panel beneath it, and
a theme sync run once per theme on every admin page.

**Run on the merged tree with the follow-up:** `mix precommit` passes (1549 JS tests). On a scratch database the unit, web, module, users and
i18n suites: 16143 tests, 4 failures. One was the admin-layout snapshot, updated for the theme
fix; the other three were two 60 s timeouts and a cancelled query on a loaded machine, and all
pass run alone.

## What was checked and holds

- **The confirm dialog's second click.** The window capture listener stops the first click before
  LiveView, phoenix_html and any hook; the confirmed one is a real `click()` on the element that
  was pressed, so `phx-value-*`, `method="delete"` links and submit buttons behave as before. The
  signature check refuses to run when a patch changed what the element does while the question was
  open. LiveView resets its `clickStartedAtTarget` for a synthetic click (detail 0), so the
  confirmed click is not taken for a click-away.
- **Bulk actions.** The bulk hook's own `window.confirm` is kept only for
  `<html data-pk-native-confirm>`, where phoenix_html would skip its ask.
- **`page_heading` reset.** The hook runs before the page's own `handle_params`, skips the first
  call, and is attached once. Core's pages that set the heading in `mount/3` do not patch.
- **Language names.** `display_name/2` counts variants among the enabled languages (cached reads,
  no query). `LanguageSwitcher`'s public functions all still exist. With the multi-language switch
  off there are no enabled languages, so the one language shows without its region, as documented.
- **Site zone.** `site_time_zone/0` falls back to `"0"` for a value `TimeZone` cannot use, so what
  is shown and what is parsed agree. `TimeZone.shift/2` takes a non-UTC value to UTC before adding
  a legacy offset.
- **`<.datetime_input>`.** The parts' events stop at the field, so only the value element reaches
  LiveView; `wallToUtc` agrees with `TimeZone.from_wall/2` in both the gap and the overlap; the
  field works as a native input with no hook.
- **Auto-imports.** No module in the workspace defines `confirm_button` or `confirm_attrs`, so the
  new imports of `use PhoenixKitWeb` clash with nothing.

## Findings

### BUG - MEDIUM — A `<form data-confirm>` was submitted without asking (fixed)

`onConfirmClick` leaves a `<form>` alone, but `onLinkClick` stopped phoenix_html's
`phoenix.link.click` for **any** element carrying `data-confirm`. phoenix_html fires that event on
every ancestor of the click, the form included, so before the PR such a form asked through the
browser; after it nobody asked. No form in core or the workspace's modules carries the attribute,
so nothing shipped was exposed, but a host's could be, and a confirmation must not fail silently.

`onLinkClick` now skips a `<form>`, so the browser asks as it did. Test in `confirm.test.cjs`.

### BUG - MEDIUM — A click inside the dialog counted as a click away from the panel beneath (fixed)

The dialog is a child of `<body>` and its clicks reached `window`, where LiveView runs
`phx-click-away` for every visible element that does not contain the click. Cancel and the confirm
button escaped by luck (the dialog is gone by then, and LiveView skips a click-away that started on
an invisible element). A click on the question's text did not: it closed the host modal or panel
the trigger sits in, and with it the trigger.

The dialog stops its clicks. Test in `confirm.test.cjs`.

### IMPROVEMENT - MEDIUM — The phone menu's theme list synced every picker once per theme (fixed)

Each button of `theme_menu_item/1` dispatched `phoenix_kit:theme-sync` on mount. One sync rewrites
`data-theme` on the document and walks every theme option on the page. With all themes offered that
was 38 full syncs, each over twice as many options, on every admin page, desktop included (the entry is
`sm:hidden`, not absent). The `<details>` now asks once. The component test counts it.

### NITPICK — A host with its own `data-confirm` dialog now asks twice (not fixed)

A host that replaced the browser's box the documented phoenix_html way (a `phoenix.link.click`
listener on `document.body`) sees the kit's dialog and then its own: the body listener runs before
the kit's document one. `<html data-pk-native-confirm>` is the way out. Say so in the release's
CHANGELOG entry.

### NITPICK — "Revoke all" comes first in the session menus (not fixed)

The new rule ("the destructive item last, after a divider") and the menu disagree: the red "Revoke
all" is above the divider and "Revoke" below it. Both are destructive; the order reads as deliberate.

### NITPICK — A missing language code still raises in `build_dialect_list/1` (not fixed)

The list now filters on `is_binary(lang["dialect"])`, but after the map, where
`get_language_flag/1` has already refused a `nil`. The same input raised before the PR.

## Merge notes

Conflicted with #1106 in the size-budget test and the components guide; both sides kept, the
budget of `phoenix_kit.js` is 492 KiB for the two together. Gettext references refreshed: five
strings the PR stopped using are gone, nothing new or fuzzy.
