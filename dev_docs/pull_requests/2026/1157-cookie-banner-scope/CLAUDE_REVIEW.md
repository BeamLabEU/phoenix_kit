# PR #1157: Fix the cookie banner ignoring "Hide for authenticated users" on core's pages

**Author:** mdon
**Reviewer:** Claude
**Date:** 2026-12-30
**Reviewed at:** 50f16a928 (open)
**Verdict:** good to merge

## Review

- The three calls changed are all the `cookie_consent` calls in core. The attribute name is the one Legal's component declares, and each layout already reads the same assign elsewhere.
- A page without a scope passes `nil`, which Legal treats as a visitor, as before.
- With the banner left out, `phoenix_kit_consent.js` does nothing: its `autoInit` starts only from a rendered `#pk-consent-root`.

No bugs found.

### NITPICK: a comment in Legal goes stale

`cookie_consent.ex` in `phoenix_kit_legal` says of the account marker that core's layouts do not pass the scope. phoenix_kit_legal#30 updates the settings help but does not touch that file. Not fixed here: it is another repository.

## Verification

#1156 and #1157 merged together onto main (c0d5114d9):

- The PR's test reads the templates and does not render them. A temporary test with a stand-in for Legal rendered the dashboard and root layouts: the banner received the signed-in user's scope, and a visitor's page rendered without one. The admin layout's call was checked by reading only. The real Legal package was not run.
- `test/phoenix_kit_web/components`: 2,249 tests with the stand-in loaded, 1 failure, the admin header snapshot. The stand-in caused it by switching the Legal branch on; the snapshot passes without it.
- The full `mix test` was not run: the change is one attribute in three templates and a moduledoc.
- The steps of `mix precommit`: compile, unused deps, test compile, format, credo, dialyzer and the 1,765 JS tests all pass (dialyzer and the JS tests were run separately, after a time limit stopped the first run).
- Not opened in a browser.
