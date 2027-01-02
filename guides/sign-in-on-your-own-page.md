# Offering sign-in on your own page

A checkout, a paywall or a comment form can offer the ways in your site has on,
without redrawing the log-in page's buttons. Two pieces do it, and both read the
same source as the log-in and registration pages: a method the site turns off
disappears from your page, and one that core or a module adds later appears on it,
with no change on your side.

- **`PhoenixKit.SignInOptions.for_page(page, opts)`** answers with a
  `%PhoenixKit.SignInOptions{}` for `:login` or `:register`: `passkey?`,
  `magic_link?`, `qr_code?`, `oauth_providers`, `module_methods` (the enabled
  modules' `sign_in_methods/0` entries for that page, labels resolved) and
  `client_ip`. `SignInOptions.any?/1` says whether anything is on.
- **`<PhoenixKitWeb.Components.SignInOptions.sign_in_options options={…} return_to={…} />`**
  draws the grid the log-in page shows (two columns, then an "or" divider), and
  nothing while no method is on. Every link carries `return_to`; only a local path
  travels, anything else is dropped.

## In a LiveView

```elixir
alias PhoenixKit.SignInOptions

def mount(_params, _session, socket) do
  {:ok, assign(socket, :sign_in_options, SignInOptions.for_page(:login, socket: socket))}
end
```

```heex
<PhoenixKitWeb.Components.SignInOptions.sign_in_options
  options={@sign_in_options}
  return_to={~p"/checkout"}
/>
```

The LiveView defines no `handle_event` for any of it.

- **Call `for_page/2` from `mount/3`, with `socket:`.** The socket supplies the host
  and scope a module's `:visible` check receives, and the visitor's address
  (`client_ip`), which can be read in `mount/3` only. Called later, the address is
  `nil` and the passkey rate limit does not count: an unreadable address is never
  limited here (the passkey still has to verify; the limit is a brake on load).
- **A signed-in visitor gets nothing.** With an authenticated scope on the socket (or
  in `scope:`), an impersonating admin included, every field is empty and `any?/1` is
  false. A page outside the kit's live sessions has no scope assign on its socket:
  pass your scope as `scope:` next to `socket:` and the guard and the modules'
  `:visible` checks read it all the same (the socket's own assign wins when both
  are present). Signing in again would renew the session and forget the browser's other
  accounts. The log-in and registration pages redirect a signed-in visitor before
  they ask; your page does not, so render the block only when `any?/1` is true, or
  leave it to the component, which renders nothing.
- **Passkey works on any LiveView.** The button is a LiveComponent
  (`PhoenixKitWeb.Live.Components.PasskeySignIn`) that owns the challenge, so the
  page never sees the passkey events. A verified passkey ends as it does on the
  log-in page: a one-time token, `PasskeyLoginComplete`, `log_in_user/3`.
  - It is offered only with `socket:` (a controller page has no LiveView to run the
    ceremony in), only for `:login`, and only on the host the passkeys belong to
    (`site_url`): on any other host the button could only fail. The page's host is the
    one the LiveView connected on, so behind a proxy that rewrites `Host`, or when
    `site_url` is unset or differs from the public host, passkey is not offered: set
    `site_url` to the address visitors use. A socket that knows no host at all (a
    `live_render` outside a router) is offered the button; the ceremony itself is
    pinned to `site_url` server-side, so there it can only fail, never sign in on the
    wrong host.
  - The page has no "Keep me logged in" box, so the site's default applies; a
    `remember_me` the browser sends is ignored.
  - A refusal is shown under the button: a component cannot put a flash on its page.
  - The hook is `PasskeySignInComponent` (`phoenix_kit.js`), which must be on the
    page, as for every kit LiveView component. It sits on the component's root
    element and the browser sends its events to the closest component; keep it
    there if you copy the markup.
- **After an upgrade, a tab that still runs the old `phoenix_kit.js` has an inert
  passkey button until it reloads**: that bundle does not know the hook's name, so
  it sends nothing (and cannot crash the page).

## In a controller page

Pass what the modules' `:visible` checks should see; passkey is never offered:

```elixir
SignInOptions.for_page(:login, host: conn.host, scope: conn.assigns[:phoenix_kit_current_scope])
```

Render the component with the default plain `href` links. A LiveView page that wants
LiveView navigation to the kit's own pages passes `links={:navigate}`.

## Good to know

- **One block per page.** The wrapper takes an `id` (default `auth-methods`, and the
  passkey button's is `<id>-passkey`), but the magic-link link ids are fixed.
- **`return_to` is untrusted.** A page that draws its own buttons from the struct
  checks it with `PhoenixKit.Utils.Routes.local_path?/1` and hands it to the kit's
  pages as `?return_to=`; the page that finishes the sign-in resolves it again.
- **The typed address.** `carried_email` carries an email address the visitor has
  typed to the magic-link page (`PhoenixKitWeb.Users.EmailCarry`); skip it when your
  page has no such field.
- **Methods from modules** are declared with `sign_in_methods/0`
  (`PhoenixKit.SignInMethod`); the controller behind each one carries the duties
  listed there. A module with a valid `sign_in_providers/0` entry
  (`PhoenixKit.SignInProvider`) shows no method of its own: its provider is among
  `oauth_providers` while it is switched on and has keys, and otherwise the module shows
  nothing.
