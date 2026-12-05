# PR #1089 — SES connection: choose the region from a list and check where the key can send

**Author:** timujinne · **State:** merged as `45b733dff` · **Reviewed:** 2026-12-05 at `66fcf7cdd` (the PR's own part: `f5d479417..66fcf7cdd`)

**Verdict:** the region check is careful about the things that can hurt: the saved secret is read
owner-scoped, the probe never takes a region from the request, a forged save is refused and no
secret reaches a log. One thing should change before the merge: the form can no longer create a
connection in a region outside the 32 compiled into core (finding 1). Two verdicts the table
shows are wrong for accounts that exist in practice (findings 2 and 3). Release
BeamLabEU/phoenix_kit_emails#64 first, as the author says. Nothing was changed on the
contributor's branch.

Run in a scratch worktree at the PR head (own `deps` and `_build`, after `mix deps.get` for the
PR's lock): `MIX_ENV=test mix compile --warnings-as-errors`, `mix format --check-formatted` and
`mix credo --strict` are clean; the PR's unit tests: 808 tests and 4 doctests, 0 failures; its
three integration files on a scratch database built by the whole migration chain: 59 tests, 0
failures; the neighbouring integrations tests and `csp_inline_tags_test.exs`: 252 tests, 0
failures. Dialyzer, `mix precommit` and the full suite were not run here. Not looked at in a
browser, and never run against real AWS: what AWS answers was canned.

## After the merge

The PR was merged as it stood and the findings were then fixed on `main`, with tests, in the
commit that carries this section.

| Finding | Outcome |
|---|---|
| 1. No connection in a region the list lacks | **Fixed** by making the list extendable: `config :phoenix_kit, :ses_extra_regions` (entries `{code, name}` or a bare code, read at runtime, checked with `Region.valid?/1`). The select, Check regions, the save guard and the setup script all follow `SESRegions`, so the three PRs' forms did not have to change. What depends on the partition asks `Region.partition/1` (the policy ARNs, Setup Infrastructure) or `Region.commercial?/1` (the temporary admin key of #1091, which stays refused outside the commercial partition). The console links are still the commercial ones. |
| 2. An account under review shown as "Paused" | **Fixed.** Paused is `SendingEnabled: false` or `SHUTDOWN`. `PROBATION` keeps its status and gets a link "Under review by AWS: open the account dashboard". |
| 3. `GetAccount`'s answer dropped when only identities are denied | **Fixed.** The account's own answer is kept, with `verified: []` and the new `verified_read?: false`; the table then says "Not readable with this key" instead of showing no domains. |
| 4. The limits lived in one LiveView process | **Fixed.** `RateLimiter.check_aws_region_check_rate_limit/1`, per person, ten checks in ten minutes by default (`aws_region_check_limit`, `aws_region_check_window_ms`), counted before anything is sent, a refused key included. |
| 5. The dry-run Test kept the typed secret | **Fixed** in both forms, with an assertion on the LiveView state (the page cannot show it, see the finding). |
| 6. "does not allow SES here" for a send-only key | **Fixed.** "This key may not read the SES account here (its policy, or an organisation policy). Sending may still work." |
| 7. Nitpicks | Left. The CHANGELOG note about `<.aws_region_select>` is still owed at release. |

**A test that could not fail, found while fixing.** The three "no secret in the log" tests of
this PR captured the log with a plain `capture_log/1`. The suite logs at warning and LiveView
logs events at debug, so the capture was empty whatever the events carried. They now use
`PhoenixKit.Test.HostDebugLog.capture/1` (debug level, with the parameter filter
`PhoenixKit.boot/1` installs, which the test application never runs) and assert that the event
is in the log with `"secret_key" => "[FILTERED]"` before refuting the secret. The result stands:
the secret is filtered on a host that boots the kit.

The four new strings are translated in the nine locales.

The gate and the full suite for the tree with the fixes are in the #1091 review ("Verification").

## Findings

### 1. IMPROVEMENT - HIGH — a connection cannot be created in a region the list lacks

- **Where:** `lib/phoenix_kit_web/live/integrations/ses_region_check_state.ex`, `region_error/2`;
  `lib/phoenix_kit/integrations/providers.ex`, the `aws_region` field (`:text` became `:select`).
- **Problem:** Create and Save accept a region only when `SESRegions.known?/1` says so, or when it
  is the one the connection already has. The list is 32 codes in core's source. Until now the
  field was free text.
- **Scenario:** a GovCloud installation, or any region AWS opens before the next core release,
  cannot create an SES connection in either form, and a saved connection cannot be moved to such
  a region. There is no setting, config key or free-text way round it. The PR's own test submits
  `us-gov-west-1` and expects nothing saved, while #1088 resolves that very region to
  `email.us-gov-west-1.amazonaws.com`, and this PR shows it as "us-gov-west-1 (saved)" when it is
  already stored.
- **Rule:** `AGENTS.md`, "Design for every installation".
- **Suggested fix:** let the server guard be `Region.valid?/1`, which is already what keeps a
  region out of a hostname in `AWS.Request` and `Validators.aws_ses/1`, and keep the list as
  suggestions. `setup_field` has a `:combo` type for exactly this ("free text with suggestions,
  for a list that may be out of date"). A list the host can extend would do as well.

### 2. BUG - MEDIUM — an account under review is shown as "Paused"

- **Where:** `lib/phoenix_kit/aws/ses_region_probe.ex`, `paused?/1` (`enforcement != "HEALTHY"`).
- **Problem:** `EnforcementStatus` has three values. AWS's `GetAccount` reference describes
  `PROBATION` as the account being under review while its owner corrects the issues, and keeps
  "the ability to send email is currently paused" for `SHUTDOWN`. With `SendingEnabled: true`
  and `PROBATION` the row gets the red "Paused" badge, is not ranked first and is not chosen
  automatically. A test pins it.
- **Suggested fix:** paused is `SHUTDOWN` or `SendingEnabled == false`. Show `PROBATION` as
  production with an "under review" note.

### 3. BUG - MEDIUM — `GetAccount`'s answer is dropped when only the identity list is denied

- **Where:** `lib/phoenix_kit/aws/ses_account.ex`, `get/2`: any `:access_denied` inside the
  `with`, the one from `fetch_identities/2` included, goes to `from_send_quota/2`.
- **Scenario:** a key allowed `ses:GetAccount` and `ses:GetSendQuota` but not
  `ses:ListEmailIdentities`. `GetAccount` answers `SendingEnabled: false`, or `SHUTDOWN`; the
  row says "Production (probably)", worked out from the quota, with `sending_enabled?: nil`.
  The exact answer was in hand.
- **Suggested fix:** when the account was read and only the identities are denied, build the
  result from the account with no identities and a flag; fall back to the quota only when
  `GetAccount` itself is denied.

### 4. IMPROVEMENT - MEDIUM — the limits of Check regions live in one LiveView process

- **Where:** `ses_region_check_state.ex`: `region_probing?` and `region_probe_ready_at` are
  assigns, and a refused key sets no cooldown.
- **Problem:** a sweep is 65 requests from the server (one STS call, two per region). A reload or
  a second tab starts another at once, and with a wrong key every click is one more STS call.
  The exposure is bounded: the system form needs `integrations_system`, the personal one needs
  `integrations` and an admin who offers `aws_ses` to users.
- **Suggested fix:** a limiter keyed on the person, covering the refused-key path too
  (`PhoenixKit.Users.RateLimiter` is there).

### 5. IMPROVEMENT - MEDIUM — the dry-run Test on `/new` still keeps the typed secret

- **Where:** `integration_form.ex`, `test_credentials_dry_run/2`; `my_integration_form.ex`,
  `"save_new"` with `_intent=test`. Both do `assign(:form_values, attrs)`.
- **Problem:** older than this PR, and the description says it is left for later. But after this
  PR the echo has no purpose for `aws_ses`: the key, secret and name sit in wrappers the browser
  keeps (`phx-update="ignore"`), so the server no longer has to send them back, and the typed
  secret still stays in the LiveView's state after a Test.
- **A blind spot in the tests:** `render(view)` honours `phx-update="ignore"`, so the PR's
  `refute render(view) =~ @secret` cannot see anything echoed into those wrappers. Only an
  assertion on the assigns can.
- **Suggested fix:** drop the `:password` keys for `aws_ses` in both dry-run paths, as
  `kept_after_failed_create/2` already does for a failed Create.

### 6. IMPROVEMENT - MEDIUM — a send-only key reads "does not allow SES here" in every region

- **Where:** `lib/phoenix_kit_web/components/core/ses_region_check.ex`, the `:denied` row.
- **Problem:** a key that may only send, which the guide accepts for Test Connection, is denied
  `GetAccount` and `GetSendQuota` everywhere, the region it sends from included. All 32 rows then
  say "The key's policy, or an organisation policy, does not allow SES here." Sending works.
- **Suggested fix:** say what was refused: the key may not read the SES account here, and
  sending may still work.

### 7. NITPICK

- **STS is asked in `us-east-1` only.** A GovCloud key on a "(saved)" GovCloud connection would
  be told AWS does not accept the key. Read from the code, not reproduced.
- **`aws_region_changed` takes any well-formed region**, not only a listed one, so a forged
  value shows up in the policy ARNs on the page. Save still refuses it.
- **An edit form another admin saves meanwhile** keeps the old name and key ID in the ignored
  wrappers until this page saves. Read from the code.
- **For the CHANGELOG entry:** `PhoenixKitWeb.Components.Core.AWSRegionSelect` and its import are
  removed, which breaks a host that calls `<.aws_region_select>`. No caller in core or in the
  sibling packages.
- **`mix gettext.extract --check-up-to-date`** fails in the PR's worktree. At review time it
  failed the same way on `main` without the PR (stale line numbers and older strings; see the
  #1084 review), so it was not this PR's doing. `main` is clean again since; run the round trip
  when this lands.

## Checked, fine

- **Whose secret is read.** The probe takes the saved secret only from the connection the form
  loaded owner-scoped; no uuid comes from the event. A blank secret means the saved one only
  when the typed key ID is the saved key ID.
- **The region never reaches a hostname unchecked.** The probe's regions are the list's own, and
  `SESAccount.get/2` checks `Region.valid?/1` first.
- **Forged saves.** A hand-made `create_connection` with `xx-fake-9` saves nothing, and a
  hand-made `save_setup` with `evil.example.com/x?` leaves the saved region as it was. Create,
  Save and the edit form's Test all pass `region_error/2`.
- **No secret in a log.** `KeyPair` derives `Inspect` with the key ID only, the rescue and exit
  paths log the exception's module or fixed text, and `secret_key` is filtered from the event
  log.
- **The placeholder cannot overwrite the secret**: it is a `placeholder` with `value=""`, and a
  blank password field is dropped before the save.
- **Concurrency.** `start_async` and `Task.async_stream` (8 at a time, 8 s each, slow tasks
  killed). The tasks are linked, so a closed page ends the sweep; a crash clears the running
  flag; a patch keeps the flag, the cooldown and the generation.
- **The IAM policy.** `ses:GetAccount` and `ses:ListEmailIdentities` are in the send statement
  with `Resource: "*"` in the three policies and in the guide. A key on the old policy gets
  "(probably)" and the line that says to update the policy.
- **Translations.** The 38 msgids of the two new modules are present, translated, not fuzzy and
  consistent in their placeholders in all ten catalogues.
- **LiveView and CSP.** Nothing is read or fetched in `mount/3`; both forms have ids; no script,
  style or handler attribute was added, and no kit path is written out.
