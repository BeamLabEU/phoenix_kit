# PR #1173: Add in-date short month names, long time-ago, string language entries, money formatting

- **Author:** Max (mdon)
- **Reviewed:** 2027-01-01, head `4efc7c803`
- **Verdict:** good; two gaps fixed after the merge.

## Checked

- **`strftime/3`.** A `%b` after the day takes the in-date form and passes the day on, so
  what every existing `%B` writes is the same. `"%b %-d, %Y"` keeps the standalone name.
  An explicit `abbreviated_month_names:` still wins.
- **`ago/2` and `<.time_ago style>`.** The default is unchanged, with no new attribute in
  the markup. The hook reads `data-style` on every write, so a patch cannot leave it stale.
- **`language_entry/3`.** `:maps` goes through the same reader as before. The
  `_primary_language` marker is a string, and is refused by `:strings` and `:any` on the
  exact, base and sibling lookups.
- **`format_money/3`.** Trailing zeros, a rounded-away minus, a maximum below the minimum,
  `nil`, NaN and a blank locale.
- **Catalogs.** All nine translated locales have the 12 month names and every plural form
  of the three "ago" strings. Compared with main by message: none removed, none changed,
  no fuzzy entries.

## Findings

### BUG - MEDIUM: money in a currency with three decimals was rounded to two (fixed)

`format_money/3` knew the currencies without cents, and gave every other one two decimals.
The dinars and the Omani rial are divided into thousandths, so `1.234 KWD` was written as
`1.23`, an amount that is not the one stored. `BHD IQD JOD KWD LYD OMR TND` now default to
three; `decimals:` still overrides.

The currency table of `beamlab_countries` was not used for this: it follows the cash
convention and gives `HUF`, `IDR`, `COP`, `PKR` and others no decimals, which would round
real amounts of those away.

### IMPROVEMENT - MEDIUM: core's own short dates kept the heading form (fixed)

`short/1`, `short_with_year/1` and `format_short_datetime/1` always write the month inside
a date, but used the standalone name: ru "3 Май 2026", et "3. Okt", where the doc of
`short/1` itself says "3. okt". They are what the media browser, the activity page,
`date_nav` and `ago/2` from a week back show, so a page could read "3 мая" in one place and
"3 Май" in another. They now use `:short_in_date`. Only ru and et change; the other
languages have one form for both. The old Estonian test compared the output with
`short_month/1` and so could not see this; it now names the text.

### NITPICK: a paragraph of the `strftime/3` doc was not wrapped (fixed)

### NITPICK: signs that differ by country or are shared (not fixed)

- `¥` stands for both JPY and CNY, also on an English page that shows both.
- Only the base language counts, as in `separators/1`, so `pt-PT` gets the Brazilian
  `€ 1.234,50` and not `1 234,50 €`.

Both need a table by country, which the PR leaves out on purpose.

## Runs

See the end of the review of #1174: the two were run merged together.
