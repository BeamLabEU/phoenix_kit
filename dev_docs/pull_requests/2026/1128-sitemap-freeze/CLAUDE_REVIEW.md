# Review of PR #1128: core's sitemap frozen, stepping aside for phoenix_kit_seo

- **Author:** mdon
- **Reviewed:** 2026-12-27, head `504435e5d`, merged on top of #1127
- **Part of:** the split of #1118 (`../1118-sitemap-storage-indexnow-console/CLAUDE_REVIEW.md`)
- **Reviewed with:** `phoenix_kit_seo` PR #1, the other half
- **Verdict:** merge. No bug found; one documentation gap, fixed here.

## What was checked

- **A site without the package** keeps its file-based sitemap, schedule and
  "Regenerate". Every other event of the settings page (all 16 of them) is in
  `@frozen_events` and refused on the server, so the disabled fieldsets are not the
  control. The switch on the Modules page still works.
- **A site with the package:** the sitemap routes, the worker, the rebuild request and
  the doctor go to `PhoenixKitSEO`; core's module leaves the registry, its settings
  route and its card on the Modules page. A core job queued before the upgrade is
  handed over and queues the package's own schedule, which is unique, so two
  schedules do not live on side by side. Publishing's `SitemapRefresh` uses core's
  worker and the same settings, so it needs no change.
- **Job time:** core's worker allows 50 minutes only while the package is installed;
  the Lifeline floor follows it in the installer and the doctor.
- **`/llms.txt`** answers 404 to an address the website gate stops, and what the gate
  lets through is `private, no-store`. The gate is read once first, so a later failed
  read cannot turn that answer public.

## Merge conflict

`lib/mix/tasks/phoenix_kit.update.ex`: the automatic-deletion and console notices
from the earlier parts of the split, against the sitemap notice. All are kept; `raise_module_failures!/1`
stays the last step, so a failed module still ends the task with an error after every
notice has been printed.

## Findings

### IMPROVEMENT - MEDIUM: the published docs did not say the sitemap had moved (fixed)

The settings page, `mix phoenix_kit.doctor` and `mix phoenix_kit.update` name
`phoenix_kit_seo`; the README and `lib/modules/sitemap/README.md`, both in the Hex
package, still described a working settings page. Both now say it.

## Left as they are

- Core's frozen sitemap is not behind the website password gate. That is what is
  released today, and the plan says so.
- M9 of the #1118 review (switching the sitemap on does not start its schedule until
  the next boot) is also in the released code and stays in the frozen copy.

## For the release

- Release core first, then `phoenix_kit_seo` with its `phoenix_kit` floor raised to
  that release. Until the package is on Hex, the notices name one that cannot be
  installed, so keep the two releases close together.
- CHANGELOG: sitemap frozen and its settings read-only; `/llms.txt` 404 behind the
  website gate; Lifeline `rescue_after` at or below 50 minutes is raised by the updater.

## Tests

354 test files (7,346 tests), 0 failures. Compile with warnings as errors, format,
credo, gettext and dialyzer pass. The package's suite passes against this core (251
tests, including the seven that need it).
