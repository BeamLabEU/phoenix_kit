# PR #1161: Add localized month/weekday names, strftime, for_viewer, locale numbers and a live time_ago

**Author:** mdon
**Reviewer:** Claude
**Date:** 2026-12-30
**Reviewed at:** 95bac46f9, merged onto `main` at 070e06394 together with #1162, #1163 and #1164
**Verdict:** merged with the fixes below

## BUG - HIGH: a date field stopped accepting its own text (fixed)

`format_date/2` now writes the month of `"F j, Y"` in the page's language, and `<.date_input>` uses it for the visible text. The `PkDateInput` hook parsed and wrote English month names only. On a site with the "Month Day, Year" format and a translated page:

- the field showed "Jaanuar 15, 2024", and "Jaanuar 16, 2024" was rejected, with a hint ("Expected Jaanuar 15, 2024") that asked for what it refused;
- a date picked in the calendar was written in English, next to translated ones;
- the date part of `<.datetime_input>` has the same field.

Fixed: with that format the component sends the page's twelve names (`data-months`), and the hook writes and reads them. It takes a full name, or a prefix of three letters or more that only one month has; English is still read. Tests in `date_input.test.cjs` (every month in Estonian and Chinese is read back) and `date_input_test.exs`.

The other mirror of the format, Publishing's `locale_strftime`, has its own month names and does not go through this function.

## IMPROVEMENT - MEDIUM: `<.time_ago live>` and an underscored locale (fixed)

Gettext may name a locale `pt_BR`. `Intl` throws on the underscore, and the hook then wrote English on a translated page. The component now sends `pt-BR`, as `date_input` does.

## NITPICK, not changed

- The live text ("5 min. ago") is worded differently from the server's ("5m ago"), so it changes once when the hook mounts.
- `Number.separators/1` gives every language it does not list a no-break space and a comma. That is wrong for a few (Swiss German, Welsh, Swahili), none of them shipped by core.
- Month names are nominative inside a date (Russian "Январь 15, 2024"); the PR says so.

## Checked

- `format_time/2` with `H:i:s`: the callers that passed it wanted the seconds.
- `for_viewer/3` picks the zone as `TimeZone.for_viewer/1` does, through the cache.
- `Multilang`'s internal callers keep their answers, `nil` codes included.
- All ten locales have all names; none are fuzzy.

## Verification

See #1164's review: the four PRs were tested together.
