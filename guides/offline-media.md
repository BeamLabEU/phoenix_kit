# Media folders offline

From 3.13.0 a person can download a Media folder to their device and keep working with
no connection: the folders and their pages open, photos open in the viewer and can be
drawn on, and the drawings are sent when the connection comes back. This guide is what a
host application needs to know to run it.

## Turning it on

- **Etcher 0.33.0 or later** (`mix deps.update etcher`).
- **Offline mode**: Settings → General → Features → "Offline mode", for everyone or for
  people acting in chosen roles. It is off by default. Until someone saves it, a site
  keeps what its config says (`config :phoenix_kit, :offline, enabled: true`, or
  `offline_annotations: true`).
- **Limits** are on Settings → Media: at most 300 photos and 1024 MB per download by
  default (`storage_offline_max_files`, `storage_offline_max_mb`). The setting
  `storage_offline_folders` turns the offer off. A folder of more than 200 pages is
  refused.
- **HTTPS.** Browsers run service workers only on a secure origin (`localhost` counts).

"Go offline" in the account menu then downloads the open folder, and its subfolders if
chosen. The folder is marked ready only once every photo, every page of the folder, the
page itself and the scripts it needs are on the device. A download that fails or stops
halfway leaves the folder "not ready", says why, and the next one finishes it.

## The service worker

The kit serves one service worker for Media offline and Etcher's offline annotating, at
`PhoenixKit.Offline.worker_url/0`, with the scope `/` (the response carries
`Service-Worker-Allowed: /`). **Do not register another service worker at `/`**: a site
has one per scope.

Its scope is the whole origin, so it sees the host's own pages too. Online they go to the
network as before. Offline it answers only copies it kept for the person signed in. Every
kit page names its account in an `x-pk-user` header. A host page that Etcher keeps
offline needs the same header: add `PhoenixKit.Offline.stamp_identity/1` to its pipeline,
or that page does not open offline. It names the person in
`conn.assigns.phoenix_kit_current_user` when the response is sent, so the pipeline must
also run `PhoenixKitWeb.Users.Auth.fetch_phoenix_kit_current_user/2`.

```elixir
pipeline :browser do
  # …
  plug :stamp_offline_identity
end

defp stamp_offline_identity(conn, _opts), do: PhoenixKit.Offline.stamp_identity(conn)
```

## Scripts and styles from another origin

A downloaded folder needs the page's scripts and styles on the device. They are kept and
counted (the folder is not ready without them):

- the page's own scripts and styles on the site's origin, from its tags and from what
  its modules imported;
- the kit's files on any origin (`phoenix_kit.js`, `phoenix_kit_modules.js`, the admin
  bundle, the viewer libraries), and other files on the same origin as those;
- any `<script src>` or `<link href>` the host marks `data-pk-offline-required`.

Scripts and styles from any other origin (analytics, a widget) are kept in the
background when they come, and the folder does not wait for them. Mark one that the
page cannot start without:

```heex
<script src="https://static.example.com/app.js" data-pk-offline-required></script>
```

**An origin that serves required files must send CORS headers**
(`Access-Control-Allow-Origin` for the site's origin, or `*`). The worker downloads with
CORS so that it can tell a script from an error page. Without the headers the folder is
reported not ready, with a message that names the CORS headers.

If the site sends a Content-Security-Policy header with the service worker's own
response, its `connect-src` must allow those origins, because the worker fetches them.

## Deployments

**Version your asset URLs** (`mix phx.digest` and `~p"/assets/…"`, as `mix phx.new` sets
up). When a tab opened before a deployment downloads a folder, the worker compares the
page's fresh HTML with the files the tab has. If the page now names other scripts or
styles, the download is refused and the person is asked to reload the page and try
again. The worker cannot tell that a file changed behind an unchanged URL, so a site
that serves `app.js` under one name across deployments can be left with an old script
offline.

The tab that asked reads the fresh HTML with the browser's own HTML parser, as it read
its own page, so comments, templates, `<noscript>`, `<base>`, SVG and MathML are read
the way the browser reads them. When the tab does not answer within ten seconds (a tab
still running the previous version's JavaScript, for instance), the download is refused
the same way. Two limits stay. A file that the page loads without a tag (a module's
import, a script that adds another) is known only from the tab's own loading, not from
the fresh HTML. A `<noscript>` that leaves a comment, `<textarea>`, `<style>` or
similar open across its own `</noscript>` is read as the browser reads it with
scripting off. Versioned URLs keep a deployment safe either way.

## Storage

Replacing a saved page writes the new copy next to the old one and switches over only
when every file has been written, so a download that fails never breaks a folder kept
before it. The device needs room for two copies of the pages and scripts. The photos are
stored once.

## Accounts and logging out

The copies belong to the person who downloaded them. Signing in as someone else in the
same browser shows them none of it. Logging out deletes everything kept on the device:
the downloaded folders, the saved pages and Etcher's copies. When drawings made offline
have not been sent yet, the kit asks first ("Log out and delete unsent changes?", with
the count). A module that keeps its own data on the device registers it with
`PhoenixKitOffline.source/2` so that the same question and deletion cover it.

## Drawings made offline

Back online, each drawing is merged with what changed on the server in the meantime and
sent. A drawing that changed on the server after it was read is answered `409`, merged
again and sent again. A shape changed on both sides keeps the last save, as between two
people drawing at once.

## Upgrading from 3.12

With Etcher's offline annotating in use, let each device send what it drew offline before
the upgrade (open the drawings online). A drawing kept under 3.12 names no author, so
3.13.0 never sends it. It stays on the device until the next logout deletes it, and the
logout question counts it. A page Etcher kept under 3.12 opens offline again once it has
been opened online under 3.13.0.
