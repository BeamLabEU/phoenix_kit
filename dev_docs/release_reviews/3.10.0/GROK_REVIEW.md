# Second review of everything since 3.7.0

Range rechecked: `v3.7.0` through `6759c6345` (the tree after Claude's release
review and its six fix commits). That span includes the 3.8.0 and 3.9.0 Hex
releases and the unreleased work on `main`. `@version` is still `3.9.0`. This
pass does not bump it and does not rewrite `CHANGELOG.md` — both belong to
tomorrow's release.

Claude's notes in `CLAUDE_REVIEW.md` were read, then checked against the code.
The fixes listed there hold. What follows is what that pass left, and what this
pass changed. Findings already fixed there are not repeated.

## Verified and left as Claude fixed them

- First-Owner loopback proof when `:x_headers` is actually a list: the TCP peer
  and every forwarded address must be loopback, including IPv4-mapped `::ffff:127.0.0.0/8`.
  `Mix.env() == :dev` is required. Service users and managed organizations cannot
  be promoted. The password is validated before the grant.
- Handoff redeem re-reads the source session after the insert (`keep_handed_session/2`).
  The remaining window is the one the guide names: a revocation whose
  `SELECT FOR UPDATE` started before the insert and has not locked the source
  row. Closing it wants a shared per-user lock. Left as documented.
- `/file` checks a readable file, then the token, then the guard. A wrong token
  on a file that exists is 401. Tiles map `:unauthorized` to 404. `:allow`
  still carries public cache headers, so a file denied to anyone stays
  `:private` for everyone who is let through.
- Watermarked image sets drop the clean original when the set has dimensions.
  Form drafts skip password and one-time-code fields. Sitemap cleanup does not
  delete a sibling group's bare file. `llms.txt` kills a late callback and
  drains its mailbox. `FreshInstall` does not write a new encryption key when
  the install is not fresh or the config already names one.
- V236, V237 and V238 keep prefix-safe SQL (bare index names on create,
  schema-qualified tables, `uuid_generate_v7()`, `IF NOT EXISTS`).
- The per-key rate limit peeks, then charges the key, then the optional shared
  bucket. Hammer's fixed window always increments, so a peek does not let a
  successful request past the cap. Charging the shared bucket first would burn
  it on keys that are already over their own limit. The 2× window boundary is
  Hammer's fixed window. Not a release blocker.
