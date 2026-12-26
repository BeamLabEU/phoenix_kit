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

For an additional check, give each build a public identifier in `runtime.exs`.
Use the same value on all nodes serving that build and change it when the
page, scripts, styles or imports change. For example, if your deployment
sets `APP_BUILD_ID` to a release identifier, add this to your offline config.

```elixir
config :phoenix_kit, :offline, build_id: System.fetch_env!("APP_BUILD_ID")
```

The identifier is visible in HTML and in the `x-pk-build` response header.
Use a nonempty string and never a secret. The kit's layouts and the offline
marker include it automatically. For a custom root layout that can navigate
into Media without a full reload, include
`data-pk-offline-build={PhoenixKit.Offline.build_id()}` on the initial
`<html>` element. Preserve the header through any reverse proxy.

The worker compares the build that loaded the tab with the build that served
the fresh page. A different value, or a value on only one side during a
rolling deployment, asks the user to reload and preserves the previous copy.
When both sides omit the identifier or the values match, the tab still
checks the fresh page's scripts and styles in an inert template. A tab that
cannot parse the page or fails to answer within ten seconds also has to
reload. This can happen on a tab running the previous bundle.

If every download asks for a reload, check the page for unmatched template
end tags. With `<noscript` in the HTML, the checker uses an extra layer of
inert template content for each possible `</template` and refuses the save
at 128 such occurrences to stay below browser nesting limits. This count
includes literal examples in comments and scripts.

The HTML check cannot discover imports and dynamically inserted scripts
that only a new deployment would load. Keep using versioned asset URLs even
with a build identifier so that each node serves the matching files.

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

A drawing is sent as one JSON body to `PUT <prefix>/api/media/offline/files/:uuid/shapes`,
through your endpoint's `Plug.Parsers`. From plug 1.21 that parser takes at most 1 MB of
JSON by default (8 MB before); a picture with a great deal of freehand drawing on it can
come to more, and is then refused with a `413`. If your users draw that much, raise the
JSON parser's limit in your endpoint:

```elixir
plug Plug.Parsers,
  parsers: [:urlencoded, :multipart, {:json, length: 8_000_000}],
  pass: ["*/*"],
  json_decoder: Phoenix.json_library()
```

## Upgrading from 3.12

With Etcher's offline annotating in use, let each device send what it drew offline before
the upgrade (open the drawings online). A drawing kept under 3.12 names no author, so
3.13.0 never sends it. It stays on the device until the next logout deletes it, and the
logout question counts it. A page Etcher kept under 3.12 opens offline again once it has
been opened online under 3.13.0.
