# PR #1119: Add IP2Location.io as a geolocation provider

**Author:** kim-ip2location (works at IP2Location, and says so) · **State:** open · **Reviewed:** 2026-12-26 by Claude, at `dc60c9292`

**Verdict:** the code is good to merge. The documentation should first (or right after the
merge) say what the service's terms ask of a site: finding 1. The provider is opt-in and the
defaults are unchanged. Nothing was changed on the contributor's branch.

**Decision, 2026-12-26: not merged.** The maintainer prefers that vendors publish their own
package; core now takes a provider module (`PhoenixKit.Geolocation.Provider`,
`guides/geolocation-providers.md`), and #1117's InternetData provider was taken out for the
same reason.

## What was checked

- Merges cleanly onto `main` (`3d5fbf3c5`), together with #1120. On that merge the full
  suite has two failures, both also on plain `main` (see the #1120 review); format,
  credo --strict and dialyzer pass.
- The live service, without a key: `8.8.8.8` and `2001:4860:4860::8888` answer 200 with
  "US", California, Mountain View. `10.0.0.1`, `192.0.2.1`, `240.0.0.1`, `100.64.0.1` and
  `fc00::1` answer 200 with every place field `null`, which the code treats as an error, so
  the next provider is asked.
- The service documents the Bearer header as the recommended way to send the key. It keeps
  the key out of the URL and out of this module's log lines.
- Documented errors (401 invalid key, 429 quota) are not 200, so they fall through to the
  next provider through the shared `HTTP <status>` branch.
- All places that list providers are updated: `@known_providers`, `provider_name/1`,
  `lookup_with/2`. The settings page reads `provider_names/0`, so it needs no change.
- Not checked: an answer with a key.

## Findings

### 1. IMPROVEMENT - MEDIUM: the service's terms are not mentioned, and one does not fit how the kit uses the answer
Read on ip2location.io on 2026-12-26:

- **Attribution.** The pricing page requires a "visible and prominent" statement with a link
  from anyone on the free plan or the keyless API; paid plans need none. The kit shows no
  such statement, so a site that only follows the moduledoc is out of terms.
- **Storage.** The terms of service say cached data "must not be retained for more than
  thirty (30) consecutive calendar days". `Auth.register_user_with_geolocation/3` stores the
  country, region and city on the user row for good. Whether a stored sign-up location counts
  as "cached Data" is for IP2Location to say; the contributor works there and can answer.

This does not block an opt-in provider, but the moduledoc should state the attribution rule,
and the storage question should be put to the contributor.

### 2. NITPICK: the keyless limit is missing from the moduledoc
The PR description has it (1,000 queries a day); the moduledoc says only that a key raises
the limit. It belongs there, with the advice to name a second provider, as for
`:internetdata`.

### 3. NITPICK: `ip2location_auth/0` repeats `internetdata_auth/0`
Only the config key differs. One `bearer_auth(config_key)` would do for both.
