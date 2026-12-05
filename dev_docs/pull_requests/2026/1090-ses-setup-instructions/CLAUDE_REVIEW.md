# PR #1090 — SES connection instructions: region first, CloudShell script or console, as tabs

**Author:** timujinne · **State:** merged as `c63379d6d` · **Reviewed:** 2026-12-05, the PR's own part `66fcf7cdd..604e53975`

**Verdict:** sound. The script the page hands the reader to paste into a shell is built from
checked values only, the new events read one string each from the caller's own socket, and no
secret reaches the script or the page. One small state bug (finding 1), two test assertions that
could not fail (findings 2 and 3) and one gap in what the narrowing command shows (finding 4).
All fixed on `main`, with tests, in the commit that carries this file, except where a row below
says otherwise.

**How it was reviewed.** The diff was read by a review agent briefed with the PR only, not with
my conclusions; I then checked every finding against the code and fixed what was real. Each new
test was run against the code without its fix to see it fail (findings 1 and 5). The gate and
the test numbers for the tree with the fixes are at the end. Not checked: a real CloudShell
paste, a real `aws` CLI, and anything that needs a browser (see "Not checked").

## Findings

### 1. BUG - MEDIUM — the proposed IAM user name stopped following the connection name after Test Connection

- **Where:** `lib/phoenix_kit_web/live/integrations/ses_setup_script_state.ex`,
  `connection_name/3` (order: saved, the form's own copy, the remembered one).
- **Problem:** the form's own copy (`:new_name`) is written only by Test Connection and by a
  refused Create. The blur and the region change write the remembered one. After a Test, the
  form's copy won for good.
- **Scenario:** type "A", press Test Connection, rename to "B". The script keeps
  `USER_NAME="…-a"`. After Create the saved page proposes `…-b`, and a re-run there makes a
  second IAM user.
- **Fix applied:** the remembered name comes first, and Test, a refused Create and a
  form-shaping change remember the name too, so there is one last-typed name. Test: "a rename
  after Test Connection still reaches the proposed user name".

### 2. IMPROVEMENT - MEDIUM — "no secret reaches the log" could not fail

- **Where:** `integration_form_ses_instructions_test.exs`, the test of that name.
- **Problem:** a plain `capture_log/1`. The suite logs at warning and LiveView logs events at
  debug, so the captured log was empty with or without a leak.
- **What raising the level showed:** in the test application `secret_key` *is* printed, because
  the test application never runs `PhoenixKit.boot/1`, which installs the filter (`secret`,
  `token`, `password`, …). On a host that boots the kit it is `[FILTERED]`. So the product was
  right and the test proved nothing either way.
- **Fix applied:** `PhoenixKit.Test.HostDebugLog.capture/1` (new, `test/support`): debug level
  plus the filter `boot/1` installs (`PhoenixKit.hardened_filter_parameters/0`, now the one
  definition both use). The test asserts the two events are in the log with
  `"secret_key" => "[FILTERED]"`, then refutes the secret. The same was done for the three
  tests of #1089 that had the same hole.

### 3. IMPROVEMENT - MEDIUM — "the choice of a tab is not put back by a re-render" tests an attribute

- **Problem:** it asserts the radios carry `phx-update="ignore"` and keep their ids, which are
  static. Whether a checked radio survives a patch is the browser's, and the PR says that was
  not looked at.
- **Done:** renamed to what it checks ("the tab radios are kept out of the patches a re-render
  sends") with a comment that says what it cannot see. **Still owed:** one look in a browser.

### 4. IMPROVEMENT - MEDIUM — the narrowing command showed inline policies only

- **Where:** `lib/phoenix_kit/aws/setup_script.ex`, `running_policy_command/1`.
- **Problem:** on a saved connection the user is found from the saved key, so it can be a
  hand-made user. With `AmazonSESFullAccess` attached, or a group, the command printed
  `phoenixkit-ses-setup` and the key looked narrowed when it was not.
- **Fix applied:** the command ends with three labelled lists: the inline policies, then the
  attached managed policies and the groups ("which still apply"). Tests run the command against
  the stub `aws` with an attached policy and a group.

### 5. NITPICK — the names typed for one form were offered to the next

- **Problem:** `back_to_providers` is a patch, and the script state is kept across patches on
  purpose (Create moves the page). Pick SES, type "Shop", go back, pick SES again: an empty form
  whose script proposes `…-shop`.
- **Fix applied:** `SESSetupScriptState.reset/1` in `back_to_providers`, both forms. Test:
  "going back to the providers forgets the names".

### 6. NITPICK — the policy names sit inside translatable sentences

- **Problem:** `phoenixkit-ses-setup` and `phoenixkit-ses-sending` are identifiers the reader
  types or looks for; a translation could change one unnoticed.
- **Fix applied:** `ses_instructions_translations_test.exs` requires the names of the msgid in
  every msgstr. All nine locales pass.

### 7. NITPICK — daisyUI 4 field classes in new markup

- **Problem:** `form-control`, `label-text` and `input-bordered` are gone in daisyUI 5.
- **Fix applied:** the IAM user name field (and the five fields of #1091's form) use
  `flex flex-col gap-1`, which lays the label over the input on any version.

### 8. NITPICK — left as they are

- **`role="tablist"` whose children are radios and tab panels.** An ARIA checker will say the
  required children are missing. It is daisyUI's radio-tabs idiom, the keyboard works (a native
  radio group), and the author's test pins it (`input[role]` count is 0). Worth a decision when
  someone looks at the page with a screen reader.
- **"Choose the region first" for a saved region that is merely malformed** (an old free-text
  value such as `EU-NORTH-1`): the select shows "… (saved)" while the tab asks for a region.
- **The script's own console link** (`console.aws.amazon.com`) is the commercial partition's.
  The policy the script writes follows the region's partition since the #1089 follow-up.

## Checked, fine

- **Shell injection.** Every value that goes into the script or the one-liner was traced to its
  source: the user name (re-checked inside `cloudshell/2` and `swap_user/1` against
  `^[A-Za-z0-9][A-Za-z0-9+=,.@_-]{0,63}\z`, no character of which is special inside double
  quotes), the default user name (always `[a-z0-9+=,.@_-]`, at most 64 bytes), the region
  (`Region.valid?/1`, twice), the access key ID (`^[A-Z0-9]{16,128}\z`), the resource names
  (reduced to `[a-z0-9-]`, JSON-encoded, inside a quoted here-document, single-quoted in the
  one-liner). No input breaks out. The tests run the script under `bash` with hostile names.
- **Authorization and owner scope.** The three new events assign two strings, capped at 200
  characters, on the caller's own socket; no uuid is read from params; the personal panel reads
  no site setting and gets no swap command.
- **Secrets.** The script holds none. Only the saved access key ID reaches the page, on the
  system form, which already shows it. The new key is printed in the reader's terminal only.
- **The AWS commands**, by reading: the order (get-user, tag check or create and wait, key
  count, put-user-policy, create-access-key) means a refused run changes nothing; the policy is
  byte for byte the one the copy buttons give.
- **LiveView and CSP.** The user-name form has an id and sits outside the connection form; no
  inline script, style or handler; no bundle change; no hardcoded kit path; new links carry
  `rel="noopener noreferrer"`.
- **Translations.** The 25 msgids the PR added are translated, not fuzzy and consistent in
  their placeholders, link targets and marks in the nine locales; none of the 8 removed ones is
  still used.

## Not checked

- A real CloudShell paste (bracketed paste, a zsh or PowerShell session) and a real `aws` CLI.
- IAM's eventual consistency on an immediate re-run (`list-user-tags` answering `None` for a
  user just made would print "not made by PhoenixKit").
- The browser: the tab surviving a patch, the Copy buttons, blur timing, a socket reconnect.
- Whether a sibling package reads `Providers.get("aws_ses").instructions` and expects
  `section.steps`, which the first section no longer has. No caller in core.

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
