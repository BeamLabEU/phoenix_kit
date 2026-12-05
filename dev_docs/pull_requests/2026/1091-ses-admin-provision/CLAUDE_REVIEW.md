# PR #1091 — SES connection: one-click setup with a temporary admin key

**Author:** timujinne · **State:** merged as `d4696c7ad` · **Reviewed:** 2026-12-05, the PR's own part `604e53975..f67afd1d5`

**Verdict:** the part that matters most holds: the admin secret is in the event's parameters,
in a struct that prints its key ID only, in two task closures and in one message, and nowhere
else, on every path that was read to its end. No critical or high finding. One bug in what the
feature builds (two connections made with the form's defaults shared one IAM user, finding 1),
one that my own #1089 follow-up would have caused had it shipped alone (finding 2), and a
window in which the admin key stayed active for no reason (finding 3). All fixed on `main`, with
tests, in the commit that carries this file, except where a finding says "left".

**How it was reviewed.** The diff was read by a review agent briefed with the PR only, not with
my conclusions; I then checked every finding against the code and fixed what was real. The gate
and the test numbers for the tree with the fixes are at the end. Never run against real IAM,
STS or SES (every AWS answer was canned), and not looked at in a browser.

## Findings

### 1. BUG - MEDIUM — two connections made with the form's defaults shared one IAM user

- **Where:** `lib/phoenix_kit_web/live/integrations/ses_provision_state.ex`,
  `default_user_name/1`; `lib/phoenix_kit_web/components/core/ses_provision.ex`, the two name
  inputs.
- **Problem:** the proposed IAM user name was made from the *connection form's* name, never
  from this form's own Connection Name field. Used on its own, the tab proposed
  `phoenixkit-ses-<host>-main` whatever the connection was called. A test pinned it.
- **Scenario 1:** create "EU" in `eu-north-1`, then "US" in `us-east-1`, both through the tab.
  Both get `…-main`. The second run reuses the user and `PutUserPolicy` replaces
  `phoenixkit-ses-setup` with the `us-east-1` resources: the first connection's key loses its
  queues. A third run stops with "two keys".
- **Scenario 2:** after the save the page is the edit form, where the name is "Amazon SES", so
  the proposal becomes `…-amazon-ses`. A rotation there makes a second user and leaves `…-main`
  with an active key, while the page says the proposed user is usually the one already in use.
- **Fix applied:** a user name nobody chose is made from the name the connection gets
  (`start/3`: a blank field, or the page's untouched proposal, means "made from the name"). The
  form offers the name typed in the connection form, else the provider's, and shows the user
  made from it as the placeholder of an empty input. Tests: "two connection names give two IAM
  users", "a user name typed in this form is the one used", and the main run now asserts
  `…-amazon-ses`.
- **Still true:** two connections given the *same* name still share a user, here and in the
  CloudShell script. Names are not unique, so only the reader can avoid that.

### 2. BUG - MEDIUM — the partition guard was the SES list, and the list became extendable

- **Where:** `ses_provision_state.ex`, `check_region/1`; `iam_provisioner.ex`, `provision/2`.
- **Problem:** not in the PR's diff. Its only guard against GovCloud and China was
  `SESRegions.known?/1`. My fix for #1089 finding 1 lets a host add regions to that list, and
  documents GovCloud as an example. The provisioner asks the commercial IAM and STS and reads
  the caller's ARN as a commercial one.
- **Scenario:** a host adds `us-gov-west-1`. With a commercial admin key the site would create
  a commercial IAM user and save its key into the GovCloud connection.
- **Fix applied:** the region itself says it: `Region.commercial?/1` in `check_region/1` and in
  `IamProvisioner.provision/2`, independent of the list. Tests with the extra region set, and
  with four closed-partition regions at the provisioner (no request is made).

### 3. IMPROVEMENT - MEDIUM — the admin key was deleted only after the wait for the new key

- **Where:** `ses_provision_state.ex`, `finish/3`.
- **Problem:** the wait is up to a minute when SES is slow; the connection is already saved and
  nothing in the wait needs the admin key. A deploy or a restart in that window left it active
  with nobody told (the PR lists a restart as a residual risk; this window was avoidable).
- **Fix applied:** delete first, then wait. The test that pinned the old order now asserts
  created, deleted, asked; the page-death test asserts the key is already gone when the wait
  begins.

### 4. IMPROVEMENT - MEDIUM — the tab never said to narrow the key

- **Problem:** the key this tab saves holds the setup policy, as the script's does. The
  CloudShell tab shows the command that narrows it; this tab ended at "the connection now uses
  a new access key".
- **Fix applied:** the same block (one shared component, the same translated strings) is shown
  under the form once a run has finished. The guide's step list says it too.

### 5. NITPICK — the admin Access Key ID was not shape-checked

- **Problem:** the ID is the one field `inspect/1` shows and the one parameter of the form the
  log filter does not cover. A secret pasted into the wrong box would be kept as an ID.
- **Fix applied:** `AdminCredentials.from_params/1` drops an ID that is not shaped like one
  (`SetupScript.valid_access_key_id?/1`), and `valid?/1` requires the shape. The page answers
  "Enter the admin Access Key ID and the Secret Access Key." before AWS is asked. The event
  itself is logged at debug before any handler runs, so on a host logging at debug that one
  line would still carry it under the name `admin_access_key_id`: left, renaming the parameter
  is the only cure.

### 6. NITPICK — the outcome of a run outlived the form

- **Fix applied:** `SESProvisionState.reset/1` in `back_to_providers` (a run that is going is
  not touched).

### 7. Left as they are, on record

- **`type="password"` fields that leave the DOM after an async submit** may make a browser
  offer to save the admin secret (the connection form avoids `type="password"` for that reason;
  `data-1p-ignore` and `data-lpignore` cover two managers only). Plausible, not reproduced: it
  needs a browser. Masking a text field with CSS is the likely cure.
- **"AWS accepted the admin key" is inferred from codes the identity step can also return**
  (`:unreachable`, an AWS error from STS). With the page gone and the box on, the key is then
  deleted without having been checked for root. It needs STS failing while IAM answers, a closed
  page and a root key, and the person had asked for the key to be deleted. `:unexpected` is in
  the component's list of "key left" codes and not in the task's.
- **The one-time copy box is cleared by any event**, a blur of the name field included. After a
  failed save that box is the only copy of a secret AWS will not show again. A deliberate
  posture; an explicit "I have copied it" would be kinder.
- **Only `PutUserPolicy` is retried on a user just made.** `ListAccessKeys` and
  `CreateAccessKey` can also answer `NoSuchEntity` for a moment. A second run is safe.
- **The ownership tag carries no site.** Two sites in one AWS account with the same or no base
  URL host reuse each other's user.
- **No limit on `provision_ses`** beyond "one run per page". The route needs
  `integrations_system` and the hosts are AWS's own.

## Checked, fine

- **Where the admin secret lives.** Never in an assign, `form_values`, ETS, the database,
  PubSub, a job or the activity log. `start_async` keeps a ref, a pid and a kind. The secret
  fields have no `value=`, no hidden input and no `phx-value-*`; the form has no `phx-change`,
  so nothing re-sends it on a reconnect.
- **Inspect and crash reports.** `AdminCredentials`, `IssuedKey` and `KeyPair` print the key ID
  only; no exit reason is read; every step has `rescue` and `catch`.
- **ExAws's own logging.** `debug_requests: false` and the private telemetry event are in the
  override list; the one unconditional warning gets an atom from `SanitizingHttpClient`;
  `CreateAccessKey`, `CreateUser` and both deletes run with one attempt.
- **The new key.** Saved with `owner: :system` in the same turn AWS answers; a failed save
  shows it once and keeps the admin key; the activity entry holds the key ID only.
- **Authorization.** The route is gated by `integrations_system`; the region and the uuid come
  from assigns fixed at the start; the personal form ignores the event without reading it.
- **Concurrency.** A second submit while one runs is ignored; save, create, rename and delete
  are refused meanwhile; both tasks trap exits and clean up after a page that went away.
- **IAM.** Parameters and action names, the root check on the ARN, the tag guard (the script
  tags the same way), the key count, the list of permissions against the calls made.
- **Translations.** The 48 msgids the PR added are translated, not fuzzy and consistent in
  their placeholders, links and tokens in the nine locales.
- **Tests.** Strong: the raw-term search of the socket state, the gate-based page-death tests,
  the one-attempt checks, the forged-event tests.

## Not checked

- Real IAM, STS and SES: XML shapes, consistency timing, a self `DeleteAccessKey` without a
  user name, the 2,048-character limit on a user's inline policies.
- The browser: whether the ignored boxes empty when the attempt changes, password-manager
  prompts, the `<details>` state after the patch to the saved connection.
- hackney under `trap_exit` in the calling task.

## Verification

On the tree with the fixes, 2026-12-05:

- `mix precommit`: exit 0 (compile with warnings as errors, `test.compile`, format check,
  `credo --strict`, dialyzer, 1367 JS tests).
- `mix test` on a scratch database built by the whole migration chain: 102 doctests and 18642
  tests, 2 failures, 34 skipped, 1 excluded (`:requires_createrole`). The two failures are
  `PhoenixKit.API.OAuth.GrantsTest` "a client name of combining marks makes a key" and
  `PhoenixKit.API.KeysOAuthTest` "cuts a name of combining marks by code points too". They are
  not from these PRs: the first was run again on the tree without any of the fixes and fails
  the same way (a key name over the 100-character validation). They need their own look.
- Gettext: 0 untranslated and 0 fuzzy in the nine locales, a second `extract` + `merge` leaves
  the catalogues byte for byte the same, `mix gettext.extract --check-up-to-date` passes.
