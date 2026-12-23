# PR #1089 — SES connection: choose the region from a list and check where the key can send

**Author:** timujinne · **State:** merged at `45b733dff` · **Reviewed:** 2026-12-22 by Mistral Vibe
(at HEAD, which includes the post-merge fixes of #1090/#1091 and later PRs; three read-only
explore passes — core, LiveView, tests/i18n — plus verification of every finding against the
producing code)

**Verdict:** the feature is well built — authorization, secret hygiene, form ids, hostname
guards and the gettext catalogues all check out (details below). Four real problems found and
fixed: a partition-blind STS pre-check, drifted AWS error-code lists, probe results that
survived a credential change, and two "secret not in the log" tests that could not fail.

## Findings

### 1. BUG - MEDIUM — the STS pre-check asked only the commercial endpoint, so a GovCloud/China key was called bad
- **Where:** `lib/phoenix_kit/aws/ses_region_probe.ex` (`verify_key/2`, now `ask_partitions/4`)
- **Problem:** `verify_key` signed `GetCallerIdentity` for `us-east-1` unconditionally. STS is
  partition-scoped: a key of another partition is *unknown* to the commercial endpoint
  (`InvalidClientTokenId`), which read as `{:error, :invalid_credentials}` — "Check regions"
  refused to run and told the admin AWS rejects a perfectly good key. Reachable since the
  post-merge `ses_extra_regions` fix, whose own moduledoc gives
  `{"us-gov-west-1", "AWS GovCloud (US-West)"}` as the example.
- **Fix applied:** the pre-check now asks **every partition the probe list touches**, each at
  its own STS endpoint (`sts_region/1` maps all eight partitions `Region.partition/1` knows),
  until one accepts the key. A signature rejected twice is still a bad key wherever tried; a
  key refused in every partition asked is bad; a transport error in any partition without an
  acceptance is `:unavailable`. Default (all-commercial) list behaves exactly as before —
  pinned by the existing STS tests, which still pass unchanged.
- **Tests:** "a key of another partition is asked at that partition's STS endpoint" (GovCloud
  extra region; commercial refuses, GovCloud accepts, the region probes run),
  "a key refused in every partition the list touches is bad, and no region is asked".

### 2. BUG - MEDIUM — probe results survived a credential change: the page kept showing the previous key's verdicts
- **Where:** `lib/phoenix_kit_web/live/integrations/ses_region_check_state.ex`
  (`credentials_saved/1`, `start/2`, `finished/2`)
- **Problem:** a save bumped `:credentials_generation` (to renew the key fieldsets) but never
  touched `:region_probe` or `:region_probe_ready_at`. Edit a connection, check regions with
  key A, type key B and Save — the results table *and the region select's option labels*
  still described key A, and the 30 s cooldown still blocked checking key B. A check still
  running at save time finished into the new key's form with the old key's results.
- **Fix applied:** a check now records the generation it ran with (`:region_probe_generation`,
  set in `start/2`); `credentials_saved/1` drops the results and the cooldown;
  `finished/2` discards a result whose generation no longer matches (only clearing the
  running flag). Save paths in both forms go through `credentials_saved/1`, so both are
  covered.
- **Tests:** three new cases in `ses_region_check_state_test.exs` (save drops results +
  cooldown; a check finishing after its credentials were saved is dropped; a check finishing
  on the same generation keeps its results).

### 3. IMPROVEMENT - MEDIUM — the AWS error-code lists had drifted across the three modules that classify the same answers
- **Where:** `lib/phoenix_kit/aws/ses_account.ex` (`code_for/3`) vs
  `Validators.interpret_ses_error/1` vs `IamProvisioner`'s `@invalid_key_codes`
- **Problem:** `SESAccount` mapped only `InvalidClientTokenId`+`UnrecognizedClientException`
  to `:invalid_token`; `ExpiredToken`, `InvalidAccessKeyId`, `TokenRefreshRequired` became
  `{:aws, code}`. An expired temporary key pasted into the region check → STS answers
  `ExpiredToken` → `:unavailable` ("STS could not be asked") instead of "key refused" —
  while `IamProvisioner` calls the identical code `:invalid_admin_key`. Same answer, three
  verdicts; misdiagnosis sends admins to reissue good keys or chase network problems.
