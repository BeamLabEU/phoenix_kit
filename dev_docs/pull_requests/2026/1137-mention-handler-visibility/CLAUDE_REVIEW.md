# PR #1137: Fix mention notifications reaching people who cannot open the record

- **Author:** alexdont
- **Reviewed at:** `446556a90`, 2026-12-28, based on current `main` (`e9e916e7a`)
- **Verdict:** good to merge with the fix below.

## What was checked

- **Each rule matches its page.** `file` is `MediaDetail`'s rule (private library: `Libraries.can?/3`; otherwise the
  `media` key and `restricted_viewer/1`), `user` the `users` key, `integration` the `integrations_system` key and
  `:system` rows only.
- **It fails closed.** No person, an unknown one, a bad uuid or a raise all answer "may not open".
- **Delivery asks again.** `still_visible?/2` uses the same callback, so a queued email drops the quote after access
  is lost.
- **The `@user` chip is still public** (`@public_types` is asked first).

## Findings

### BUG - MEDIUM: with the role switcher on, people who may open the record were not told (fixed)

`Mentions.viewer_scope/1` built `Scope.for_user(user)`. A user read by uuid carries no session, so with
`role_switcher_enabled` the scope holds only their **default** role. Someone whose second role opens the page got no
bell and no email, where before this PR they got a ping. There is no session to ask about a ping, so the scope now
holds every role (`narrow: false`), as the API's owner checks do.

### NITPICK: a deactivated account still counted as someone who may open it (fixed)

`viewer_scope/1` now answers `:error` for one, as the projects handler does.

Both are locked by tests in `handler_visibility_test.exs`, seen failing without the fix. A comment in `mentions.ex`
that said only projects answers the check is corrected.

### Follow-up outside this repository

`phoenix_kit_posts` #30 has its own private `viewer_scope/1` with the same narrowed scope, so the first finding applies
there too.

## Behaviour to know for the release notes

Someone mentioned in a comment on a file, a user or an integration who may not open that page is no longer notified at
all. The `@` picker still offers them (the PR says so), so the author is not told.

## Tests

Run together with #1134: see the review of #1134 for the numbers.
