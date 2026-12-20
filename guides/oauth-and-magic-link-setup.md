# OAuth & Magic Link Setup

PhoenixKit ships optional authentication modules that integrate with the core user system. This
guide captures the configuration steps that used to live in `CLAUDE.md`.

## OAuth Authentication (V16+)

PhoenixKit uses **runtime configuration** to manage OAuth credentials via the database.
This approach provides dynamic updates without server restarts and secure credential storage.

### Quick Start (Recommended Method)

1. **Install PhoenixKit and run migrations:**

   ```bash
   mix igniter.install phoenix_kit
   mix ecto.migrate
   ```

   (See the [README](../README.md#installation) for prerequisites and fallback flows.)

2. **Configure OAuth via Admin UI:**

   Navigate to `http://localhost:4000/phoenix_kit/admin/settings` and:
   - Enable "OAuth Authentication" (master switch)
   - Select providers to enable (Google, GitHub, Apple, Facebook)
   - Enter OAuth credentials for each provider
   - Save changes - **configuration applies immediately without restart**

3. **That's it!** OAuth login buttons appear automatically on `/users/log_in`

### How Runtime Configuration Works

PhoenixKit loads OAuth credentials from the database during application startup:

1. **OAuthConfigLoader** starts as part of `PhoenixKit.Supervisor`
2. Reads credentials from `phoenix_kit_settings` table
3. Configures Ueberauth dynamically via `Application.put_env/3`
4. Updates configuration when credentials change via admin UI

**Benefits:**
- ✅ No server restart required for credential changes
- ✅ Credentials stored securely in database, not in code
- ✅ Per-provider enable/disable controls
- ✅ Built-in admin UI for credential management
- ✅ No manual `config.exs` editing required

### Alternative: Static Configuration (Legacy)

If you prefer environment variables or need static configuration, you can configure
providers in `config/config.exs`:

> ⚠️ **Note:** This approach requires server restart for credential changes and cannot
> be managed via the admin UI. Use runtime configuration (above) unless you have
> specific requirements for static config.

```elixir
config :ueberauth, Ueberauth,
  providers: [
    google: {Ueberauth.Strategy.Google, []},
    apple: {Ueberauth.Strategy.Apple, []},
    github: {Ueberauth.Strategy.Github, []}
  ]

config :ueberauth, Ueberauth.Strategy.Google.OAuth,
  client_id: System.get_env("GOOGLE_CLIENT_ID"),
  client_secret: System.get_env("GOOGLE_CLIENT_SECRET")

config :ueberauth, Ueberauth.Strategy.Apple.OAuth,
  client_id: System.get_env("APPLE_CLIENT_ID"),
  team_id: System.get_env("APPLE_TEAM_ID"),
  key_id: System.get_env("APPLE_KEY_ID"),
  private_key: System.get_env("APPLE_PRIVATE_KEY")

config :ueberauth, Ueberauth.Strategy.Github.OAuth,
  client_id: System.get_env("GITHUB_CLIENT_ID"),
  client_secret: System.get_env("GITHUB_CLIENT_SECRET")
```

Then provide credentials via environment variables:

```bash
export GOOGLE_CLIENT_ID="your-google-client-id"
export GOOGLE_CLIENT_SECRET="your-google-client-secret"
export APPLE_CLIENT_ID="com.yourapp.service"
export APPLE_TEAM_ID="your-apple-team-id"
export APPLE_KEY_ID="your-apple-key-id"
export APPLE_PRIVATE_KEY="-----BEGIN PRIVATE KEY-----\n..."
export GITHUB_CLIENT_ID="your-github-client-id"
export GITHUB_CLIENT_SECRET="your-github-client-secret"
```

### OAuth Features

- Runtime enable/disable via settings (`oauth_enabled`)
- Google, Apple, GitHub, and Facebook sign-in out of the box
- Automatic account linking by email
- Provider management per user with audit trail
- Routes exposed at `{prefix}/users/auth/:provider`
- Referral code passthrough (`?referral_code=ABC123`)
- Buttons automatically hide when OAuth is disabled
- Built-in setup instructions in admin UI

### Reverse Proxy Configuration

The callback URL PhoenixKit sends to the provider (`redirect_uri`) has to be the
address the browser used. Behind a reverse proxy that terminates TLS, PhoenixKit
works it out from what the proxy forwards
(`PhoenixKitWeb.Plugs.EnsureOAuthScheme`):

- For the scheme, PhoenixKit reads `X-Forwarded-Proto`.
- For the host, a valid `X-Forwarded-Host` from a trusted proxy takes precedence
  over `Host`, even when the proxy preserves `Host`.

Both forwarded headers are believed only from a trusted proxy: by default any
loopback or private peer, or the peers listed in
`config :phoenix_kit, :trusted_proxies` (see the integration guide). A host
application needs no `Plug.RewriteOn` for this, and PhoenixKit does not use
Ueberauth's `trust_forwarded_headers`.

**Nginx**

When nginx terminates TLS, configure it to accept only your public hostnames.
[nginx forwards request headers by default](https://nginx.org/en/docs/http/ngx_http_proxy_module.html#proxy_pass_request_headers),
so setting `Host` alone leaves a client-supplied `X-Forwarded-Host` in place.
Overwrite both forwarded headers in the location that proxies to Phoenix.

```nginx
location / {
    proxy_pass http://localhost:4000;
    proxy_set_header Host $host;
    proxy_set_header X-Forwarded-Host $host;
    proxy_set_header X-Forwarded-Proto $scheme;  # Required for OAuth
    proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
}
```

**Apache:**

```apache
<VirtualHost *:443>
    ProxyPreserveHost On
    ProxyPass / http://localhost:4000/
    ProxyPassReverse / http://localhost:4000/
    RequestHeader set X-Forwarded-Proto "https"
</VirtualHost>
```

Without `ProxyPreserveHost On` Apache sends `Host: localhost:4000` and the
visitor's host in `X-Forwarded-Host`, which PhoenixKit reads from a trusted
proxy.

**Manual override:**

```elixir
# config/runtime.exs
config :phoenix_kit, oauth_base_url: System.fetch_env!("OAUTH_BASE_URL")
```

`oauth_base_url` (for example `https://example.com`) decides the scheme, the
host and the port of the callback URL, and no header is consulted. Use it when
the proxy passes neither the visitor's `Host` nor `X-Forwarded-Host`, when it
reports the wrong scheme, or when the callback must always be on one host.
Sign-in then has to start on that host as well. Leave it unset otherwise: a
value that does not name the public address sends every provider to the wrong
place.

The callback URL to register with each provider is shown on
Settings → Authorization.

## Magic Link Login

The login page links to `{prefix}/users/magic-link`, which mails a sign-in link
(valid for `magic_link_for_login_expiry_minutes`, default 15). The page that
asked for the link waits for it: when the link is opened in another tab of the
same browser, the waiting tab follows to the same destination (`return_to`).
When it is opened on another device or browser, the waiting tab stays signed
out and says so. A signed-in visitor who opens or reloads a sign-in page is
sent to the page's `return_to` (local paths only), not to the front page.

## Magic Link Registration (V16+)

Magic Link registration provides a two-step passwordless onboarding flow.

1. Configure the expiry window in `config/config.exs`:

   ```elixir
   config :phoenix_kit,
     magic_link_for_login_expiry_minutes: 15,
     magic_link_for_registration_expiry_minutes: 30
   ```

2. Ensure email delivery is configured (see `lib/phoenix_kit_web/live/modules/emails/README.md`).

### Magic Link Features

- Two-phase registration with email verification
- Referral code support end-to-end
- Completion routes at `{prefix}/users/register/complete/:token`
- Fully integrated with PhoenixKit's authentication contexts
