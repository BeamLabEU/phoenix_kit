# Login & Registration

Full reference for the auth surface: session persistence policy, post-auth
destinations, the email-confirmation toggle, and the traps each one hides.
Authentication policy settings live on the admin **Users settings** page (`/admin/settings/users`).

## Country and date formats

`User.country` is an optional ISO 3166-1 alpha-2 code, stored uppercase and validated
against `BeamLabCountries`. The profile and admin user forms edit it; it is separate
from the GeoIP `registration_country` and from any custom field named `country`.
New registrations start with a recognized registration country, while V221 leaves
existing profiles untouched.

`PhoenixKit.Users.FormatCountry.resolve/1` chooses the user's country, then their
organization account's country, then their registration country, then General
Settings → **Default Country for Formats** (`format_country`). Unknown codes are
skipped. With none set, date helpers keep the site's `date_format`.

The auth plugs, LiveView mount hooks and embedded identity helper set the viewer.
The country is resolved on first use; scope refreshes and profile saves reset it.
The site-default fallback follows the settings cache, including in an open LiveView.
Date helpers given a user format for that user; helpers without one format for the
current viewer. Time formats and date input parsing still follow the site settings.

## Session persistence

One site-wide policy, two settings, and a visible per-user choice.

| Setting | Default | Effect |
|---|---|---|
| `remember_me_enabled` | `true` | Master switch. Off hides the checkbox on every auth form **and** hard-blocks the cookie inside `maybe_write_remember_me_cookie/3`. |
| `remember_me_default` | `true` | Whether that checkbox starts **checked**. Users untick it for a session-only login. |

Enforcement lives at the cookie writer, not at the call sites, so the policy
holds by construction: with `remember_me_enabled` off, no caller — nor a forged
`remember_me` param — can leave a persistent cookie.

Every flow with a UI (password login, registration, magic-link completion, QR
handoff) renders the same pre-checked "Keep me logged in" box. A passkey is
used on the sign-in page itself, so it carries that page's box. Flows with
nothing to tick — **magic-link login** (arrives from an email) and **OAuth**
(external round-trip) — call `Auth.remember_me_params/0` and follow
`remember_me_default`.

Read the policy through `Auth.remember_me_enabled?/0` /
`Auth.remember_me_default?/0`. Never hardcode `%{"remember_me" => "true"}` at a
call site — magic-link and OAuth both used to, which is how they drifted from
the rest.

**Why it defaults on.** Registration used to force a session-only login: the
session rode the plain browser-session cookie, which mobile browsers drop when
they evict the tab, so users who registered on a phone were silently logged out
overnight. Their 60-day session token was valid the whole time — nothing
referenced it.

The two registration LiveViews track the checkbox across `phx-change="validate"`
re-renders (`assign(:remember_me, user_params["remember_me"] == "true")`).
Without that the box would snap back to the site default on the next keystroke,
and the value the user sees would disagree with what `phx-trigger-action` POSTs.

> ⚠️ In the settings UI, do **not** mark a `<.checkbox>` `disabled` to express
> "this doesn't apply right now". The component pairs the box with an
> **un-disabled** hidden `value="false"` input, so a disabled box still submits
> `false` and silently rewrites the stored setting on save.

### How long a session lives

A session expires after **60 days without use**, not 60 days after sign-in
(V239, `PhoenixKit.Users.Auth.SessionValidity`, the one definition). Each
session row has `inserted_at` (the sign-in; never moves) and `last_used_at`
(moved by `Auth.touch_session_tokens/1`); every expiry check reads
`coalesce(last_used_at, inserted_at)` through the module's query macros.

