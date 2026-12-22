# PR #1090 — SES connection instructions: region first, CloudShell script or console, as tabs

**Author:** timujinne · **State:** merged at `c63379d6d` · **Reviewed:** 2026-12-22 by Mistral Vibe
(at HEAD; read alongside #1089 and #1091, which extend the same panel)

**Verdict:** no bugs found. The generated CloudShell script is the sensitive piece of this PR
and it is injection-safe on every path I traced; the state module reads only declared params;
the instructions component escapes before it substitutes. Observations recorded below, none
fixed (each is either documented behavior or a fragility worth a comment, not a defect).

## Checked, fine

- **Shell injection in `SetupScript`.** The IAM user name is validated against
  `^[A-Za-z0-9][A-Za-z0-9+=,.@_-]{0,63}\z` before it enters `USER_NAME="..."` (no shell
  metacharacter passes); the region is shape-checked by `Region.valid?/1` before it enters
  anything; the policy JSON travels inside a *quoted* here-document (`<<'POLICY'`), so nothing
  in it is interpreted, and as JSON no line can be the delimiter alone (newlines in names are
  `\n`); `running_policy_command/1` single-quotes the policy document with `'` → `'\''`
  escaping, and the access-key-id lookup interpolates only a `^[A-Z0-9]{16,128}\z`-checked id.
  The script defines `aws` as a function feeding `/dev/null` (a call that read stdin would
  swallow the rest of the script) and sets `AWS_PAGER` empty; no TAB characters (a pasted TAB
  triggers completion). The generated script is pinned **byte-for-byte** against
  `test/fixtures/aws/cloudshell_{system,personal}.sh` in `setup_script_test.exs`.
- **No secret in the script.** The script creates the user and prints the key in the reader's
  own CloudShell; nothing on this side ever sees the secret. The swap command carries at most
  the Access Key ID (an identifier, not a secret).
- **`SESSetupScriptState`.** Typed values are bounded (`@max_typed` 200) and sliced;
  `user_name_changed/2` and `remember_connection_name/2` read only their declared keys out of
  events that carry the whole form; the proposed name always passes `valid_user_name?/1`
  (built from cleaned ASCII parts, ≤ 64 bytes — `compose/3`/`fit_connection/2` arithmetic
  verified), so `cloudshell/2` cannot raise on it; `init/1` deliberately keeps the typed name
  across the Create patch, `reset/1` forgets it on the way back to the picker.
- **The component.** `link_vars/2` fills `{console_host}`/`{region_query}` only through
  `Region.console_host/1` / `region_query/1`, which carry a valid region or the global
  console/empty string — a forged region never reaches a hostname. `replace_vars/2` HTML-escapes
  every value (quotes included) *before* the markdown regexes run, so a value cannot break out
  of the `href="..."` the link regex builds. The tab radios carry `phx-update="ignore"` with
  the reason in a comment (LiveView would otherwise reset the reader's tab on every
  re-render).
- **Scope filtering.** `Providers.instructions_for/2` keeps a way by its own `:scopes` and
  drops a section left with no way; the two `:by_hand` ways (system/personal) are disjoint, so
  each render sees distinct `way.key`s and no duplicate element ids.
- **Form wiring.** `aws_region_changed` and the script's name events are gated on
  `selected_provider == "aws_ses"` and only move display assigns — no persistence, no
  privileged lookup; `region_error/2` guards every save against a hand-made submit.
- **Tests at HEAD:** `setup_script_test.exs` (728 lines), the state, component, translations
  and both forms' instructions suites — 130 tests, all pass.

## Observations (recorded, not fixed)

1. **Per-render rebuild.** `instructions_attrs/6` is called from the templates, so the script
   text, the swap command and the resource names (derived from the project title setting) are
   rebuilt on every render, including every keystroke-driven one. The `names` attr doc states
   this ("`nil` derives them from the project title on every render"), so it is known; memoizing
   would need care because the script depends on the region and the typed name. Performance
   nitpick only.
2. **Two ways share `key: :by_hand`.** Safe today because the scope filter keeps exactly one of
   them per render, but fragile: a future way whose `:scopes` overlap both would produce
   duplicate radio ids. A comment at the definition would prevent the surprise.
3. **The CloudShell link is hardcoded to `us-east-1`.** Harmless — the script's `aws iam`
   calls are global-service calls and the policy ARNs carry the chosen region explicitly — but
   a reader in another region may wonder; a comment could say the CloudShell region does not
   matter here.
4. **`render_markdown_inline/2` substitutes escaped values before the markdown pass**, so a
   value containing `[text](url)` would render as a link. The values are admin-controlled
   (`redirect_uri`, console host, region query), so this is a latent footgun, not a live hole;
   recorded so a future caller knows not to pass person-typed text through it.
