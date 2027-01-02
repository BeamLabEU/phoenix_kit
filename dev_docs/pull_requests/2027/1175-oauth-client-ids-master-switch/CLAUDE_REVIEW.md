# PR #1175: Fix the sign-in providers' client IDs being lost when OAuth is switched on again

- **Author:** timujinne
- **Reviewed:** 2027-01-02, head `0caeded77`, based on `main` at `5716b03ab`; the PR was open
- **Verdict:** good to merge, no changes needed.

## Checked

- The bug is real. The credential fields are in the form only while the master switch is on,
  and `validate_settings` replaced `@settings` with what the form submitted. With `main`'s
  `authorization.ex`, 8 of the 15 new tests fail; with the PR's they all pass.
- An ID emptied on purpose stays empty. A submitted `""` wins in both merges, and
  `Settings.update_settings/2` returns every submitted key, so `keep_absent_ids/2` after a
  save cannot bring the old ID back.
- An ID typed with spaces is trimmed when it is saved after the switch-off:
  `add_unsaved_ids/2` runs before `trim_oauth_secrets/1`.
- An untouched ID is not written. `settings` and `saved_settings` hold the same value for it
  at mount and after every save.
- Writing an absent ID cannot switch a provider on. `auto_enable_if_has_credentials/2` acts
  only when the provider's switch is missing from the params, and the three provider switches
  are always in the form.
- The IDs are the only values lost this way. The other fields of the form are rendered
  whatever the master switch says, and the secrets have `preserve_unset_secrets/2`.

## Findings

None against this change. Both points below are on `main` too, and the author names them in
the PR. They are not fixed here.

- **IMPROVEMENT - MEDIUM: a half-typed secret can replace the stored one.** The page restores
  a blank secret from what was typed last, and `validate_oauth_secret_formats/1` looks only at
  the submitted fields. So "abc" typed and erased, or left behind when OAuth is switched off,
  is saved over a working secret. A blank secret does not say who emptied it (the field is
  rendered with `value=""`), so the page cannot simply take blank as "erased". A possible
  fix: when the secret field is blank and the value the page holds fails the format check,
  fall back to `saved_settings`.
- **NITPICK: an old tab can put old secrets over newer ones.** Every save writes the page's
  copy of the three secrets. `add_unsaved_ids/2` avoids this for the IDs; the same comparison
  with `saved_settings` would do it for the secrets.

## Runs

On the PR head, with a fresh database:

- The `live/settings` tests and the other tests that open this page (passkeys, login attempts,
  Turnstile): 587 tests, 0 failures.
- Every step of `mix precommit`, run separately: compile, unused deps, test compile, format,
  credo, dialyzer and the JavaScript tests. All passed.
- Not run: the full suite (the change is in one LiveView; the author ran it), a real browser,
  and a sign-in at a real provider.
