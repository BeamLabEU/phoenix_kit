# PR #1092 — user_avatar_group, row-menu value picker, language slot, CTA styles, pick-by-ID; sign-in redirect fixes

**Author:** mdon · **State:** merged at `e1c67d5e2` · **Reviewed:** 2026-12-22 by Mistral Vibe
(at HEAD; two read-only explore passes — auth/sign-in, UI/components/JS — plus verification of
every finding against the producing code). Several findings were in files this PR touched but
may predate it (the explore sandboxes could not run git); they are fixed regardless.

**Verdict:** six real problems found and fixed — one crash, one bot-check bypass, two stale-gate
gaps, one lost-destination bug, one silently-lost pick, one privacy leak. The JS bundle triad,
menu cache, kill-switch semantics, pick-by-ID authorization and redirect guards all check out.

## Findings

### 1. BUG - HIGH — an IPv6 visitor crashed the magic-link registration completion mount
- **Where:** `lib/phoenix_kit_web/users/magic_link_registration.ex` (mount)
- **Problem:** the mount extracted the peer with a hand-rolled case: `%{address: {a,b,c,d}}` for
  IPv4, `%{address: address} -> to_string(address)` for anything else. A peer address is an
  `:inet` tuple; an IPv6 peer is an **8-tuple**, and `String.Chars` is not implemented for
  tuples — `to_string/1` raised `Protocol.UndefinedError`, so every IPv6 visitor clicking a
  valid registration link got a 500 on the initial GET and a crash-loop on connect. Every
  sibling page uses `PhoenixKit.Utils.IpAddress.extract_from_socket/1`.
- **Fix applied:** the mount now uses `IpAddress.extract_from_socket/1` (formats any tuple via
  `:inet.ntoa`, unmaps IPv4-mapped addresses, reads the forwarding headers like every other
  page, answers "unknown" with no peer data).
- **Test:** "magic-link registration mounts for an IPv6 peer" (2001:db8::1; asserts the
  formatted assign).

### 2. BUG - MEDIUM — a forged `validate` event retargeted the registration-link resend exemption past Turnstile
- **Where:** `lib/phoenix_kit_web/users/magic_link_registration_request.ex`
  (`handle_event("validate")`, `resend_of_sent?/2`)
- **Problem:** the resend exemption (the success screen has no widget, so a re-send to the same
  address skips the bot check) compared the submitted address against `assigns[:email]` — which
  **every `validate` event overwrites unconditionally**. After one solved challenge for address
  A, a hand-made `validate` with email B then `send_magic_link` with B read as a resend of the
  checked address: the link was mailed to B with no Turnstile. Bounded only by the rate limiter.
- **Fix applied:** the address that passed `BotCheck.run` is kept in its own assign
  (`:bot_check_passed_email`, set only in the post-check branch); `resend_of_sent?/2` compares
  against that, so a forged `validate` cannot retarget the exemption.
- **Test:** in `turnstile_test.exs` with the fake Cloudflare plug on — "a forged validate cannot
  retarget the registration-link resend exemption" (A solves, forged validate to B, submit B →
  no mail to B).

### 3. BUG - MEDIUM — the registration kill-switches were checked only at mount, not on submit
- **Where:** `magic_link_registration_request.ex` (`send_magic_link` re-checked
  `allow_registration` but not `magic_link_registration_enabled?`),
  `magic_link_registration.ex` (the completion `save` re-checked neither)
- **Problem:** an admin flipping a switch off did not stop an already-open tab from mailing
  registration links or creating + logging in the account — exactly the "closing registration
  has to close the submit, not only the entrance" rule `registration.ex` sets.
- **Fix applied:** both submits re-check both switches, answering with the same words and
  redirects the mounts use. (The context functions `send_registration_link/3` /
  `complete_registration/4` still check neither — they are also called by fixtures and imports;
  the public doors are the enforcement points. Recorded.)
- **Test:** "magic-link registration submit re-checks the switches" (flip mid-session → submit
  redirects, no mail).

### 4. BUG - MEDIUM — `return_to` died across the magic-link registration email round-trip
- **Where:** request page → context mailer → verify controller → completion mount/form
- **Problem:** the request page read `?return_to=` (local_path?-guarded) and threaded it to
  sibling links, but the emailed URL carried nothing, the verify controller dropped it, the
  completion mount never assigned it and the form had no hidden field — a visitor sent to sign
  up from a protected page landed on the default post-registration page. (The form's
  `@form_fields` whitelist already allowed `return_to`, and the session controller already
  honors a POSTed `user[return_to]` — only the threading was missing.)
- **Fix applied:** five small edits — `registration_link_url/2` appends
  `Routes.return_to_query/1` (self-sanitizing); `send_registration_link/3` takes
  `return_to:` opt; the request page passes its assign; the verify controller carries it into
  the completion redirect; the completion mount assigns it (local_path?-guarded) and the form
  renders the hidden `user[return_to]` field, which the session controller already honors.
