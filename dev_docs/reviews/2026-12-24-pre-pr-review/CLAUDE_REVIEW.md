# Pre-PR review of the local change set (2026-12-24)

Scope: `git diff upstream/main...main` before the PR: sitemap storage in the database
and local serving (V243), IndexNow, the console agent (heartbeat first, priorities,
probe before Connect), the installer's touched-files summary, organization display
names and the small admin text fixes. Every piece had been reviewed on its own while it
was built; this pass looked for interactions, merge damage and leftovers.

Seats: codex (GPT-6.3-Astra), three briefs in turn from a throwaway copy (sitemap
storage; IndexNow; console agent and the rest); the re-review of the fixes went to kimi
(K3.1 Pro), codex having run out of quota partway through it. Every
finding was checked in the code before acting; behaviour claims were reproduced with a
test.

## Accepted and fixed

| Finding | Commit |
|---|---|
| The sitemap build's timeout went from 10 to 50 minutes, but doctor and the installer still treated a Lifeline `rescue_after` above 30 minutes as safe: a 40-minute value let Lifeline re-run a live build. Floor raised to 50 in both, with a test that ties it to the longest declared `timeout/1`. | `26bc786d0` |
| `Sources.Publishing.group_has_posts_for_language?/2` still rescued everything to `false`: a database timeout there dropped a group's listing from a build that then published. Transient errors now fail the build. | `2642082c2` |
| The build job always wrote the files with `xsl_style: "table", xsl_enabled: true`; with on-request generation gone the HTML view style and its switch on the settings page had no effect. The job now reads both. | `8f56a24c1` |
| A request for `Example.FR.` (trailing dot) fell back to the default set in domain mode. | `c5e620570` |
| IndexNow retries a 403 because another node may serve the old key file for up to five minutes, but Oban's default backoff spends all five attempts in about 90 seconds. `backoff/1` is now 1, 2, 4, 8 minutes. The rotation test also now proves that two keys for one generation are two jobs. | `b3944d298` |
| A console item larger than a whole check-in's room was deferred every round and never seen. It now goes as that item's error ("too large to send"). | `762debfab` |
| Four places still showed a managed organization's `.invalid` placeholder email (library owner in two lists, library members in two screens). | `b370ab85b` |
| The re-enable test used an every-check-in item and passed without the `sent` reset it claims to cover; a new test switches an hourly item off and on between check-ins (checked by removing the reset: it fails). | `371091d89` |
| Re-review: `sendable/3` measured a value against the room left after this round's tombstones, so a value that fits an empty check-in was sent as "too large" in a round with tombstones. It now measures against the whole budget. | `6184b2528` |
| Re-review: `Sitemap.regenerate/1` (the synchronous writer) still built the files with the default style and the HTML view on. The settings-to-options mapping is now `Sitemap.xsl_opts/0`, used by both writers. | `7e6626f17` |
| Doctor's crontab check read only `{Oban.Plugins.Cron, crontab: ...}` and top-level `crontab:`, so a host on Oban 2.24's `{Oban.Cron, ...}` or `cron: [crontab: ...]` got a false "missing from the crontab". | `8a5169cee` |

## Rejected, with the reason

- *Cross-server mix (A has N+1, B still N, crawler gets A's index then a 404 from B).* The plan accepts PubSub plus a 30-60 s poll; the window is the poll interval after a missed broadcast.
- *Two containers sharing `local_dir` and the same pid.* Needs a shared tmp volume between containers; `local_dir` is per server by design. Worth one sentence in the README if hosts ask.
- *Requests before the first settings snapshot read the settings cache.* Same as before the change, bounded by the 5-minute cache; only while the database has been down since boot.
- *A killed build stays `building`.* The admin page and doctor report it after 70 minutes, and the next publish cleans it up.
- *Concurrent builds when "regenerate" is clicked during a build.* The publish is serialized under an advisory lock and the newer generation wins; it costs a second build, not correctness.
- *V243 manifest does not record `STORAGE EXTERNAL`.* The manifest format has no storage column for any table.
- *`RESET lock_timeout`* is the convention of every migration since V163.
- *Noindex still serves the previous generation's chunks for an hour; unservable uppercase file names; scheduling not re-armed after disable/enable.* The first is the documented previous-generation window, the other two predate this change set.
- *IndexNow: lost submission when Oban is down at publish; retries resend a batch that succeeded; per-origin rather than per-host cap; `&#39;`; foreign hosts in a source; route shadowing of `/indexnow-*`; stale noindex/key on another node; an older result overwriting a newer card.* Best-effort by design (plan), harmless to the engines, or cosmetic.
- *Console: deferred items take slots before high-priority ones.* Deliberate (starvation-free); a core item is still sent at least every other round, and the heartbeat is never affected. See "For Max".
- *Console: a 64 KB item is acknowledged as sent.* The console stores and shows it as an error card ("not stored: larger than 64 KB").
- *Re-review: the "too large" stub can itself exceed a budget of 0.* The budget is a fixed 1 MB less a margin; no real check-in has a room smaller than the stub.
- *Legacy discovery accepts an unrelated app whose login page carries `return_to=/console/link`; 121-byte module keys; live frames over 256 KB; preview after ack; touched-files summary misses a custom `priv:`; `--prefix public` over a configured named prefix.* Rare inputs, cosmetic, or not part of this change set.

## For Max

- The **"Clear All Sitemaps"** button on Settings -> Sitemap now only queues a rebuild (the published sitemap stays until the new one is published), but its label and the flash still say "cleared". "Regenerate All" does the same thing. Remove the button, or reword it (new strings in ten catalogues)?
- **Deferred-first ordering** in `Items.fit/3`: keep it (nothing starves), or put `:high` items first always (core items every round, a deferred low item can wait longer)?
- `FileStorage`'s writers (`save_index/1` and friends) are gone. Nothing in this tree calls them; a host that did would get `UndefinedFunctionError`. Worth a CHANGELOG line.

## Tests and gate

Affected suites after the fixes: sitemap integration + unit, oban_config, doctor, console agent items, the new libraries test (178 sitemap tests after the last fix, 343 + 97 + 29 overall, 0 failures). `mix precommit` on the Hex lock: passed (compile, unused deps, test.compile, format, credo --strict, dialyzer, 1716 JS tests).
