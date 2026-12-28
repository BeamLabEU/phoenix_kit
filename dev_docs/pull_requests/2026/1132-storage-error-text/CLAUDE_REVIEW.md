# PR #1132: Fix raw error terms on the storage admin pages and a crash on a non-numeric upload size

- **Author:** timujinne
- **Reviewed at:** `e1cd9b409`, 2026-12-28, merged locally with `main` (which has #1131)
- **Verdict:** good to merge, no blocking finding.

The four screens now show a phrase instead of a term, and the settings page reads the upload size through
`Storage.max_upload_size_mb/0`. The copy check logs a class of the failure only: a status, an error code
matched as at most 64 letters, digits and dots, or a known file system or network error. No text of the
provider's reply reaches the page or the log. The folder, repair and reset failures are logged raw; they
are file system and database errors of the site itself and hold no storage credential.

## Findings

### IMPROVEMENT - MEDIUM: the upload API read the size on its own (fixed)

The PR names this and leaves it. With it merged, a stored `0` or negative size is shown as the default 500 on
the settings page while `POST /api/upload` refuses every file with "too large", so the page would hide the
cause. The endpoint now asks `Storage.max_upload_size_mb/0` too. The setting's value follows the settings
cache there, as it does for the media browser.

### NITPICK: a few network errors get the general phrase (left)

`:econnreset` and `:ehostdown` read as "the storage reported an error", not "could not be reached". The log
line names them when the reply is a text.

## Gate

Storage, controller and page tests: 6401 (+ 16 doctests), 8 failures, all in the OAuth client tests, which
expect an empty table and found three clients another run left in the shared test database on 2026-12-22.
Those files pass on a clean database (60 tests, 0 failures). Credo, Dialyzer, format and 1716 JavaScript tests
pass. The full `mix test` was not run.

## Not checked

A browser and a live cloud storage. The wording of the translations.