- `Routes.domain_page_path/2` still returns an unchanged `//…` path, and still
  drops the locale segment for `language_urls` under the kit prefix. The
  account menu validates the destination; `menu_language_urls_test.exs` pins
  the drop (#1061).
- The person card returns name, username and picture for any active non-service
  account to anyone in the admin area. `Mentions.Users.search/2` does not check
  who is searching. `phoenix_kit.gen.migration` and `MigrationStrategy` still
  look only at `priv/repo/migrations`. A URL of a watermarked original built
  outside the gallery still serves the clean picture. The 3.9.0 changelog does
  not mention the `ex_aws` 2.8.1 bump; a library lockfile does not ship.
- Activity redaction still does not name `cvv`, `ssn` or `credit_card`. The
  field list in the module doc is the contract.
- A gallery watermark lookup that cannot read the database returns `%{}` and
  leaves a preloaded clean original in place. A watermark row with no integer
  width keeps every non-original size. Neither showed up as a new failure in
  the watermark suite.
- V238's `CHECK` rides on `ADD COLUMN IF NOT EXISTS`, so a column that already
  exists does not gain the check. Low: the column is new in this version.

## Fixed in this pass

### BUG - HIGH. Control characters and absolute URLs in language links

`/\t/evil.com` is `//evil.com` once a browser drops the tab. `locale_switch_path/3`
collapsed a leading slash run and then rejected the result, which left the tab
in place. `Routes.safe_local_path/1` now strips C0 and DEL first (bytewise; a
UTF-8 continuation is `>= 0x80`), collapses a leading run of `/` and `\` to one
`/`, and returns `/` when the result is still not local. `single_root/1` uses
it. The `:path`, `:kit` and `:query` builders in `PhoenixKit.I18n` use it. A
trusted `{:fun, _}` URL builder is not rewritten. The `:query` builder rebuilds
`%URI{path, query}` only, so `https://evil.com/products?x=1` cannot keep that
host. A path that is left unchanged (`domain_page_path/2` when no locale
segment is removed) is still the caller's to validate; a test pins
`//evil.test/x` on that branch.

A same-host path may still contain `//` after the first slash
(`/et//evil.com` on `https://example.com`). That is not an open redirect.

### BUG - HIGH. `create_owner` could grant Owner and then fail the password

The new password of an existing account went through `Auth.reset_user_password/2`
after the grant transaction committed. A failure there left an Owner on the old
password and the old sessions. The reset now runs inside the same
`repo.transaction` as `Roles.grant_owner/1` and `clear_setup_token/1`.
`{:error, reason}` calls `Repo.rollback/1`. A new account already has its
password from `registration_changeset` and is not reset. `Revocation` sees the
outer transaction and disconnects sockets after that transaction commits.

### BUG - HIGH. `mix phoenix_kit.update` could report success on the wrong database

Three holes, all on the update task:

1. `existing_core_migration/1` treated a step-up under `priv/repo/migrations`
   as the file Ecto would run. Ecto scans the repo's own priv. A 3.8 or 3.9
   file left only in that hardcoded directory made the next update print
   "already exists", write nothing the migrator scans, and exit 0 while V237
   (watermarks) and V238 (per-key rate limit) were absent. The lookup is now
   only `module_migrations_dir()`. A file already in that directory is reused.
2. The migrations directory, `Ecto.Migrator.with_repo` and `ecto.migrate -r`
   used the first `:ecto_repos` entry. Status reads `config :phoenix_kit, repo:`.
   Install can pin a repo that is not first. The task then migrated the other
   database from version 0 and left the configured one untouched.
   `Update.choose_host_repo/2` prefers `Config.get_repo/0` when it is an atom
   other than `nil`.
3. After `ecto.migrate` the full update printed success without re-reading the
   version (Claude left this). `assert_core_caught_up/1` runs before the
   success notice. A readable `{:current_version, v}` still below the chain
   head raises through `verify_core_migrated/2`. An unreadable status is left
   alone, so a database the task cannot read does not fail every update.

### BUG - HIGH. Dev first-Owner proof ignored a missing forwarded-header list

`socket_peer/1` used `get_connect_info(socket, :x_headers) || []`. LiveView
returns `nil` when the endpoint did not declare `:x_headers`. `nil` became
`[]`, so a loopback TCP peer (Phoenix on the same machine as nginx or Caddy)
counted as local without reading the visitor's `X-Forwarded-For`. A missing
list is now unknown, and unknown is not local. An empty list still means the
endpoint asked and the request forwarded nothing. The kit endpoint's socket
`connect_info` is `[:peer_data, :x_headers, session: …]`.

`claim_from_conn/3` passed `conn.remote_ip`. A host `RemoteIp` plug rewrites
that from `X-Forwarded-For`. It now uses `Plug.Conn.get_peer_data/1` (the
adapter's TCP peer) and treats a missing adapter as not local.

This is the `:auto` policy on a dev server with no Owner yet, and only when
the join URL is a loopback name. Production (`Mix.env() != :dev`) is unchanged.
A host whose socket `connect_info` lists `:peer_data` and not `:x_headers`
fails closed on the laptop shortcut until it adds `:x_headers`. The setup link
still works. The login guide's "The first Owner" paragraph says so.

### BUG - HIGH. A sitemap chunk could overwrite a sibling group

`save_module_files` and the streamed writer named chunk `N` as
`#{filename}-#{index}`. Publishing's `Slug.ensure_unique/3` assigns `blog-2`
when `blog` is taken. Groups `blog` (over 50_000 URLs) and `blog-2` both wrote
`sitemap-publishing-blog-2.xml`; the last writer won, and the index listed that
file for both. Cleanup refuses to delete a protected bare name, so the
corrupted file stayed.

`Generator.chunk_filename/3` keeps `filename-N` when it is free, otherwise
`filename-N-1` … `filename-N-99`, then raises. Reserved names are the other
groups' bare files plus every known source filename. The delete regex is
`^#{filename}-\d+(-\d+)?$`, so a renamed chunk is removed when the group
shrinks and a protected bare name is not.

### BUG - MEDIUM. A domain sitemap kept serving a previous run's chunks

`write_domain_files/4` and the noindex domain loop never deleted
`sitemap-N.xml` after a host shrank under 50_000 URLs or noindex replaced the
document with an empty urlset. The file route serves any existing
`[a-z0-9-]+` name, so those chunks stayed public. The comment that said they
stop being served was wrong.

`FileStorage.list_domain_filenames/1` and `delete_domain_file/2` list and
remove one host's files. `drop_other_domain_files/2` deletes `sitemap` and
`sitemap-<digits>` names this run did not write. Numbered chunks are removed
only after every write of this run returned `:ok`, so a failed write does not
delete the previous document's chunks. A name that is not a chunk (the test
uses `robots.xml`) is left in place.

### BUG - MEDIUM. Activity diffs kept secrets under hyphenated names and in pairs

`@secret_pattern` matches `api_key` with an optional underscore. `x-api-key`,
`api-key` and `X-Api-Key` did not match, so the values were stored.
`secret_field?/1` now turns hyphens into underscores before the regex.
`sort-key`, `primary-key` and `session-count` stay visible.

A keyword list or a `{name, value}` tuple was `inspect`ed, which wrote
`{:password, "hunter2"}` into the JSONB metadata. Those pairs are stored as
JSON two-element lists. A non-boolean secret value is `"[FILTERED]"`. A
boolean under a secret name stays visible.

### BUG - MEDIUM. An uppercase file uuid skipped the watermark filter

`Ecto.UUID.cast/1` downcases. The watermark and variant maps are keyed by the
lowercase uuid the database returns. An uppercase `file_uuid` missed the map,
so `list_image_set_variants/1` returned `[]` and a preloaded gallery entry kept
the clean original (`original_url/1` prefers `variant_name == "original"`).
The gallery entry and the single-file lookup now canonicalize with
`Ecto.UUID.cast/1`. Caller-supplied `:src` and `:download` are still unfiltered.

## Tests

186 tests, 0 failures, on PostgreSQL (the `:requires_createrole` exclusion is
the role, not a skipped database):

- `test/phoenix_kit/i18n_test.exs`
- `test/phoenix_kit/utils/locale_switch_path_test.exs`
- `test/phoenix_kit/activity/changes_builder_test.exs`
- `test/phoenix_kit_web/components/core/photo_gallery_test.exs`
- `test/integration/storage/watermark_image_set_test.exs`
- `test/integration/users/first_owner_test.exs`
- `test/integration/sitemap/domain_generation_test.exs`
- `test/modules/sitemap/streaming_source_test.exs`
- `test/mix/tasks/phoenix_kit_update_migrate_only_test.exs`

`mix credo --strict` on the touched files reported no issues. The first full
`mix precommit` then failed Dialyzer in two places this pass introduced:
`URI.to_string(%URI{path: path, query: query})` (`URI` is opaque), and a
`get_peer_data/1` catch-all that the success type already covers. The query
link is now built as text (`map_size/1` for an empty query — `%{}` matches
every map), and a missing adapter peer is `rescue`d to "not local".

The full `mix test` suite was not re-run. Integration tests that did run used
the test database; they were not the database-less path that excludes
`:integration` and exits 0.

`mix precommit` passed: compile with warnings as errors, unused-deps check,
`test.compile`, format check, Credo strict, Dialyzer (350 ignored, no new
warnings), and 1058 JS tests.

## For tomorrow's release

Mention in the changelog, under the new version:

- language links drop ASCII controls and cannot keep another host
- `create_owner` sets an existing account's password in the grant transaction
- `mix phoenix_kit.update` migrates `config :phoenix_kit, repo:` and fails when
  that database is still behind
- the dev laptop shortcut for the first Owner needs both `:peer_data` and
  `:x_headers` in the socket `connect_info`
- sitemap chunk names no longer collide with a sibling group, and a domain
  sitemap drops chunks from a larger or noindex run
- activity diffs redact hyphenated secret names and name/value pairs
- an uppercase file uuid hits the same watermark filter as the lowercase one

Do not publish 3.8.0 or 3.9.0 again. Nothing found here is a reason to retire
them: the first-Owner holes need `MIX_ENV=dev` and no Owner yet, and the update
holes are on the next host update, which this tree fixes before it is published.
