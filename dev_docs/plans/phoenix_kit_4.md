# PhoenixKit 4

**Status:** plan, not started. Everything here is held for the 4.0 major, by decision (2026-12-30): core is not slimmed in 3.x.

**Contents**
1. Module versions move to 4.x
2. Slimming core: what leaves and where it goes
3. Order of work
4. Other cleanup for the major

The slimming inventory was read against `upstream/main` `c0d5114d9` and every module's `upstream/main` on 2026-12-30. Re-check each item before acting on it: callers move.

## 1. Module versions move to 4.x

With 4.0, every `phoenix_kit_*` package's version starts with `4`, so a version says which core it belongs with: `phoenix_kit_billing 4.x` runs on `phoenix_kit 4.x`.

- **What the major means for a module:** it supports core 4.x, nothing about the module's own maturity. A module keeps its own minor and patch numbers after that (`4.0.0`, `4.1.0`, `4.1.3`…). They need not move in lockstep with core's minors.
- **Pins:** modules pin core as `">= 4.0.0 and < 5.0.0"`, and each other the same way (`phoenix_kit_ai`, `phoenix_kit_comments`, …). That replaces today's mix of `~> 0.27`-style pins.
- **Jumping from 0.x to 4.0.0 is fine on Hex:** semver only orders versions. A host on `~> 0.24` pins will not pick up 4.0.0 by itself, which is what we want: moving to 4 is a deliberate `mix.exs` change.
- **Release order:** core 4.0.0 first, then the modules in dependency order (AI before Publishing, Comments before Posts, and so on; `modules.md` has the graph). A module whose 4.0.0 is not out yet keeps working only against core 3.x, so publish them close together. Announce the set as one release.
- **Upgrade note for hosts:** bump `phoenix_kit` and every `phoenix_kit_*` dep to `~> 4.0` together, run `mix deps.get` and `mix phoenix_kit.update --yes`, then check `mix phoenix_kit.status`. Sites below the 4.0 migration floor go through the bridge release first (the last 3.x).
- **Open:** whether standalone libraries (`phoenix_live_gantt`, `phoenix_live_calendar`, `phoenix_live_flow`) follow. They don't depend on core, so the suggestion is no.

## 2. Slimming core: what leaves and where it goes

### Becomes a new module

| Area | Size | Why it can go | What stays in core | Cost |
|---|---|---|---|---|
| **Media library UI** → `phoenix_kit_media` | ~1.7 MB of web code and assets, plus about 920 msgids × 12 locales, plus the fresco/etcher/tessera/vix/wavesurfer/panzoom deps | The MediaBrowser app, canvas viewer, image editor, annotations, libraries, offline folders and media pages are a product of their own. Most sites only need to upload and pick a file. | The storage backend (buckets, files, variants, upload), `MediaSelectorModal` (15 modules use it), `MediaBrowser.Embed` and file serving | **L, major.** It needs a module migration chain that takes over the existing tables, and a decision on annotations, which call Comments directly. Photos, Projects, Comments, Locations and Posts would then depend on it. |
| **The API platform** → `phoenix_kit_api` | ~1.2 MB | MCP server, OAuth authorization server, API keys, approvals, flows and OpenAPI. Most sites never expose an API. | The `Tool`/`Registry`/`Problem` contract (7 modules register API tools) and the generic utilities (LogSafe, BodyGuard, CIDR, RequestContext) | **L, major.** Auth, passkeys, the endpoint, the mailer, admin tabs and Telegram linking reach into it. Plan it now, do it later. |

### Moves into a module that already exists

