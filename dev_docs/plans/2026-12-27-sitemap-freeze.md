# Freezing core's sitemap while it moves to phoenix_kit_seo

Part of the #1118 split. The boss asked for the sitemap work of #1118 (storage in
the database, a local copy per server, IndexNow) to leave core and go into the
`phoenix_kit_seo` module. This is core's half: core keeps the sitemap it has
released, unchanged, and steps aside once the module is installed. The module's half
is BeamLabEU/phoenix_kit_seo's first PR.

## What a site sees

**Upgrading core without the SEO module.** Nothing is lost. The released, file-based
sitemap keeps working exactly as before: `/sitemap.xml` and the other files are
generated and served with the site's current settings, and its scheduled rebuild
keeps running as configured. What changes:

- Settings → Sitemap is read-only. A notice says the sitemap has moved to the SEO
  module and to install `phoenix_kit_seo` to change the settings or get new
  features. The current settings are shown with every control disabled, with links
  to `/sitemap.xml` and `/sitemap.html`. Every event that would change a setting is
  refused on the server too, whatever a client sends.
- "Regenerate All" still works. It queues the same job the schedule runs,
  with the same settings, and it is the only way an admin can refresh the sitemap
  after a content change without waiting for the schedule. "Clear All Sitemaps" and
  "Preview" are refused: the first empties the served files, and the second runs a
  whole build inside the admin's page process.
- `mix phoenix_kit.update` and `mix phoenix_kit.doctor` say, when the sitemap is on:
  the sitemap has moved to `phoenix_kit_seo`, core keeps serving it as it is, and
  `{:phoenix_kit_seo, "~> 0.1"}` is the dependency to add.

**Adding the SEO module.** Core steps aside completely. The module is
`PhoenixKitSEO`, found by `PhoenixKit.Modules.Sitemap.seo_module/0`: loaded, and
exporting `sitemap_controller/0`.

| Core part | With phoenix_kit_seo installed |
|---|---|
| Sitemap routes (`/sitemap.xml`, `/sitemap.html`, `/sitemaps/:filename`, `/sitemap.xsl`, the two stylesheet paths), at the root and under the prefix | Same paths, dispatched to `PhoenixKitSEO.sitemap_controller/0`. The router recompiles when the package is added or removed (it hashes the discovered modules). |
| IndexNow key file | `/indexnow-<key>.txt` is declared in the `:sitemap` group, only while the module is installed. |
| `PhoenixKit.Modules.Sitemap` in the module registry | Left out: no duplicate `"sitemap"` key, no core children, no boot-time schedule, no core settings tab. The module registers the same module key, permission key and setting keys, so a site's configuration carries over untouched. |
| Settings → Sitemap route | Not declared by core. The module's settings tab declares the same path. |
| The Modules page's hard-coded Sitemap card | Not drawn. The module gets the generic card of an installed module. |
| `SchedulerWorker.perform/1` | Hands the job to `PhoenixKitSEO.sitemap_perform/1`. Jobs queued before the upgrade, and Publishing's `SitemapRefresh` (which inserts core's worker), reach the module's rebuild. |
| `Generator.invalidate_and_regenerate/0` (Crawlers' noindex switches) | Calls `PhoenixKitSEO.sitemap_rebuild/0`. |
| The doctor's "Sitemap Discoverability" check | Keeps the route, robots.txt and `site_url` checks (core still owns the routing), and adds `PhoenixKitSEO.sitemap_doctor_findings/1`: what the module has published, from its own tables. A raising call is a warning, not a crashed doctor. |

These four functions are the whole contract. They are plain functions on the
module's top module, so core needs no dependency on the package.

Core's sitemap code is not removed in this release. Sites move at their own pace,
and core keeps serving every site that has not. Full removal comes in a later
release, once sites have moved; until then the frozen code receives no features.

## Why the routes stay core's

The sitemap files live at the site root, and `phoenix_kit_routes(root: ...)`
decides which root files the kit declares. A module's `route_module/0` only adds
routes under the kit prefix. So core keeps declaring the paths, with the same
`root:` groups, and only the controller changes. That also means there are never
two declarations of one path, whichever order the host and the module are upgraded
in, as long as core is upgraded first.

## Where the held core-side edits of #1118 went

| #1118 commit | Where | Why |
|---|---|---|
| `80efebfa2` `integration.ex`: `metadata: %{sitemap: false}` on the OAuth authorize, access, access status, push install, service worker and manifest routes | **This PR** | Core router metadata. Core's frozen router discovery already honours the tag, so it fixes the frozen sitemap listing those routes too, and the SEO module reads the same tag. The router-discovery half of that commit (the admin `on_mount` hook, the v1 API pipeline) is in the SEO module's own discovery source. |
| `9da36d32d` `integration.ex`: `/indexnow-:key` | **This PR**, only with the module installed | The key file has to be at the site root, which only core's macro can declare. Dispatched to the module's controller; core's frozen controller has no IndexNow. |
| `26bc786d0` Lifeline floor 30 → 50 minutes | **This PR** | The installer and the doctor judge the host's Lifeline `rescue_after` against the longest job a PhoenixKit package ships. That is now the SEO module's sitemap build (50 minutes; core's own longest is still `Storage.Jobs.Reconcile` at 30). The comments say so. |
| `a5c195d98` password gate | Split | Its core, non-sitemap half is here: `/llms.txt` answers 404 to a client the website gate stops, and every llms.txt the gate lets through is `private, no-store` (the reasoning of the review's L8: a shared cache would hand an allowed address's copy to anyone). The Website access page's note says what holds with and without the module. The sitemap half (404 behind the gate, no IndexNow while it is on) is in the SEO module. **Core's frozen sitemap controller is not gated**: that is released behaviour, and the module is where the sitemap gets fixes. |
| `d6eb61674` llms.txt preview with the host's sections | **This PR** | Crawlers code, not sitemap code. |
| `672e09fed`, `956dca069`, `9943fef07`, `f3fd1385a`, `a571de593` doctor: the published generation, its tables, the IndexNow route | **SEO module**, through `sitemap_doctor_findings/1` | They read the module's tables. |

## llms.txt

llms.txt belongs to the Crawlers module, not the sitemap, so it is not frozen. It
stays in core and keeps getting fixes (the two above).

## The review of #1118

No sitemap finding (H1, H2, M7, M8, M9, L7, L8) is fixed in core: they are in code
that moved, and each is fixed, with a test that fails without it, in the
phoenix_kit_seo PR. Core's frozen copy is the released code, which those findings
were not about (H1, M7, M8, L7 and L8 describe the new storage design; M9 is also
on the released code, and stays as released here, because the module is where the
sitemap is fixed).

## Order

1. This PR merges and core is released.
2. phoenix_kit_seo is released after it, with its `phoenix_kit` floor raised to that
   release. Against an older core, both would serve the sitemap settings page and
   core would keep the routes, so the module must not be installed on one.
