# PR #1091 — SES connection: one-click setup with a temporary admin key

**Author:** timujinne · **State:** merged at `d4696c7ad` · **Reviewed:** 2026-12-22 by Mistral Vibe
(at HEAD; two read-only explore passes — core modules, LiveView layer — plus verification of
every finding against the producing code, including `deps/ex_aws` and `deps/telemetry`)

**Verdict:** the secret-handling design is genuinely careful (structs whose Inspect prints the
key ID only, secrets never in assigns, total event handlers so a crash report cannot print the
admin secret, exit-trapping tasks that delete keys when the page is gone). Four real problems
found and fixed in the page flow; the core-module residuals are recorded below.

## Findings

### 1. BUG - MEDIUM — a run finishing after the operator left the SES form hijacked the page
- **Where:** `lib/phoenix_kit_web/live/integrations/ses_provision_state.ex` (`show_new/4`)
- **Problem:** `show_new` guarded only on `name == nil`, which is true for **any** new form and
  the bare picker. Start a provisioning run on the Amazon SES new form, click "Choose a
  different service" (Back is deliberately not blocked mid-run), pick another provider — when
  the task answers, `persist/3` creates the connection (intended) and `show_new` matched,
  reassigned `name`/`uuid`/`data`/`form_values` and `push_patch`ed to the new connection's edit
  page, ripping the operator out of the half-typed form they moved to. The edit-mode sibling
  `show_saved/3` already guarded on the uuid; the new-mode one guarded nothing but `name`.
- **Fix applied:** `show_new` now also requires `selected_provider == "aws_ses"` — the page
  moves only while it still shows the Amazon SES new form. The connection is still created
  (the run started on that form); only the page hijack is gone.
- **Test:** "finishing after the operator went back to the picker moves no page" (connection
  created, `name`/`uuid`/`selected_provider` untouched).

### 2. BUG - MEDIUM — the offered default connection name made distinct connections share one IAM user
- **Where:** `ses_provision_state.ex` (`start/3`), with `SESSetupScriptState.default_user_name/1`
  and `Integrations.add_connection/4` (no name uniqueness)
- **Problem:** the IAM user name is derived deterministically from the connection name
  (`phoenixkit-ses-<host>-<connection name>`), the form offers the provider name "Amazon SES"
  as the default connection name, and nothing enforced name uniqueness. A second connection
  created with the offered default derived the **same** user: `GetUser` found it, the
  `created-by=phoenix_kit` tag passed `check_ours`, `PutUserPolicy` overwrote the shared
  user's inline policy with run 2's region, and `CreateAccessKey` added a second key —
  silently (`user_created?: false`). Connection 1's key then operated under connection 2's
  region policy, and the AWS two-key limit was shared. The code comment states the
  one-user-per-connection invariant; nothing enforced it when names collided (the existing
  test pinned only *distinct* names).
- **Fix applied:** `start/3` now refuses the run (`:user_name_taken`, before AWS is asked) when
  the user name it would target — derived or typed — equals the user name another Amazon SES
  connection's name derives (the connection being edited excepted, by uuid). The comparison is
  on the **derived** name, not the raw one, because the derivation downcases and cleans
  ("My App" and "my app" collide). New error text in `ses_provision.ex`, added by hand to
  `default.pot` and all nine `.po` files with translations (the translations test requires
  them).
- **Tests:** "a second connection with the same name is refused before AWS is asked" and "a
  typed user name that another connection's name derives is refused too" (both assert no AWS
  request and no second connection).

### 3. BUG - LOW — the mid-run guard list had gaps: the SES panel's events and disconnect stayed live
- **Where:** `lib/phoenix_kit_web/live/settings/integration_form.ex` (the `running?` guard)
- **Problem:** during a run the guard refused save/create/rename/delete, but
  `aws_region_changed`, `ses_user_name_changed`, `ses_connection_name_blurred` and
  `disconnect_account` still worked. The run fixes its region and user name at start
  (`pending`), so a region change mid-run desynced what the page showed from what the run
  saved — reachable without forging, since the UI disables only the buttons, not the select.