| Area | Goes to | Evidence | Cost |
|---|---|---|---|
| **AI vendor definitions and validators**: openai, anthropic, openrouter, mistral, deepseek, xai, zai, elevenlabs, bedrock (`integrations/providers.ex` ~23 KB, `validators.ex`) | **phoenix_kit_ai** | Only AI uses them, plus one OpenAI line in web_analytics. The `integration_providers/0` callback already exists. It also removes ~280 msgids from core. | **S–M, no migration.** Cleanest first move. |
| **SES event pipeline**: `AWS.InfrastructureSetup`, `AWS.SESv2`, setup-script state; the `email_*` / `sqs_*` / `aws_sqs_*` setting defaults; the email-only UI (`email_status_badge`, `email_activity_badges`, the EmailCharts hook and vendored **Chart.js**, 208 KB) | **phoenix_kit_emails** | The only `run/1` caller is emails. These are the only users of `ex_aws_sqs` / `ex_aws_sns`, so both deps leave core. The only `new Chart(` in core is EmailCharts. | **M.** Emails ships its copy first. This also settles AGENTS.md's open "two charting stories" question: Chart.js leaves, `Core.Chart` stays. One risk: `phoenix_kit.js:980` advertises `window.Chart` to hosts. |
| **Crawlers**: robots.txt, llms.txt, bot toggles, verification tags, `CrawlerBlocker` and its settings page; the **frozen sitemap copy** with its XSL/CSS assets and ~109 msgids; the unused DataForSEO/SerpAPI providers | **phoenix_kit_seo** | SEO already aliases `PhoenixKit.Modules.Crawlers`. The sitemap is already frozen in core until removal. | **M.** Crawlers needs route forwarding like the sitemap's. The sitemap removal is breaking for sites without SEO, so it waits for the major. The `noindex` staging switch and `ProbeBlock` (scanner blocking, which is security) **stay in core**. |
| **Page-builder blocks** (`lib/modules/shared`: CTA, Headline, Subheadline, Video, RenderCache) | **phoenix_kit_publishing** | Core never calls them; only Publishing does. Image/ImageSet stay with storage. | S–M |
| **Module routes hard-coded in `integration.ex`**: 46 references to Ecommerce (shop session pipeline, shop routes, `/dashboard/orders`), Billing and Customer Support user routes (each twice, once per locale scope), `PhoenixKitPublishing.RouterDispatch`, Catalogue's `/_pdfjs` | **each module's own `route_module/0`** | This is the clearest break of "core never references modules". The mechanism to replace it already exists. | **S–M, no migration.** The modules release their routes first. |
| **Other module glue in core**: `comments_forwarding.ex`, `PdfViewerController`, the Ecommerce cart merge in `users/auth.ex`, the CRM and Comments panels in user details; also `annotations.ex` → Comments, `storage/stacks.ex` → Photos.Timeline, `country_data.ex` → Billing.IbanData, `dashboard/registry.ex` → Entities.Events, Posts references in `resource_links.ex` and the scheduled-jobs worker | **comments, catalogue, ecommerce, crm, photos, billing, entities, posts** | Core reaching into named modules. | S each. Some need a small core callback in place of the direct call. |
| **Single-user components**: PeoplePicker (41 KB) → Projects; PreviewCard → Catalogue; `Utils.HeroIcons` → Entities | **projects, catalogue, entities** | Each has exactly one consumer. | S each |
| **Billing leftovers**: IBAN, SWIFT and tax-id validators in `CountryData`; `billing_*` secret keys hard-coded in core's restricted settings list; `"billing_invoice"` in `mailer.ex`; the bank-details half of Settings → Organization | **phoenix_kit_billing** (with a small "my secret keys" module callback) | Only Billing reads them. | S–M |
| **Organization account links** ("Acme is a client of Borealis") and the relationship types that grant no access | **phoenix_kit_crm** | CRM is the natural home. *Acting for* an organization stays: Scope, sessions, auth and API keys depend on it (25 references). | M: needs a hand-over of `phoenix_kit_account_links`. The feature is off by default. |

### Delete (dead, nothing calls it in any repo)

