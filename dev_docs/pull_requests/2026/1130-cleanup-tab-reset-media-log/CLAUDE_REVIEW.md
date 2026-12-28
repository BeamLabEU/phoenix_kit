# PR #1130 — Fix the automatic cleanup tab, General's Reset and the media log's retention text

- **Author:** mdon
- **Reviewed head:** `2de84c3e7` (base `c78092a4d`, 3.14.1)
- **Reviewer:** Claude, 2026-12-28
- **Verdict:** good to merge with the follow-up fixes below. No blocker in the PR itself.

## Checked and correct

- The cleanup tab's links open the tabs that hold the switches.
- The three "Keep records for (days)" fields are editable, and an emptied or
  invalid number still cannot switch a deletion on or shorten it: Media keeps the
  previous whole number, Authorization writes the default for an empty field.
- The notifications row matches `Notifications.prune/1` (no read/unread filter) and
  the fallback in `Notifications.retention_days/0`.
- Reset no longer writes the sign-in, OAuth, email, webhook and crawler keys.
- The Sitemap card has no switch and the event is refused on the server too.
  `phoenix_kit_seo` 0.1.0 is on Hex, so "Install it" can be followed.
- Catalogues: 8 messages added, 2 removed, no other translation changed, none empty
  or fuzzy in the nine translated locales.

## Findings

### BUG - MEDIUM — A saved notification link was overwritten by any save on General (existed before the PR; fixed)

`notification_default_link` is a field of General but in neither `get_defaults/0`
nor the public keys, so the page never loaded it. It showed "/admin" over the
stored link, and saving any other field wrote "/admin". The page now reads the key.

### BUG - MEDIUM — Clearing the notification link never worked (existed before the PR; fixed)

The field's help says an empty value makes such notifications non-clickable. The key
was missing from `Setting`'s `@optional_settings`: with a stored row the empty value
became NULL, which reads as "/admin"; without one, the row was refused. Added to the
list.

### BUG - MEDIUM — Reset skipped the notification link (fixed)

The new dialog promises this page's settings, but the link was not in the reset keys.
The PR's test compared only keys that have a default, so it could not notice. The key
is now reset to "/admin", and the test compares the whole form with the reset list.

### IMPROVEMENT - MEDIUM — Reset wrote back old values of the Users page's keys (fixed)

The four carried keys came from the copy read at mount, so a Reset could undo a change
made on the Users page since, for example open registration again. They are now read
when Reset is pressed.

### NITPICK (fixed)

- The comment "Special cases with inter-module dependencies" had moved onto the
  sitemap clause.
- `Cleanup`'s moduledoc still said General's Reset covers all keys.

## Left as is

- **Save on General still posts the four Users page keys from the copy read at mount**
  (hidden fields), so it can undo a newer change there. This is older than the PR and
  belongs to the shared settings form, which requires those keys.
- **A site without `phoenix_kit_seo` can no longer switch core's sitemap on or off in
  the admin.** That is the intent of the freeze; the release notes should say it.
