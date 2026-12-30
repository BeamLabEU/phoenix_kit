# Notes on the PhoenixKit 4 plan

**Plan:** [2026-12-30-phoenix-kit-4.md](2026-12-30-phoenix-kit-4.md) (proposed in #1158)

**Author:** mdon
**Reviewer:** Claude
**Date:** 2026-12-30
**Reviewed at:** 5d1406bb (open), merged onto `main` at 8efbd65ed
**Status:** the plan is corrected as below; the plan itself is reviewed in January-February 2027. Check these claims again then, because the code will have moved.

Documents only. The plan will be used as a list of what to delete and move, so its claims were checked by search against `lib/` and the assets of core and the `lib/` and `priv/static` of every `phoenix_kit_*` checkout beside it. Host applications were not searched, except where named.

The direction (every module at 4.x, what leaves core) is not judged here. It is left for the review in January-February 2027.

All corrections are made in the plan itself, in the commit that first added these notes.

## BUG - HIGH: two things on the delete list are in use

- **`PhotoGallery`**: Books' gallery page renders it (`gallery_live.ex:709`, and `PhotoGallery.open/2` at 368).
- **`PkFitHeight`**: Inbox's compose form puts it on the "+" menu with `phx-hook={@fit_height && "PkFitHeight"}`. The plan did warn about names built at runtime.

Taken off the list. The other hooks and components on it, and 39 of the 66 icons, have no caller in any package.

## BUG - MEDIUM: `RenderCache` cannot move to Publishing

Core's `Image` component calls `RenderCache.lookup/2`, and the plan keeps `Image` in core. Core would depend on Publishing. It stays; the four blocks can go.

## BUG - MEDIUM: the media split does not hold as drawn

- `MediaBrowser.Embed` was to stay while `MediaBrowser` leaves. It is only the `use` line of a page that renders the browser.
- `MediaSelectorModal`, which stays, calls `MediaBrowser.describe_upload_failure/1`; `MediaGallery` uses `MediaBrowser.Removal` and `RemovalModal`.
- The dependents were wrong. Warehouse, Books and Open Graph render the browser; Photos and Projects use the canvas viewer. Posts and Locations use only `MediaGallery`, which the plan does not place (recorded as open). Comments uses none of them.
- "Takes over the existing tables" does not say which. Files, folders, buckets and libraries belong to the storage backend, which stays. Recorded as open, with the deps that storage itself names.

## BUG - MEDIUM: the order of work contradicts itself

"Held for 4.0", yet dead code goes "now" and modules "release first". A module that ships its copy while core 3.x still has the same code gives two copies of a route, or of a module if the name is kept. With every pin at `>= 4.0.0` there is no such overlap, and part 1 already publishes core first. The plan now says that, and that steps 2-6 wait on a branch while 3.x releases are still cut from `main`.

Removing hooks and unused deps is marked as a major change too: a host can use a hook, or lean on a dep it never declared.

## IMPROVEMENT - MEDIUM: smaller claims corrected

- **Tax-id validator and label:** they check the company's VAT number on Settings -> Organization, the half that stays. The IBAN and SWIFT validators are called by core's page, not by Billing, so they leave with the bank details.
- **Account links:** `users/auth.ex` refuses to turn an organization with a live link into a person, so CRM would need a callback. WoodMatrix asked for the feature; ask before it needs CRM.
- **AI providers:** a host that uses such a connection without the AI module loses it. Added to the upgrade note.
- **Table hand-overs** follow `ModuleOwnedTables` and the table ownership plan; now linked.

## NITPICK

- The file had no date in its name (`dev_docs/README.md`). Now `2026-12-30-phoenix-kit-4.md`.
- It pointed to `modules.md` and "the module report", which are not in the repository, and to a "two charting stories" question that is not in `AGENTS.md`.
- Counts: 10 locales, not 12; about 5 MB of `#:` lines, not 6; 89 files and about 390 KB for V136-V224; PreviewCard is also shown by hello_world.

## Checked, correct

Upgrade floor V225; the `EmailCharts` hook as the only `new Chart(`; `ExAws.SQS`/`SNS` used only by the SES setup and Emails; DataForSEO/SerpAPI unused; no reference to `yaml_elixir`, `tigris_regions`, `nimble_csv` or `websockex` in core, and the modules that use them declare their own (AI reaches WebSockex through its `xai` dependency); BillingTabs dead; the file sizes; 203 KB of READMEs under `lib/`; 12 modules on the rate limiter.

Not checked: the ~1.7 MB, ~1.2 MB and per-area msgid figures.

## Verification

No code changed, so no test run or `mix precommit`.