- `lib/modules/billing` (BillingTabs).
- Phoenix 1.7 compatibility: `mix phoenix_kit.modernize_layouts`, `Utils.PhoenixVersion` and its legacy branch. Core requires Phoenix ~> 1.8.17.
- About 45 KB of dead components: PhotoGallery, OAuthCheckbox, OAuthUtils, MessageTagBadge, `context_menu_link`, 39 of the 66 `icon_*` functions, and ~7 layout helpers.
- Five JS hooks with no caller: FadeOut, LanguageSwitcherSearch, PkFitHeight, PkCheckboxIndeterminate, MediaImageZoom. Check by hand for hook names built at runtime first.
- `oauth_apple_private_key` (Apple sign-in was removed).
- Unused deps: `yaml_elixir` and `tigris_regions` (no references); `nimble_csv` and `websockex` (no core reference, and the modules that need them declare their own).
- **Shipped to Hex by mistake:** 205 KB of READMEs inside `lib/`, the `release_check` task, and the test-only `Conformance.ComponentAssigns`.
- Already scheduled for 4.0: the console hand-over shim.

Dead *components* are technically public API (they're imported into every LiveView), so remove them in a major.

### Stays in core

Auth (passwords, magic link, passkeys, QR login), users, roles and permissions, organizations (acting for), the admin dashboard and tab registry, settings, cache, config, the module system (`module.ex`, `module_registry.ex`), the migration chain, jobs, the rate limiter (12 modules use it), activity (26 modules), notifications, mentions (4 independent modules), the mailer and send profiles (used by Emails and Newsletters, which don't depend on each other), integrations minus the AI and SEO providers, the basic AWS pieces the mailer sends through, the storage backend (22 modules), languages (13 modules), website access with maintenance and noindex, handoff, geolocation, annotations' model, ScheduledJobs (small and generic), AuditLog (best folded into Activity), the shared UI kit (each piece used by 10 to 33 modules), and the test fixtures modules import.

---

## 3. Order of work

| # | Step | Size | Major version? |
|---|---|---|---|
| 1 | Delete the dead code, deps and mis-shipped files above (non-API parts now, dead components at the major) | S | partly |
| 2 | AI vendor definitions → phoenix_kit_ai | S–M | no |
| 3 | Module routes out of `integration.ex` → each module's `route_module/0` | S–M | no (modules release first) |
| 4 | Single-user components and module glue → their modules | S each | no |
| 5 | SES pipeline, email settings and email UI incl. Chart.js → phoenix_kit_emails; drop `ex_aws_sqs`/`ex_aws_sns` | M | no (emails releases first) |
| 6 | Page-builder blocks → publishing; billing leftovers → billing | S–M | no |
| 7 | Crawlers → seo; remove the frozen sitemap | M | **yes** for the sitemap removal |
| 8 | Account links → crm | M | table hand-over |
| 9 | `phoenix_kit_media` | L | **yes** |
| 10 | `phoenix_kit_api` | L | **yes** |

All of it is held for 4.0, by decision. Steps 1–6 don't strictly need a major (module side first, then core), so they can land early in the 4.0 cycle; 7, 9 and 10 break existing hosts and must land in 4.0 itself, alongside the migration floor bump. One PR per theme.

## 4. Other cleanup for the major

- **Gettext (14 MB):** about 6 MB is `#:` source-reference lines repeated in every locale's `.po`. Keeping them only in `default.pot` would halve the catalogues and remove most of the noise in translation diffs. That changes the extract/merge workflow. No msgid is stale.
- **Migrations:** the floor is V225, so V136–V224 (90 files, ~480 KB) only run on fresh installs, and a new baseline could retire them. `ExpectedSchema` is the largest file in core (2.96 MB), and ~40% of it describes module tables. Moving each module's slice into its own `expected_schema/0` would shrink it.
- **Oversized files to split:** `storage.ex` (348 KB), `auth.ex` (192 KB), `doctor.ex` (156 KB, 53 sitemap mentions that leave with the sitemap).
- **Duplication the other way:** about 11 modules copy the migration-version reader, and several of the copies answer `0` on error, which can produce a migration whose rollback drops a populated table. A shared reader in core fixes that (in the module report).