- **Who renews.** `PhoenixKitWeb.Plugs.Integration` (a host's own pages), the
  fetch plugs, and the connected LiveView mount. HTTP keeps a marker in the
  session (`pk_session_used`: time + token hash), so a browser asks the database
  at most once a day; the `UPDATE` is conditional on the row being alive and a
  day old, so it never revives an expired session and writes a row at most once
  a day. A failure serves the request anyway.
- **What a use renews.** The active token and the stack's root
  (`MultiSession.tokens_in_use/1`), plus an acting session's person session.
  Other accounts in the stack age out 60 days after their last use.
- **Cookies.** The renewing HTTP request re-issues the remember-me cookie and the
  accounts mirror with a fresh 60 days, only when the browser sent the
  remember-me cookie, `remember_me_enabled` is on, and the remembered token is
  in this session and alive. Never created for a session-only sign-in.
- **No absolute cap, no setting.** The expiry is computed at read time, so
  changing the period would revive expired sessions or end live ones at once.
- **What still reads `inserted_at`:** the passkey freshness window (15 minutes
  from the real sign-in, however recently used), the handoff's inherited age, and
  "Created" in the sessions lists.

## What the signup page may create

Two settings, and the second only exists while the first is on.

| Setting | Default | Effect |
|---|---|---|
| `enable_organization_accounts` | `false` | Master switch for organization accounts — the columns, tabs and pickers throughout the admin area. |
| `registration_account_type` | `"choice"` | What the **public** signup forms may create: `"choice"`, `"person"` or `"organization"`. |

Read both through `Auth.registration_account_type/0`, which collapses them into
one answer — it returns `"person"` whenever organization accounts are off, so no
caller has to ask two questions:

| Mode | Signup page | Shape it serves |
|---|---|---|
| `"choice"` | Personal / Organization picker | Mixed consumer + business. The shipped default, and what an install that never touched the setting keeps. |
| `"person"` | no picker, always a person | Organizations exist, but only an admin creates them. |
| `"organization"` | no picker, Organization Name **required** | B2B: there is no personal account to open, and staff join by invitation. |

An organization account **is a user row** (`account_type: "organization"`, an
`organization_name`, no first/last name); staff are person rows carrying its
`organization_uuid`. So in `"organization"` mode the company registers itself
and then invites its people — nothing on the public form ever produces a
personal account.

> ⚠️ **The hidden `<select>` is not the control.** `registration_changeset/3`
> casts `account_type` and `organization_name` straight from the payload, and a
> `phx-submit` payload is whatever the client sends. Enforcement is
> `Auth.enforce_registration_account_type/2`, applied inside each form's
> `form_params/2` allowlist — the same arrangement as
> `maybe_write_remember_me_cookie/3`. Before it existed, a forged
> `user[account_type]=organization` created an organization account on a site
> with organization accounts switched off entirely.

`"choice"` mode normalises anything that is not `"organization"` to
`"person"` rather than passing it through: the registration changeset has no
`validate_inclusion` of its own, so an unknown string would otherwise reach the
insert and come back as a CHECK-constraint 500 instead of a validation error.

**Both registration forms honour it.** The magic-link completion form has no
picker at all, so it renders the Organization Name field exactly when the mode
is `"organization"` (and drops the first/last-name fields there — an
organization has neither).

**An organization invitation overrides the mode**, pinning the visitor to
`"person"`. Letting an invitee pick "Organization" would create a *second*
organization, and an organization account cannot hold an `organization_uuid`
(`validate_organization_fields/1` nils it), so the invitation could never be
redeemed afterwards.

A LiveView test that submits the signup form needs
`start_supervised!(PhoenixKit.Admin.SimplePresence)` — a **connected** mount
tracks the anonymous visitor, and the suite does not start what a host app
supervises.

## The first Owner

Public sign-up never makes the first registrant the Owner (`PhoenixKit.Users.Setup`,
policy `config :phoenix_kit, first_owner: :auto | :token | :open`, default `:auto`).
While no active Owner exists, the kit's three sign-up doors — the registration form,
magic-link registration (request and completion) and OAuth sign-up — **refuse** a
registration that proves nothing; the proof is the one-time setup token from the boot
log (`/users/register?setup=TOKEN`, consumed by the grant, hashed in the setting
`first_owner_setup_token_hash`, replaced at every boot while there is no Owner) or, under
`:auto`, a dev server (`Mix.env() == :dev`) reached at a loopback host from a loopback
peer (on the LiveView doors that peer comes from the socket's `:peer_data` and
`:x_headers`, which the endpoint's `connect_info` must both declare — a missing
header list is not an empty one; the HTTP doors use the adapter's TCP peer, not
`conn.remote_ip`; the TCP peer and every forwarded address must be loopback, so a
Docker or LAN peer forwarding `127.0.0.1` is not local). Each door builds its claim with `Setup.claim_from_socket/2` in
`mount/3` (the peer is readable only there) or `Setup.claim_from_conn/2`, and passes it
as `first_owner:` to `Auth.register_user/3`.

- ⚠️ **A new sign-up door passes `first_owner:`.** `register_user/3` holds a request
  with `site_wide: true` and no `first_owner:` to the public claim, and lets any other
  code-level caller (seeds, fixtures, imports) make the first user Owner (`:allow`).
  `admin_create_user/2` passes `:deny`.
- The decision is taken twice: `Setup.check_registration/1` before the insert (so a
  refused sign-up leaves no account), then `Setup.grant_first_owner?/2` inside
  `Roles.ensure_first_user_is_owner/2` under the Owner-role lock, which consumes the
  token. A token lost to a race there (rotated or spent between the two checks) is
  refused like no token: `ensure_first_user_is_owner/2` answers
  `{:error, :setup_required}` and the registration transaction rolls back the insert, so the address stays free for the real setup.
- The boot task writes its token under the same lock (`Setup.refresh_setup_token/0`),
  so no token is minted after another node committed the first Owner.
- The console: `mix phoenix_kit.create_owner EMAIL` / `Setup.create_owner/2`.

## Post-auth destination

One resolver — `Routes.post_auth_path/1` — takes candidate destinations in
priority order, returns the first that passes `local_path?/1`, and falls back to
the `after_login_path` setting, then to `/admin`.

Precedence everywhere:

```
explicit return_to  >  after_registration_path  >  after_login_path  >  /admin
   (?return_to= param, or the         (registration only;
    :user_return_to a gate stashed)    empty = fall through)
```

The tail used to be a bare `"/"` — the host's home page, a route core cannot
declare and many hosts never route, so it 404'd. It is now `/admin`, which core
declares unconditionally and which admits every authenticated visitor (one
holding no rights is greeted and shown nothing else). With a `:context` the
resolver still prefers a better destination and only falls through to the
landing when nothing else resolves; see `Routes.safe_destination/2`.

`log_in_user/3` honors a `"return_to"` in its params map as well as the session
key — the OAuth callback had always passed one there and it was silently
dropped, so an OAuth login started from a protected page landed on the default.

Both settings are validated as local paths on save **and** re-guarded at read
time, so a hand-edited database row cannot turn a post-auth redirect into an
open redirect.

### Loop and lockout guards

`after_login_path` / `after_registration_path` are additionally refused when
they point at a page that *bounces an authenticated visitor* — every auth page
plus **`/users/log-out`**, which is a real GET route: set it and every
successful login signs the user straight back out, locking out the admin who
set it. `Routes.auth_page?/1` is the single predicate (over one `@auth_paths`
list covering log-in, log-out, register, confirm, magic-link, qr-login and
reset-password) and is applied at all three points: `Setting.SettingsForm` on
save, `Routes.after_login_path/0` and `Session.maybe_store_after_registration_path/1`
on read (`update_setting/2` bypasses the changeset), and
`Routes.post_auth_path/1` on each **candidate** — `?return_to=` is the least
trusted input of the three, and `?return_to=/users/log-out` planted in any auth
link would otherwise sign the user out the instant they signed in.

> ⚠️ **`Routes.local_path?/1` is the only redirect guard in the codebase.** It
> rejects `//`, `/\`, and **ASCII control characters**. The control-character
> rule is load-bearing: browsers strip tab/CR/LF while parsing a URL, so
> `"/\t/evil.example"` reaches `window.location` as `//evil.example` — a
> cross-origin navigation. `Phoenix.Controller.redirect/2` blocks those itself,
> but LiveView's `validate_local_url!` only rejects `\\` and a leading `//`, so
> **any** LiveView `redirect(to: ...)` of user-influenced input must go through
> `local_path?/1`.

### Carrying `return_to` between auth pages

Every route that can start a login threads the pending destination:
`Routes.return_to_query/1` appends it to the links between login, register,
magic-link, QR and the OAuth buttons, the passkey's one-time finish link carries it,
the magic-link *email* carries it in its
URL (re-sanitized by `MagicLinkVerify` before it reaches the session), and
`log_in_user/3` honors a `"return_to"` param as well as the session key. Adding
a new sign-in entry point means threading it there too, or the destination dies
the moment a user switches method.

### Carrying the typed email address

Someone who typed their address and then switches method keeps it:
`PhoenixKitWeb.Users.EmailCarry` puts it next to `return_to` as `?email=` on
the links login ↔ magic link, login ↔ register, register ↔ magic-link
registration, and the page reached fills its field from it. The login page
learns what was typed from a `phx-change` on the "Email or Username" input
alone (LiveView then sends that field only, never the password; the form stays
a plain POST). Only a value that looks like an email address travels and is
accepted (trimmed, at most 160 characters, no control characters, a dotted
domain); a username is not carried. The magic-link page never puts it into its
own `?request=` address. The query string is not in `Plug.Logger`'s or
`Phoenix.Logger`'s request line, but the debug-level `Parameters:` line of a
mount shows it, as it already shows the address of a login POST.

Once read, the address leaves the address bar: each of the four pages calls
`EmailCarry.drop_from_address/1` in its mount, a `handle_params` hook that on
the connected mount patches the page to the same URL without `email`
(`push_patch` with `replace: true`), so it does not stay in the browser's
history, its address-bar suggestions or a later link's `Referer`. Nothing
happens on the dead render (a patch there is a redirect that would lose the
address). What this cannot undo: the first request already went out with the
address in its URL, so a reverse proxy, CDN or load balancer that logs whole
URLs with query strings has it, and a page used without JavaScript keeps it in
the address bar.

### A signed-in visitor on a sign-in page

Every sign-in page (log-in, magic-link request, register, magic-link
registration, QR, forgot password — `/users/reset-password`, where a reset
link is requested — and reset password — `/users/reset-password/:token`)
bounces a visitor who is already signed in.
They go where the page was opened for: its `?return_to=`, then the session's
`user_return_to`, then the start page / `after_login_path` default. The mount
passes its `params` and `session` to `Auth.maybe_redirect_authenticated/3`;
the `:phoenix_kit_redirect_if_*` on_mount hooks and the
`redirect_if_user_is_authenticated/2` plug read the same two. Each candidate
goes through `Routes.post_auth_path/2`, so an off-site, control-character or
sign-in-page `return_to` falls through to the default. Before this, a reload of
the "check your email" page after signing in elsewhere landed on the site's
front page instead of where the link went.

### The magic-link page follows the link

The page that asked for a login link (`PhoenixKitWeb.Users.MagicLink`) follows
along when the link is opened in another tab:

1. Every request gets a request id: the token row's uuid
   (`MagicLink.request_magic_link/2`), or a random UUIDv7 when no link was made
   (no account, rate limit, mail failure), so nothing tells the cases apart.
   The page keeps it in its state and patches it into its address only
   encrypted (`?request=`, `Phoenix.Token.encrypt/4`, with the time it was
   issued), so a reload or reconnect subscribes again. Never the token itself.
2. `MagicLinkVerify` redeems with `MagicLink.redeem_magic_link/1` and, only when
   `log_in_user/3` really put a new session token (a refused account tells
   nobody), calls `MagicLink.broadcast_redeemed/2` on that request's topic with
   the sanitized `return_to`. The PubSub manager is cluster-wide.
3. The page reloads itself — a full page load, so the browser's cookie is
   read — with a new handle that the server marks "used" (stage 1; only the
   server mints one, so no flag typed into the address can claim it). Same
   browser: the visitor is signed in and the rule above sends them on to
   `return_to`. No session yet: the other tab's `Set-Cookie` may not have
   landed, so the page waits 1.5 s and reloads once more (stage 2). Still no
   session: the link was opened on another device or browser; none is made
   here, and the page says "You signed in on another device or browser" and
   offers a new link.
4. A tab that was disconnected when the link was used (a phone put the
   browser in the background) missed the message. Its waiting notice carries
   the public `MagicLinkWait` hook, which reloads the page once when the
   LiveView reconnects: the full page load carries any session cookie the
   link set in this browser. A link opened on another device leaves such a
   tab waiting until the link expires. Deliberately: the page never asks the
   database whether its request was used, because the handle sits in the
   address bar (history, screenshots) and "was it used?" answered to whoever
   holds it would tell them the address has an account.

A new request revokes the older links, so only the latest request's page is
told. The waiting state ends when the link expires
(`magic_link_for_login_expiry_minutes`; a lifetime of 0 or less, or a clock
that jumped, ends it at once instead of crashing), and a handle that does not
decrypt is ignored. Tests: `test/integration/phoenix_kit_web/users/magic_link_follow_test.exs`.

## Email confirmation

`require_email_confirmation` (default `"true"`, the historical behavior) gates
**enforcement only** — confirmation emails always send.

All **six** enforcement sites honor it. Add the check to any new gate:

- conn plugs: `require_authenticated_user/2`, `require_authenticated_scope/2`
- `on_mount` hooks: `ensure_authenticated`, `ensure_authenticated_scope`,
  `ensure_owner`, `ensure_admin`, `ensure_module_access`

### The parked `/users/confirm` page

It moves users along instead of stranding them. Gates stash where the user was
headed as `?return_to=` (via `confirm_path_with_return_to/1`, mirroring the
login gate), and `ConfirmationInstructions` advances:

1. **On mount**, when the user is already confirmed — covers a `confirmed_at`
   flipped directly in the database followed by a refresh, since the user is
   reloaded from the session token on every mount.
2. **Live**, on the existing admin `{:user_confirmed, user}` broadcast, so
   clicking the emailed link in another tab advances the parked tab with no
   refresh.

It subscribes **before** re-reading the user, so a confirmation committed
between the on_mount load and the subscribe cannot be missed. The email-link
LiveView (`Users.Confirmation`) resolves the same destination, so the two tabs
can never diverge.

## Proof of the email address

`confirmed_at` does not say that the account's holder proved the address: an
administrator sets it (`admin_confirm_user/1`, the confirmation toggle) and it
stays when an operator rewrites the email. A module that hands something over on
the strength of an address (attaching earlier guest orders, say) asks for the
proof instead:

```elixir
Auth.email_proven?(user)                                   # the current address
Auth.email_proven?(user, methods: ["magic_link", "oauth"]) # only these
Auth.email_proven?(user, after: cutoff)                    # and only since then
Auth.email_proof(user)  # %{email: …, method: …, at: …} | nil
```

A module that must run on an older core asks
`function_exported?(PhoenixKit.Users.Auth, :email_proven?, 2)` (after
`Code.ensure_loaded?/1`) and treats "no function" as "not proven".

The proof is `users.email_proof` (V242), one per account, the latest wins. It
names the address it was made for, so an operator rewriting the email leaves a
proof that no longer matches. Code: `PhoenixKit.Users.EmailProof`.

| Writer | Method |
|---|---|
| magic-link sign-in, first or later | `"magic_link"` |
| completing a magic-link registration | `"magic_link_registration"` |
| OAuth callback, see below | `"oauth"` |
| `confirm_user_from_external_proof/2`, no `:method` | `"external_proof"` |
| the email change link (`update_user_email/2`), for the new address | `"email_change"` |
| the confirmation link (`confirm_user/1`) | `"email_link"` |

- **`"email_link"` is not accepted by default.** The link confirms an account a
  stranger may have pre-registered with a password, and keeps that password. A
  caller that trusts it lists it in `:methods`.
- ⚠️ **A proof is about the address, not about who else can sign in.** A
  pre-registered account confirmed by `"email_link"` keeps its password, and the
  holder's later magic-link sign-in records a `"magic_link"` proof on it.
- **OAuth records a proof only when the provider asserts that it verified the
  account's current address.** A sign-in through a stored link with another
  address, one let in by `oauth_require_verified_email` turned off, and Facebook
  (its `verified` describes the account, not the address) record nothing.
- **Never a proof:** `admin_confirm_user/1`, `toggle_user_confirmation/2`,
  `Roles.grant_owner/1`, profile edits, a password reset, imports, fixtures.
  ⚠️ A new path that confirms an account writes a proof only when the holder
  themselves just showed control of the inbox.
- **Existing accounts have none** until their holder next proves the address.
  There is no backfill: neither `confirmed_at` nor the activity feed names the
  address that was proven.
- **Event:** `{:email_proven, user, %{method: …, at: …}}` on the admin users
  topic (`Events.subscribe_to_users/0`), beside `{:user_confirmed, user}`, on
  every new proof. A subscriber reads the user again and asks `email_proven?/2`
  before it acts.

Tests: `test/integration/users/email_proof_test.exs`.

## Passkeys

Opt-in (`passkey_login_enabled`, Settings → Authorization). Plan and decisions:
`dev_docs/plans/2026-11-10-passkeys.md`; code: `PhoenixKit.Users.Passkeys`.

- **The challenge never leaves the server.** The `PasskeySignIn` component of the
  sign-in block (and the Passkeys component on the account page) keeps it in an
  assign, hands the browser only its bytes, and clears it on the first answer. Each attempt asks for a fresh
  one (`passkey_options` with a reply), so nothing is minted for visitors who never
  use a passkey.
- **The session is written by a controller.** A verified passkey mints a one-time
  token (`Passkeys.mint_login_token/1`, 60 s, hashed, one per person) and the
  component redirects to `/users/passkey/finish/:token`
  (`PasskeyLoginComplete`), which consumes it once and calls `log_in_user/3`.
  Every rule of that function applies: remember-me policy, `return_to`, alerts,
  the `api_only` / managed-organization refusals.
- **Rate-limited before the lookup** (`check_passkey_login_rate_limit/1`, by IP),
  and every refusal is the same message, so no answer says whether a passkey
  exists.
- **Adding one** needs the person's own session (not impersonated, not acting for
  an organization: `:passkeys` is a credential section) and a sign-in from the last
  15 minutes (`Passkeys.check_may_add/2`, read from the session token's age).
  Adding and removing send an email (`passkey_added` / `passkey_removed`) and an
  in-app notice. An admin may remove a person's passkeys from the user page under
  the session-revocation rank rule, never add one.
- ⚠️ **A passkey belongs to one domain**, the host of the canonical origin
  (`site_url`). Moving the site makes every passkey stop working; the row keeps
  its `rp_id`, the list says so, and `mix phoenix_kit.doctor` warns. Password and
  magic link stay as the way back in, which is why the password stays required.
- **Testing:** `PhoenixKit.Test.SoftAuthenticator` makes real keys, CBOR and
  signatures, so `Wax` verifies for real. A LiveView test that sends hook events
  for passkeys gives each test its own public peer address, or the shared rate
  limit of one test reaches the next.

## Offering sign-in on your own page

The host-facing guide is `guides/sign-in-on-your-own-page.md` (published): `PhoenixKit.SignInOptions.for_page/2`
and `<.sign_in_options>`. Landmines for core code:

- ⚠️ **A new built-in sign-in method goes into `SignInOptions.for_page/2` and the component**, never into the
  log-in or registration templates, or it will be missing everywhere else.
- ⚠️ **`for_page/2` is called in `mount/3` and returns nothing for an authenticated scope** (no second
  sign-in over a live session). Passkey needs `socket:` and the `site_url` host.
- The passkey events belong to `PhoenixKitWeb.Live.Components.PasskeySignIn`, whose root carries the hook
  `PasskeySignInComponent`: a bundle from before this hook does not know the name, so a stale tab sends nothing
  instead of pushing `passkey_options` to a page that has no handler. Never put the old name back on it.

## Sign-in methods from modules

A module adds a button to the log-in and registration pages with
`sign_in_methods/0` (`PhoenixKit.SignInMethod`). The pages only show it, while
the module is enabled; the button is a plain link to a controller of the
module, and that controller is a sign-in door like any other here. Its
duties, listed in `PhoenixKit.SignInMethod` ("What the module's controller
must do"), are the rules of this guide:

- the rate limit before any lookup ("Enumeration and abuse surfaces");
- `return_to` kept in the session across a flow of several requests, and
  handed to `log_in_user/4` ("Carrying `return_to` between auth pages");
- sign-in only through `log_in_user/4`, which applies `Auth.sign_in_refusal/1`;
- for a flow that creates accounts: `allow_registration`, and
  `first_owner: Setup.claim_from_conn(conn)` with `site_wide: true` on
  `Auth.register_user/3` ("The first Owner"). Without the claim, a site with no
  Owner yet makes the first visitor through the module's door its Owner.

The button's URL carries no locale segment, as OAuth's does not. A module
that renders pages of its own during the flow (an eID verification code)
shows them in the site's default language unless it carries the page's
language itself.

## Enumeration and abuse surfaces

Public auth endpoints must answer identically whether or not an account exists,
which means **rate-limiting before the lookup, not inside the send**:

- **Password reset** limited inside `deliver_*`, i.e. only for addresses that
  resolved to a user. Past the threshold a registered address got "Too many
  password reset requests" while an unknown one still got the generic notice —
  N+1 requests turned the deliberately vague copy into a precise oracle.
  ⚠️ The limiter inside `deliver_user_reset_password_instructions/3` **stays**
  for callers with none of their own (the admin "send reset link" action in
  `user_form.ex`), so the forgot-password LiveView passes `rate_limit: false`.
  Both checks hit the same per-email bucket: charging it twice spent two of the
  three allowed hits per submission, so a real user's *second* reset request in
  a window silently sent nothing while the page still showed the success notice.
  Any new pre-lookup limiter must opt the inner one out the same way.
- **Confirmation resend** had no limit at all: every request for an existing
  unconfirmed account inserted a token and sent mail synchronously, so it was
  both an unauthenticated targeted-mail-flood vector and a timing oracle.
  `RateLimiter.check_confirmation_resend_rate_limit/1` now runs first.
- **Magic-link registration request** answered "This email is already
  registered", which login and magic-link login never do. It returns the same
  generic confirmation as a success now.

## Soft-failure paths need `rescue` AND `catch :exit`

An unreachable database surfaces two different ways:

| Condition | Manifests as |
|---|---|
| Checkout with no owner for this process | **raises** `DBConnection.OwnershipError` |
| Dead pool, or an owner that died mid-flight | **exits** |

`Settings.get_setting_cached/2` and the boot-safe URL wrappers
(`Routes.get_default_language_base/0`, `Languages.prefixless_primary_safe?/0`)
carried `rescue` only, so they leaked exits; `Settings.get_setting/1` had
neither, so a transient database problem crashed every caller — the login
redirect resolver among them. All now carry both clauses and log-then-default.

Because settings reads are ETS-cached, the pool is only touched on a cache
**miss**, so this presented as suite *flakiness* rather than a hard failure:
DB-less unit tests (`routes_test`, `language_refactor_test`, `tab_item_test`)
passed on a warm cache and died whenever another test's settings write had
evicted the key.

`test/integration/settings_unreachable_db_test.exs` pins the behavior. Two rules
that file follows, both learned the hard way:

1. **Reproducing "no database" needs `async: true` AND
   `Process.delete(:"$callers")`** in the spawned process. Shared sandbox mode
   (any `async: false` test) hands a connection to every process, and Ecto
   deliberately lets a `Task` borrow its caller's connection through `$callers`.
   Miss either and every assertion passes vacuously against a healthy database —
   which is why the file leads with a guard test.
2. **Never evict a real settings key in a test.** The ETS cache is global, so an
   `async: true` test that evicts `languages_enabled` (or any shared key) forces
   every concurrently-running test to hit the database at once. That surfaced as
   unrelated permission-test failures and a Postgres `40P01 deadlock_detected`.
   Read a unique probe key instead — one present in neither cache nor database
   misses inherently, with no eviction and no blast radius.

## Flash ownership

The flash group belongs **inside** the LiveView tree: LayoutWrapper's per-branch
`<.flash_group>`, the dashboard layout, or the host's own layout.
`root.html.heex` deliberately has none — a copy there rendered every message
twice with duplicate `flash-<kind>` element ids (which breaks LiveView DOM
patching) and froze at its dead-render value, since the root layout does not
re-render on connected updates. Don't add one back.

## Request limits on the public pages

`PhoenixKit.Users.RateLimiter` (in-memory, per node). Every endpoint that sends
mail on an unauthenticated request takes three buckets, charged narrowest
first: the address, the network, the whole install. Settings → Authorization →
Abuse protection shows them with the live site-wide counters
(`RateLimiter.overview/0`).

| Endpoint | Per address | Per network | Whole site |
|---|---|---|---|
| Sign-in (failures) | 5 / min | 15 / min | none (sends nothing) |
| Registration | 3 / hour | 10 / hour | 300 / hour, public forms only |
| Magic link | 3 / 5 min | 10 / 5 min | 300 / hour |
| Password reset | 3 / 5 min | 10 / 5 min | 300 / hour |
| Confirmation resend | 3 / 5 min | 10 / 5 min | 300 / hour |

- ⚠️ **The registration cap is charged only by a caller that says the request is
  anonymous**: `Auth.register_user(attrs, ip, site_wide: true)` and
  `RateLimiter.check_registration_rate_limit(email, ip, site_wide: true)`. The
  kit's sign-up form and its registration-link request do. A new public sign-up
  door passes it; OAuth, `admin_create_user/2`, fixtures and imports do not, or
  the 300th fixture of a test run fails and an attack on the form stops an admin
  adding users.
- The completion of a mailed registration link passes `rate_limit: false`: the
  request for the link was limited and the token proves the address.
- A site-wide cap is the one limit an attacker can turn on everybody else. It
  goes last, so a request the narrower buckets refused never spends it.

## The email address check, and mail to unconfirmed accounts

`PhoenixKit.Users.EmailDomain`, on by default (`email_domain_check_enabled`, its
own form on the Abuse protection tab; `config :phoenix_kit,
:email_domain_check, false` overrides it and is what `config/test.exs` sets).

- `check/1` asks DNS (MX, then A/AAAA) and refuses on a definite "no": NXDOMAIN,
  nothing mail could go to, a null MX. Everything else passes. It costs a
  lookup, so it runs on a SUBMIT only, after `BotCheck` and the limiter:
  `Auth.register_user(attrs, ip, check_email_domain: true)` and
  `MagicLinkRegistration.send_registration_link/3`. Never on `phx-change`.
- `suggestion/1` is the "Did you mean" hint: a pure rule (a list of providers,
  one edit away, mistyped endings), safe on every keystroke, never a refusal.
  On the sign-up page the form is a temporary assign, so taking the hint goes
  through the browser (`push_event "phoenix_kit:set_input"`, a listener in
  `phoenix_kit.js`), which keeps the typed password.
- A refusal made before the insert (`registration_refusal/2`: the limiter, the
  domain) needs `action: :insert` on its changeset or the form shows nothing.
- Tests: `config :phoenix_kit, :email_domain_resolver, {Mod, :fun}` replaces
  DNS (`test/integration/users/email_domain_test.exs`).

⚠️ **Mail nobody asked for goes only to a proven address**:
`Auth.unsolicited_mail_allowed?/1` (confirmed, or a managed organization, or
`require_email_confirmation` off). The notification email channel and the
`UserNotifier` alerts (new login, failed sign-ins, passkey added/removed) ask
it; a new automated email does too. What the holder asks for in the moment
(confirmation, password reset, magic link) is always sent. The channel answers
`:ok` for a skipped mail, not a permanent error, which would switch the channel
off for good.

## Cloudflare Turnstile

Add and test a Cloudflare Turnstile widget under Settings → Integrations.
Under Settings → Authorization → Abuse protection, select the verified website
connection and choose the protected auth forms. The five email forms are selected by default. Password sign-in is a separate opt-in. The master switch preserves the selection while off and can
be turned off independently of other features using the connection. Existing
installations can continue using their previously saved auth keys.

- **The five forms that send mail on an anonymous request** (sign-up,
  registration link, password reset, magic link, confirmation resend) render
  `<.turnstile_widget id="…" auth_form="registration" />` inside the form and start their submit with
  `PhoenixKitWeb.Users.BotCheck.run(socket, params, ip, "registration")`. ⚠️ A new form of that
  kind uses the same server-defined form key in both places, and the check goes BEFORE the rate limiter and the lookup: a
  refused bot must not spend an address's or the site's allowance, and the
  answer must not depend on the address typed.
- A token is good for one verification. `BotCheck` tells the widget to start
  over (`phoenix_kit:turnstile_reset`) after every check, so a submit that stays
  on the page (a validation error) has a fresh one.
- **No verdict is not a refusal.** A timeout, a 5xx or a body that is not a
  verdict lets the request through with a warning: the rate limits are still in
  front. A secret Cloudflare rejects, while the connection is still marked
  connected, refuses the submit. A selected connection that can no longer
  verify (removed, or its last test failed) turns the check off: the widget
  is hidden, the forms accept submissions on the rate limits alone, and
  Settings → Authorization says the forms are not protected. Leaving the
  switch on with no key does the same.
- The widget's script is loaded by the `Turnstile` hook in `phoenix_kit.js`, on
  the first page that shows a widget. A widget inside a closed dialog waits
  until that dialog opens, so it is not sized at nothing. With Password
  sign-in selected, the email/username and password form shows the widget and
  its POST verifies the token before checking credentials. Adding another
  account (`POST /users/session/accounts`) uses the same check. A completed
  registration or password change carries a short-lived signed handoff for
  that account so it can finish without another challenge. Resending a
  registration link for the address that just passed, on that same page, does
  not ask again; the send is still rate-limited. "Wrong email?" on the parked
  confirmation page uses the confirmation-resend check and that same limit.
- Tests: `config :phoenix_kit, :turnstile_req_options, plug: fn conn -> … end`
  stands in for Cloudflare (`test/integration/users/turnstile_test.exs`); the
  token is passed as the extra `cf-turnstile-response` param of `render_submit`.

## Testing notes

Rate limiting keys on the peer from `Plug.Conn.get_peer_data/1`, **not**
`conn.remote_ip` — and the test adapter reports the same peer for every conn,
so a file that logs in repeatedly exhausts one shared bucket (15/min) and later
tests get bounced to the login page under some seed orderings. Hammer 7 removed
bucket deletion, so isolate rather than reset: give each test its own peer (see
`with_peer/2` in `auth_flows_test.exs`).

Related: LayoutWrapper's standalone fallback (no `config :phoenix_kit, layout:`)
renders content only. It previously nested a second full `Layouts.root` document
inside the LiveView and passed `app_layout`'s `attr :inner_content, default: nil`
into a template rendering `{@inner_content}` — so standalone auth pages rendered
chrome with an entirely empty body.

### Acting for a managed organization

Administrators create a managed organization from Users → New user → Create
managed organization, with a required first manager. A manager enters it from
the account menu; this creates a grant-bound session in a separate cookie slot,
independent of the ordinary multi-account setting. Back to my account revokes
that session; Log out signs out the whole browser stack.

While acting, Profile Settings → Managers supports contact-address editing,
manager invitations and removal. This tab cannot be hidden. Administrators can
also search/add people, convert an organization in either direction, and
explicitly leave it without an active manager from its details controls. Person
deactivation/deletion on the admin details page has the same explicit override.
The independent-login conversion requires a new email/password and sends a new
confirmation message; no former credentials or grants return.

Manager invitations always reach the invitee by mail: existing accounts get a
sign-in link; new accounts get a registration link. The inviter sees the same
response for either address. Accepting adds a manager grant and does not change
`organization_uuid` (employment). Kit pages display kind-aware banners from the
invitation hook; acceptance after registration/confirmation uses the same
locked path, and the organization switcher refreshes after accepting a banner.
