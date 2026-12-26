# PR #1117: Add InternetData as a geolocation provider

**Author:** UmanShahzad (runs InternetData, and says so) · **State:** merged at `707976e43` · **Reviewed:** 2026-12-23 by Claude, at `5ec79a957`

**Verdict:** good; merged on 2026-12-24 and the four findings dealt with on `main` after it. The provider is opt-in, the
defaults are unchanged, and a test pins that it is not asked by default. Nothing was
changed on the contributor's branch.

**After the merge:** (1) the link is plain; (2) neither the site nor the response headers
show a limit, so the moduledoc says to ask the service and to name a second provider;
(3) a blank part of any provider's answer is stored as `nil`; (4) the settings page names the
configured services through `Geolocation.provider_names/0`, in all locales, with the scheme shown
for the plain-HTTP one. Tests cover 3 and 4.

**2026-12-26: taken out of core again, before any release had it.** Core takes no
vendor's service any more; a site names its own module or a package's
(`PhoenixKit.Geolocation.Provider`, `guides/geolocation-providers.md`). The blank-part rule
and the settings page's service names stay.

## What was checked

- Merges cleanly onto `main`; its test file passes there (6 tests, 0 failures).
- The live service, without a key: `8.8.8.8` and `2001:4860:4860::8888` answer 200 with
  `location.country` "US"; `10.0.0.1` answers 200 with an empty country. That is the shape
  the code matches, and the empty country falls through to the next provider as intended.
- The key goes in an `Authorization` header, not the URL, so it is not in the log lines this
  module writes. Timeouts and `retry: false` are the shared ones.
- Not checked: an answer with a key (region and city), and the limits without one.

## Findings

### 1. IMPROVEMENT - MEDIUM: the documentation link carries tracking parameters
`?utm_source=github&utm_medium=referral&utm_campaign=integration-phoenix-kit` in the
moduledoc would be published on HexDocs. It should be plain `https://internetdata.io`.

### 2. NITPICK: no request limit is documented
The other two services named in the moduledoc have theirs beside them (1000 a day, 45 a
minute). A site choosing a provider for sign-ups needs the figure without a key.

### 3. NITPICK: an empty region or city would be stored as `""`
The service uses empty strings for "unknown" (seen on the reserved address), while a
missing field gives `nil`. If a keyed answer can hold an empty city, map `""` to `nil`.

### 4. NITPICK, not from this PR: the settings page names fixed providers
`live/settings/users.html.heex` says lookups use ipapi.co, then ipwho.is, whatever
`:geolocation_providers` says. That was already wrong for a site that chose `:ip_api`;
one more provider makes it likelier. For us to fix, since the text is translated.
