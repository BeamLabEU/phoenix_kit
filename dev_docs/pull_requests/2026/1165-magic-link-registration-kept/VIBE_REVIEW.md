# PR #1165: Fix saving the authorization settings switching magic-link registration off

- **Author:** Tim (timujinne)
- **Reviewer:** Mistral Vibe (re-review of the merged work)
- **Reviewed:** 2026-12-31, merge dfd167e1b
- **Verdict:** the fix is correct and complete; the new test moved global settings without restoring them (fixed); one pre-existing adjacent issue recorded.

## Checked

- The locked box submits the stored value: `disabled` with `unchecked_value` = the stored value while registration is closed; a disabled box sends nothing itself, so the hidden fallback carries the stored value. LiveViewTest excludes disabled inputs when collecting form values, so the test reproduces browser submission, and it discriminates against the old code (a stored "true" would have been overwritten).
- The page saves through `Settings.update_settings/2` with `scope:` (authorization.ex), and `magic_link_registration_enabled` is in `@security_setting_keys` — which is exactly why the old hidden-"false" fallback could rewrite the stored value for a viewer who holds `settings.security`: the server check passes and the form-level bug bit.
- No unfixed instance of the disabled-checkbox pattern elsewhere: users.html.heex's `disabled={!@can_security?}` boxes are safe (the server drops those keys for a scope without `settings.security`); api.html.heex's disabled boxes sit outside any form; the remaining disabled inputs already carry their held value in a hidden input.
- The corrected `Core.Checkbox` example: the old `!x == "true"` was never true; now `!=`.

## Findings

### IMPROVEMENT - MEDIUM: the new test moved global settings without restoring them (fixed in 302aa422d)
authorization_magic_link_registration_test.exs wrote `allow_registration`, `magic_link_registration_enabled` and `qr_login_enabled` with no `on_exit`. DB writes roll back with the SQL sandbox, but several async tests in the suite start a globally-registered settings cache (`start_supervised!` on `PhoenixKit.Cache.Registry` / `PhoenixKit.Cache`), through which a write can outlive its test's rollback and flake a concurrent reader — the sibling settings tests restore what they mutate (settings_reset_test.exs, users_settings_page_test.exs). Fixed with a module-level setup capturing the previous values and an `on_exit` restoring them.

### IMPROVEMENT - MEDIUM: pre-existing, in the form the PR touched (recorded, not fixed)
authorization.html.heex carries other pages' keys as hidden inputs bound to the mount-time `@saved_settings` snapshot (project_title/site_url/formats, allow_registration, new_user_default_*), and `update_settings/2` writes every submitted key — so saving this page rewrites those keys from the snapshot: a change another admin made on Users/General while this page was open is silently reverted. Not introduced by #1165 and not fixed here (it needs a decision about which keys the form may submit; `@required_form_keys` must still be carried for validation). Recorded for the maintainer.

### Review-claim correction
The other review's "opening and closing registration in the same form before saving" bullet describes a trigger that cannot fire on this page: `allow_registration` is not editable there (a hidden input mirroring `@saved_settings`), so the box never unlocks mid-form. The mechanism it relied on (`validate_settings` re-assigning submitted params) is real; the trigger is not. No code change needed.

## Runs

- `mix precommit`: passed (compile warnings-as-errors, `deps.unlock --check-unused`, `test.compile`, format, credo --strict, dialyzer, 1791 JavaScript tests).
- Full `mix test` on a fresh scratch database (the shared `phoenix_kit_test` holds leftovers from earlier runs and fails ~1900 clean-DB assertions): 20,776 tests, 3 failures — all three terminal-detection tests in test/mix/tasks/ that pass when stdin is a real non-terminal (14/14 verified with stdin from /dev/null); at the default max-cases 32 this shared Postgres flakes ~1900 tests, 1887 of which pass on re-run, so the suite was run bounded (PGPOOL=20 --max-cases 8) on a fresh database per the AGENTS.md shared-server note.
