# PR #1115: Record how an account's email address was proven

**Author:** timujinne · **State:** merged at `245d8f5a1` · **Reviewed:** 2026-12-23 by Claude, on `main` at `18732ee25`

**Verdict:** sound design, one real hole, now fixed. The proof is written under a row
lock, never cast from input, dropped with the address, and read strictly (an unknown
option raises). The rotation deletes every token, so a pending email-change link does not
survive it. The mailed reset drops the linked chat before the ways in are counted. Both
kit LiveViews on the users topic handle `{:email_proven, …}`.

## Findings

### 1. BUG - MEDIUM: a provider account linked without proof left the `exclusive` mark (fixed)
- **Where:** `lib/phoenix_kit/users/oauth.ex`, `attach_to_existing_user/2`
- **Problem:** an OAuth sign-in with an address that matches an existing account links the
  provider account to it. For Facebook (its `verified` describes the account, not the
  address), or with `oauth_require_verified_email` off, the PR rightly writes no proof.
  It also left an existing exclusive proof as it was. Whoever holds that provider account
  can sign in from then on, yet `email_proven?/1` still answered true, for them too, and
  every later proof inherited the mark. A module that attaches guest orders on that
  answer would show them to a possible stranger.
- **Second route:** an unconfirmed account whose mailed reset had left an exclusive proof
  became confirmed, and so proven, through the same kind of link.
- **Reach:** needs Facebook sign-in, or the operator's switch turned off. Not reachable
  with Google or GitHub under the defaults.
- **Fix:** when the identity is new to the account and the provider did not vouch for the
  account's address, `EmailProof.withdraw_exclusive/1` takes the mark off, in the
  callback's transaction. The proof itself stands. A sign-in through a link that already
  exists changes nothing. Moduledoc and `guides/email-proof.md` say so.
- **Tests:** four in `email_proof_test.exs`: both routes (they failed before the fix), and
  two controls (an existing link, a link the provider vouches for).

### 2. IMPROVEMENT - MEDIUM: a password set by an administrator keeps the mark (fixed 2026-12-24)
- **Where:** `Auth.admin_update_user_password/3`
- **Problem:** afterwards somebody besides the holder knows the password, so "nobody but
  the holder has a way in" is no longer strictly true. The comment on
  `recount_module_ways_in/2` ("nobody but the holder could have added a credential since")
  assumes otherwise.
- **Fix (follow-up, 2026-12-24):** the mark goes, in the password's own transaction,
  unless the actor sets their own password. No actor counts as somebody else. The proof
  stands, and a mailed reset brings the mark back when no other way in is left. The cost:
  after a support password reset the person is unproven until then. Guide and docs say so.
- **Tests:** three in `email_proof_test.exs` (the first failed before the fix): set by an
  administrator and with no actor, then restored by a mailed reset; a refused password; the
  holder's own change.

The findings in `MISTRAL_REVIEW.md` were read and are not repeated here.

## Checks

Run on fresh databases, with the fix: 4524 tests in 280 files (users, auth, OAuth, web auth, doctor,
V242, CSP, release check), 0 failures, 6 skipped. `mix precommit` passes. The full suite
was not run.

Follow-up of 2026-12-24 (finding 2, with the #1117 follow-up): 3407 tests in 142 files
(proofs, passwords, OAuth, geolocation, users settings) on fresh databases, 0 failures.
