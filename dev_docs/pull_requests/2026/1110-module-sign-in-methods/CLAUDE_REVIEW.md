# PR #1110 — Let a module add its own sign-in method to the log-in and registration pages

**Author:** timujinne · **State:** open, merged onto `main` (PR head `5fe37b07d`, 5 commits) · **Reviewed:** 2026-12-20

**Verdict:** sound, merged. The code itself has no bug: the button is a validated, escaped plain link,
and nothing on the pages decides who gets in. The weak point was the written contract for the
module's controller, which is where the whole sign-in happens. It listed three duties and left out
the one that matters most on a fresh install: the first-Owner claim. A module written to that
contract would have made the first visitor through its door the site's Owner. The contract is now
complete in the code docs and in the guides. No code changed.

## Findings

### IMPROVEMENT - HIGH: the controller contract left out the first-Owner claim and the sign-up rules — fixed (docs)

`PhoenixKit.SignInMethod`'s "What the module's controller must do" and the
`c:PhoenixKit.Module.sign_in_methods/0` doc named three duties:

- check `enabled?/0`;
- pass `return_to` to `log_in_user/4`;
- respect `allow_registration`.

`Auth.register_user/3` treats a call with neither `first_owner:` nor `site_wide: true` as trusted
code (`Setup.resolve/1` → `:allow`). So an eID module that follows the contract and calls
`register_user(attrs, ip)` on a site with no Owner yet makes the first anonymous visitor the
Owner. This is the landmine CLAUDE.md names under "Public sign-up never makes the first Owner
without proof".

The contract now also lists:

- the rate limit before any lookup;
- sign-in only through `log_in_user/4` (`Auth.sign_in_refusal/1`);
- for a sign-up: `first_owner: Setup.claim_from_conn(conn)`, `site_wide: true` and
  `enforce_registration_account_type/2`.

It is in `sign_in_method.ex` and `module.ex`, the login guide has a new section "Sign-in methods
from modules", and `external-module-development.md` has a "Sign-in methods" paragraph.

### IMPROVEMENT - MEDIUM: `return_to` across a multi-request flow — fixed (docs)

"Pass it on in the params to `log_in_user/4`" works only when one request both starts and ends the
flow. An eID flow (start → wait → finish) loses it unless it is kept in the session, as OAuth keeps
`:oauth_return_to`. The contract now says so, and says to check it with `Routes.local_path?/1`.

### IMPROVEMENT - MEDIUM: the button's URL drops the page's language — documented, not changed

The `href` is `Routes.path(method.path, locale: :none)`, like OAuth's. A visitor on
`/et/users/log-in` who clicks the button reaches the module's own pages (a verification code page,
say) in the default language. `log_in_user/4` also sees no page locale on that request.

This is not changed in code. Whether the module's route exists under the locale scope is up to the
module, and emitting a locale for a route that does not have one would 404. The PR also pins the
locale-less URL with a test. The login guide now says the module must carry the language itself.
The future option is a `localized: true` field.

### NITPICK: duplicate ids are dropped across pages

`all_sign_in_methods/0` drops a duplicate id before `list/1` filters by page. A `:register`-only
method can therefore hide another module's `:login`-only method of the same id. The field doc now
says ids are global.

### NITPICK: "at most one warning per module" is per node lifetime

`warn_once/2` keys on `:persistent_term` and never clears. The field doc now says "while the node
runs".

## Checked and holds

- **Path.**
  - `check_path/1` goes through `Routes.local_path?/1`, which refuses `//`, `/\` and control
    characters.
  - It refuses `?` and `#`, so appending `Routes.return_to_query/1` stays well-formed.
  - It refuses a `..` segment in any spelling (`%2e`, either case, `/` or `\`).
  - `javascript:` and absolute URLs fail the leading `/` test.
- **Markup.**
  - The label must be a plain binary (a `{:safe, _}` tuple is refused) and renders escaped.
  - Icons are held to `hero-[a-z0-9-]+` and ids to `[A-Za-z0-9][A-Za-z0-9_-]{0,63}`.
  - No inline script, style or handler was added. The link is `<.link href>`, a full navigation.
- **Disabled modules.** A module's methods are asked for only after `module_enabled?/1`, and a
  raise, throw or exit there reads as disabled. A test confirms a disabled module's callback is
  never called.
- **Bad entries.** Unknown keys, a non-list return, or a raising label or `visible` are skipped
  with a bounded warning. The page never crashes. An older core without the callback is skipped by
  `function_exported?`.
- **Sessions.** No new code mints a session.
- **Registration off.** The registration page redirects before the methods are assigned.
- **Gettext.** No new core strings.
- **Tests.** Exact hrefs, ordering, the `visible` context, labels resolved once, the locale on both
  renders, and the `return_to` sanitising. None of them would pass without the feature.

## Run

- Follow-up: a1eeb641c ("Update the module sign-in method contract: first Owner, rate limit,
  return_to across a flow").
- `sign_in_method_test.exs` and `sign_in_methods_pages_test.exs`: 60 tests, 0 failures.
- The full suite and `mix precommit` were run after all three PRs; see #1111's review.