- **Fix applied:** `code_for/3` now maps the same refused-key list
  `Validators.interpret_ses_error/1` uses (`InvalidAccessKeyId`, `ExpiredToken`,
  `TokenRefreshRequired` added), with a comment naming the shared list. The moduledoc's
  `:invalid_token` description updated ("AWS refuses the key here — unknown, expired or
  refreshed").
- **Test:** "an expired key is refused, not reported as STS being unreachable".

### 4. IMPROVEMENT - MEDIUM — two "no secret reaches the log" tests could not fail
- **Where:** `test/phoenix_kit/aws/ses_account_test.exs`,
  `test/phoenix_kit/aws/ses_region_probe_test.exs` (both found independently by two passes)
- **Problem:** both wrapped the call in a plain `capture_log/1` and refuted the secret. The
  suite logs at `:warning` (`config/test.exs`) and the only secret-risk line in the product
  code is `SESAccount.request`'s rescue at `:debug` — the captures were empty whatever was
  logged, so the refutes passed unconditionally. This is exactly the trap
  `test/support/host_debug_log.ex`'s moduledoc documents and that the PR's own review fixed
  in the three LiveView tests; these two AWS-layer tests were missed.
- **Fix applied:** both tests now use `HostDebugLog.capture/1` (debug level + the parameter
  filter) around a responder that **raises** — exercising the rescue path, the one place a
  request could reach a log line — and assert the log line is present *before* refuting the
  secret, so an empty capture fails the test.

### 5. NITPICKS fixed
- **Hardcoded region arithmetic:** `ses_region_probe_test.exs` asserted `length(results) == 32`
  / `later == 24` while the same file elsewhere uses `length(SESRegions.codes())`; the list is
  meant to grow (`ses_extra_regions`). Now derived from `SESRegions.codes()`.
- **A test case that pinned nothing:** `"eu-west-1\n"` sat in the malformed-region list of
  `integration_form_aws_region_test.exs`, but `choose/2` trims before validating, so the input
  was accepted and the assertion passed either way. Removed from the bad list; a new test pins
  the real behavior ("a region padded with blanks is taken trimmed").
- **`setup_field` type drift:** the `aws_region` field carries `prompt`/`on_change` and
  `placeholder: nil`, none declared in `@type setup_field` — the contract external modules
  read. Type now declares `optional(:prompt)`, `optional(:on_change)` and
  `placeholder: String.t() | nil`.
- **`SESCanned` harness drift:** the moduledoc's scenario list omitted `:under_review`,
  `:no_identity_list`, `:no_identity_list_shutdown`; `region/1`'s regex matched only
  `*.amazonaws.com`, so a China/GovCloud/sovereign URL yielded `region = nil` silently. Regex
  now reads the region as the first label after `email.`/`sts.` whatever the partition suffix;
  moduledoc updated and notes that STS is answered 200 for any endpoint (partition pre-check
  tests name their own responder).
- **Translations-test gaps:** the `ngettext` plural `"+%{count} more"` was checked per-locale
  but never against `default.pot` (the msgid regex read only `gettext(`); the removed-component
  msgid refute checked only the pot, not the ten catalogues. Added `source_plural_msgids/0` +
  "every plural is in the template", and the refute now scans every catalogue.

## Recorded, deliberately not fixed

- **`aws_region_changed` accepts any shape-valid region** (`choose/2` guards with
  `Region.valid?/1` only): a forged event moves the on-page policy ARNs/console links to a
  region Save refuses (`region_error/2` uses `SESRegions.known?/1`). Known from the pre-merge
  review; admin-only page, text-only impact, every hostname sink re-checks the shape. Left as
  recorded there.
- **A running probe outlives a provider switch** (`init/2` keeps `:region_probing?`, the
  cooldown and the generation across every `handle_params`, deliberately for same-page
  patches): switching provider mid-check leaves the button disabled until the old sweep ends,
  and its results can land on the fresh form. Confusing UI in a narrow window; no save bypass
  (all guards apply). Fixing means distinguishing same-page patches from provider switches in
  `init/2` — left for a deliberate decision, not a drive-by change.
- **8 s per-region budget vs up to 6 sequential 5 s requests** (`ses_region_probe.ex`): a hung
  attempt plus its retry always exceeds the budget, so a slow account with many identities can
  read `:no_answer` and lose a `GetAccount` answer that already succeeded. The budget is
  deliberate; the consequence deserves a comment whenever the timeouts are next touched.
- **`integration_form_aws_region_test.exs`'s request-count arithmetic** (`1 + 2 * 32`) and the
  guide's "65 requests" prose still hardcode the region count; `ses_regions_test.exs` pins 32
  deliberately, so a new region means updating several places. Left as a known tripwire.

## Checked, fine

- **Authorization:** both forms gated at mount (`:phoenix_kit_ensure_admin` + per-view
  permission mapping; the personal form checks `Scope.has_module_access?(scope, "integrations")`
  and loads owner-scoped); probe intent handled first in clause order; every create/save path
  passes `region_error/2`; no uuid/provider/region taken from event params for privileged
  lookups; per-person `RateLimiter` counts every check that reaches AWS, a refused key included.
- **Secret hygiene:** `KeyPair` derives `Inspect` to the key id only; probe results carry no
  secret; dry-run Test and failed Create drop `:password` fields from `form_values`; the boot
  parameter filter covers `secret_key` in LiveView event logs (pinned via `HostDebugLog`);
  nothing secret in flash/URL/`phx-value-*`; `SESRegionProbe.request/2` has both `rescue` and
  `catch :exit` and logs no terms.
- **Region → hostname:** every sink shape-checks (`Region.valid?/1` with `\z`,
  `console_host/1`, `region_query/1`, `SetupScript.fetch_region!`, `Validators.aws_ses/1`,
  `SESAccount.get/2` before any request); probe regions come only from `SESRegions.codes()`.
- **LiveView mechanics:** unique form ids; the region select's `phx-change` comes from the
  field's `on_change` with no form-level `phx-change` on the aws_ses form; no new DB queries in
  `mount`; the deleted `aws_region_select.ex` is referenced nowhere (content-grepped).
- **Gettext:** all msgids of the new modules present in `default.pot` and all ten catalogues,
  translated, non-fuzzy, placeholder-consistent (independently parsed by the tests pass).
- **Tests at HEAD:** `test/phoenix_kit/aws/` (401 tests with the component and both forms'
  region suites), the state and translations suites — all pass;
  `mix compile --warnings-as-errors` and `mix credo --strict` clean on the touched files.