- **Fix applied:** all four events added to the guard list. (The UI-side disable of the region
  select itself was left out deliberately — it lives in the shared `setup_field` component;
  the refusal self-heals on the run's finishing render. Recorded as an observation.)
- **Test:** "the SES panel's events do nothing mid-run, and the run saves what it started
  with".

### 4. BUG - LOW — a forged `disconnect_account` wiped a non-OAuth connection's fields
- **Where:** `integration_form.ex` (`handle_event("disconnect_account", ...)`)
- **Problem:** the Disconnect button renders only for `@provider.auth_type == :oauth2 &&
  status == "connected"`, but the handler checked nothing: a hand-made event on an Amazon SES
  (or any non-OAuth) page called `Integrations.disconnect/2`, which for non-OAuth rows keeps
  only provider/auth_type/name/owner — the saved key and region were wiped.
- **Fix applied:** the handler now matches only `provider.auth_type == :oauth2` (mirroring the
  UI); any other page answers `{:noreply, socket}`. It is also in the mid-run guard list now.
- **Test:** "a forged disconnect on a non-OAuth page wipes nothing".

## Recorded, deliberately not fixed

- **Telemetry metadata on the private event** (`[:phoenix_kit, :aws, :iam, :request]`): the
  sanitizing HTTP client rewrites every error *return*, but a delegate that raises/exits
  surfaces in the event's exception metadata, and a successful `CreateAccessKey`'s `:stop`
  metadata carries `response_body` — the new secret. No listener exists in this repo and the
  private-event choice is documented; a host attaching to that exact event is outside the
  design's promise. Recorded so it stays on record.
- **`admin_access_key_id` is not covered by the Phoenix parameter filter**: a secret pasted
  into the ID box is logged raw at debug before the shape check runs. On record from the
  post-merge review (finding 5 there: shape check added, the log line left, "renaming the
  parameter is the only cure"). Verified still present; not re-litigated — changing the global
  filter list is a host-visible decision.
- **The CloudShell script path has the same name-collision footgun** as finding 2 (the script
  reuses a `created-by=phoenix_kit` user it finds): the script runs in the operator's own
  CloudShell and cannot know the site's connections; the server-side fix covers the provision
  path only. The script at least prints what it does.
- **`Region.partition/1` defaults unknown prefixes to `"aws"`**, so `commercial?/1` fail-opens
  for a *future* closed partition (it would fail at STS as `:invalid_admin_key`). Deliberate
  default; the guard's strength depends on `Region` being kept current.
- **Unrecognized error terms collapse to `:unreachable`** (`iam_provisioner.ex`), worded "Could
  not reach AWS" — misdiagnosis for a proxy/config failure; not reachable with well-formed
  input today (IAM/STS answer XML).
- **Code-list drift, on record from the earlier review:** `admin_key_active?/1`
  (`ses_provision_state.ex`, governs page-gone auto-deletion) lacks `:stopped`/`:unexpected`
  which the component's `admin_key_left?/1` includes; the ownership tag `created-by=phoenix_kit`
  carries no site; only `PutUserPolicy` is retried on a just-created user; ASIA keys are not
  deleted (by design).
- **A typed `user_name` that matches a phoenix_kit-tagged user no connection derives**
  (e.g. one made through the script with a custom name) is still accepted as "reused" — the
  server cannot enumerate those. Finding 2's check covers the derivable collisions.
- **Mount-only authorization** is this repo's convention for admin LiveViews (mid-session
  revocation is handled framework-wide via ScopeNotifier eviction); every state-changing event
  in the repo works the same way, so this PR introduced no deviation. Any role holding
  `integrations_system` may provision (that key is opt-in for Admins).

## Checked, fine

- **Secret hygiene (traced end to end):** `AdminCredentials`/`IssuedKey`/`KeyPair` derive
  Inspect to the key ID only; the admin secret lives only in the two task processes and the one
  `handle_async` turn between them, never in an assign; `start/2` is total (rescue + catch) so
  the LiveView cannot crash with the params in scope; secret params are named `*password`
  (Phoenix-filtered, pinned by a test asserting `"[FILTERED]"`); the activity log carries the
  key ID only; the new key is encrypted at rest; the one rendered secret is the deliberate
  save-failed copy box, cleared on the next event; no secret in flash/URL/`phx-value-*`.
- **Host env cannot defeat the protections:** `debug_requests: false`, the sanitizing client,
  the private telemetry event, retries and http_opts are per-call opts that win over
  `config :ex_aws` (verified in ExAws source, and tested with the host's debug turned on).
- **Partition gating:** `Region.commercial?/1` + `SESRegions.known?/1` in both `provision/2`
  and `check_region/1` (the post-merge fix is in the tree); a GovCloud region the host added to
  the list is still refused, pinned by a test asserting zero requests.
- **Failure mid-flow:** page-gone tasks trap exits and delete the issued key + admin key; a
  half-created user is re-recognized by its tag and healed on the next run; single-attempt
  CreateAccessKey/DeleteAccessKey/CreateUser so a lost answer cannot mint a second key;
  delete-before-wait ordering present.
- **The created key's policy matches the real calls** (Send statement covers `await_key`'s
  GetAccount/ListEmailIdentities/GetSendQuota; setup actions verified against a real account in
  `dev_docs/investigations/2026-11-14-aws-ses-iam-policies-real-account.md`; the policy JSON is
  well under AWS's 2048-char inline limit).
- **LiveView mechanics:** unique form id, no `phx-change` on the provision form, secret inputs
  render no value inside `phx-update="ignore"` boxes keyed by `attempt`, no `String.to_atom` on
  user input, no user input into hostnames or redirect targets.
- **Tests at HEAD:** the provision integration suite (64 tests, including the five new ones),
  the state and translations suites, and the neighboring instructions/region/form suites — all
  pass; `mix compile --warnings-as-errors` and `mix credo --strict` clean on the touched files.
