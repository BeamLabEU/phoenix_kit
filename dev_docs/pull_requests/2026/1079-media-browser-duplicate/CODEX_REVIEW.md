# PR #1079 — Duplicate a file into another folder

Reviewed the opt-in grid, list and bulk actions, the folder picker, the LiveComponent's scope and ownership checks, and the storage operation that inserts a folder link.

- **BUG - MEDIUM** — The file menu accepted an invalid UUID into the selection. Submitting the dialog could then fail while Ecto loaded the selected files. The menu handler now validates and normalizes the UUID before opening the dialog. A LiveView regression test checks that an invalid ID leaves it closed.
- **BUG - MEDIUM** — A file deleted between selection and confirmation disappeared from the result count. The action now counts missing or filtered file rows as unsuccessful and skips loading selected folders. The mixed-result integration test includes a missing file alongside a successful link, an existing link and a refused file.
