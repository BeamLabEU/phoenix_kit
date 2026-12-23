# PR #1115 — Record how an account's email address was proven

**Author:** timujinne · **State:** merged at `245d8f5a1` · **Reviewed:** 2026-12-22 by Mistral Vibe
(at HEAD, immediately after the merge)

**Verdict:** the core questions came back clean. No public endpoint derives a method or
the `exclusive` mark from request input; OAuth records `"oauth"` only when the provider
asserts a verified email **and** it matches the account's current address (Facebook
excluded); the reset page asserts `proves_address` only after token verification at
mount; `exclusive` is never caller-claimed — `EmailProof.record/2` inherits it from the
row under `FOR NO KEY UPDATE`; every proof-writing path goes through the new recording
(magic link both clauses, magic-link registration with `exclusive: true` only on an
account the flow just created, OAuth callback + after commit, mailed reset, email change
to the *new* address, confirmation link, external-proof API), while `welcome_email` and
`admin_confirm_user` correctly write none; proof is cleared on address change, unconfirm
and managed conversion; V242 is prefix-safe (schema-qualified, `IF NOT EXISTS`, no
indexes, core-owned table, manifest overlay pinned by `v242_test.exs`); session tokens go
only through `Sessions.Revocation`; the 1304-line exclusivity suite genuinely pins
behavior (every door kind, module failure modes `:raises`/`:nonsense`/`:hangs`/
`:database_error`/`:adds_late`/`:fails_late`/`:meanwhile`, blockers, `only_if_exclusive`
refusals, stale-struct reads, OAuth paths). One documentation fix applied; the rest are
recorded design decisions, not defects to slip fixes into.

## Findings

### 1. MEDIUM — the guide stated the post-commit recount unqualified; it is skipped inside a caller's transaction (fixed in the guide)
- **Where:** `guides/email-proof.md` (the `:count` callback section)
- **Problem:** the guide said "After the commit core counts once more, so a credential
  added while the rotation ran takes the mark back." But `recount?` is
  `not Repo.repo().in_transaction?()` (`lib/phoenix_kit/users/auth.ex`), the module
  ways-in are counted **before** the transaction, and the OAuth callback always holds
  one (`Revocation.transaction`) — so on that door a module credential re-added between
  the pre-transaction count and the outer commit keeps the mark. The skip is disclosed
  in `module.ex`'s `sign_in_credentials/2` doc and pinned as intended by
  `email_proof_exclusive_test.exs` ("a transaction of the caller's is not counted
  again"); only the guide overpromised. Since `email_proven?/2` defaults to
  `exclusive: true`, a host gating a handover on it in such a flow could hand data to an
  account a stranger can still enter — via a race, not a forgery.
- **Fix applied:** the guide now states the in-transaction exception explicitly and tells
  a host gating a handover in such a flow to count once more itself after the commit.

### 2. MEDIUM (recorded, deliberate) — `unsolicited_mail_allowed?/1` still gates on `confirmed_at`, not on the proof model
- **Where:** `lib/phoenix_kit/users/auth.ex` (`unsolicited_mail_allowed?/1`)
- **Problem:** the gate is `managed_by_members → true`, `confirmed_at` set → true, else
  the `require_email_confirmation` setting; it never consults `email_proven?/2`, though
  its own doc says mail goes "only to an address somebody has proven" and the PR's
  central claim is that `confirmed_at` proves nothing (an administrator sets it). Every
  unsolicited mail still goes to an admin-confirmed or pre-V242 account whose address
  nobody proved.
- **Why not changed:** gating on the proof would silence alerts for **every** existing
  account (no backfill) — a deliberate compatibility decision, not an oversight. What is
  owed is a doc reword or an explicit accepted-gap note; changing the gate itself is the
  PR owner's call.

### 3. LOW (recorded) — the post-commit recount re-asks only modules, never API keys
A key minted concurrently with a rotation blocks on the row lock and inserts immediately
after the commit; nothing re-checks keys after commit, so `exclusive: true` can coexist
with a live Settings→API key. Only an authorized minter (the holder or an admin holding
`api`) can race this, and the docs disclaim promises ("`[]` is what could be seen now,
not a promise") — but the mark is then factually wrong. Recorded for the owner.

### 4. NITPICK (recorded) — `EmailProof.record/2` / `new/3` accept any binary method
No validation against `EmailProof.methods/0` (contrast `proof_options!`, which raises on
an unknown method): a typo'd method is written and accepted by nobody. Defense-in-depth
only — verified that no public endpoint reaches a method from user input, and `record/2`
never lets the caller claim `exclusive`.

### 5. NITPICK (recorded) — the unconfirmed clause of `confirm_user_from_external_proof/2` skips `resettable?`
Called on an unconfirmed `api_only` / `managed_by_members` row it confirms and rotates
credentials instead of refusing with `:api_only_account` / `:managed_organization` as its
`@spec` advertises. Pinned as intended by a test, unreachable from the magic-link/OAuth
doors (both refuse those rows first), and no proof is recorded — the model is not
weakened. Worth a doc line, or the check, at the owner's choice.

### 6. NITPICK (recorded) — `broadcast_email_proven/2` puts the full `%User{}` on the per-user topic
`without_session_fields/1` strips only the four session-loader fields, so
`hashed_password` and `custom_fields` ride along to `phoenix_kit:user_email_proven:<uuid>`
(`redact: true` affects `inspect`, not the struct). Low: the same pattern as the
pre-existing `user_confirmation_topic`, and the proof payload itself is minimal. Sending
uuid + proof only on the per-user topic is the obvious tightening.