- **Tests:** "carries return_to from the request to the completion form" (email body, verify
  redirect, hidden field) and "verify ignores a non-local return_to".

### 5. BUG - MEDIUM — pick-by-ID and double-click bypassed the wrapper's `on_select`; the pick was silently lost
- **Where:** `lib/phoenix_kit_web/live/components/media_selector_modal.ex`
  (`confirm_selection/1`, reached from `pick_entered_file/2` and `quick_confirm`)
- **Problem:** the private `confirm_selection/1` delivered via the `:notify` assign or the
  default `send(self(), {:media_selected, ...})`. `UserMediaSelectorModal` delivers through
  `on_select` (`send_update`) in its **event override** for "confirm_selection" — but the
  pick-by-ID and double-click paths call the private function directly, so on the profile
  page's avatar picker (`:own`, `on_select` set, `notify` nil) a valid ID entry closed the
  modal, sent a stray message the host swallowed, and never opened the crop editor; the picker
  reopened on the next keystroke. The Confirm *button* worked (its event hits the override) —
  only the ID-entry and double-click paths were broken.
- **Fix applied:** `confirm_selection/1` now honors `on_select` first (same contract and
  precedence as the wrapper's override), then `notify`, then the default message.
- **Test:** "a picked id reaches the wrapper's on_select instead of the default message"
  (wrapper host + target component; asserts the send_update delivery and no stray message).

### 6. BUG - MEDIUM (privacy) — the people picker rendered Gravatar email-hash URLs to any viewer
- **Where:** `lib/phoenix_kit_web/components/people_picker.ex` (`face/1`)
- **Problem:** the single-user branch used `<.user_avatar>` whose `gravatar` defaults to `true`
  with no scope gate, and the group branch passed `gravatar={true}`, explicitly overriding
  `user_avatar_group`'s scope gate. Any viewer who could render a picker received
  `gravatar.com/avatar/<md5(email)>` for every listed account without a picture — the same bug
  class #1046 and #1067 fixed elsewhere; the established rule (person_chip, user_avatar_group,
  Mentions.Users) is Gravatar only with the "users" permission.
- **Fix applied:** the picker takes a `scope` attr (documented; default nil), threads it through
  chip/option/face, and `face` shows Gravatar only when
  `Scope.has_module_access?(scope, "users")` — fail-closed for a caller that passes no scope (a
  LiveComponent never sees its parent's assigns). The group branch now passes `scope` and lets
  the component's own gate decide instead of overriding it.
- **Tests:** "faces show no Gravatar to a viewer without the users permission" and "…to a viewer
  holding the users permission" (search row with an email and no picture).

## Recorded, deliberately not fixed

- **The login page's "Forgot your password?" link** carries neither `return_to` nor the typed
  email, unlike its siblings (nitpick; UX consistency).
- **`log_in_user/4`'s fallback clause** skips `Auth.sign_in_refusal/1` for any non-`%User{}`
  argument; all current call sites pass User structs, so it is latent (nitpick).
- **`CTA.safe_action/1` is stricter than a browser** for a relative reference with a space
  before a colon (safe direction; cosmetic).
- **The context functions check no registration switch** (see finding 3) — the doors do now.

## Checked, fine

- **Redirect guards:** every user-influenced redirect in the chunk goes through
  `Routes.local_path?/1` / `post_auth_path` / `return_to_query/1`; no open redirect found.
- **Pick-by-ID authorization:** `visible_file?/3` mirrors the listing scope-for-scope; unknown
  vs out-of-reach IDs read the same; forged `submit_id_entry`/`open_id_entry` with the feature
  off are refused; the form has a unique id.
- **JS bundle triad:** ADMIN_HOOKS ≡ admin-file keys ≡ admin_split test list (44 each); the
  admin file registers only into `PhoenixKitAdminHooks` with double-load guards; listener order
  and Escape consumption pinned by the JS tests.
- **MenuCache:** key covers everything the badge count reads; all mutations clear synchronously;
  falls through to the DB with the cache down.
- **Notifications kill-switch:** `shown?/0` (cached) vs `enabled?/0` (uncached) treat "false"
  and false identically; settings writes invalidate the cached key.
- **Magic-link tokens:** single-use, expiry, rate-limit-before-lookup, uniform anti-enumeration
  answers; `remember_me` never hardcoded.
- **Tests at HEAD:** auth_flows (95), turnstile (31), email_carry + magic_link_follow (53),
  people_picker (20), media_selector_id_entry (15), avatar_editor (8), user_avatar_group and
  the SES suites from the earlier reviews — all pass; `mix compile --warnings-as-errors` and
  `mix credo --strict` clean on the touched files.
