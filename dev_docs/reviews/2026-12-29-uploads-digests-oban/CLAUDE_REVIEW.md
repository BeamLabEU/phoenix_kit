# Review of the 18 open core PRs, 2026-12-29

All by timujinne. One review per PR is in `dev_docs/pull_requests/2026/`. **Verdict:** all are good to merge; no blocking problem found.

| PR | Title |
|---|---|
| #1135 | Fix the media picker crashing on a video or audio filter, and the filter doing nothing |
| #1138 | Fix a size with a row and no object never being made again |
| #1139 | Fix the organization page putting an old tax rate back over the billing one |
| #1140 | Fix the upload panel listing an unsaved file as uploaded |
| #1141 | Fix the upload panel sending or counting an already saved file |
| #1142 | Fix what a failed send leaves in the log |
| #1143 | Add wrap_label to translatable_field and decimal_input |
| #1144 | Fix a resumable upload damaged by a cancel while a chunk is written |
| #1145 | Fix failed saves listed as uploaded or blamed on a missing bucket |
| #1146 | Fix the upload panel losing files past max_entries and stalling on a skip |
| #1147 | Fix uploads stuck or sent against a cancel around a dropped connection |
| #1148 | Fix one unreadable notification setting stopping the digest sweep |
| #1149 | Fix the leftovers of failed saves and say in the row why |
| #1150 | Fix mail subjects and addresses reaching the debug log |
| #1151 | Fix digests lost or sent twice |
| #1152 | Fix lost-sizes jobs piling up while a storage does not answer |
| #1153 | Fix unique jobs failing on an Oban schema older than v14 |
| #1154 | Fix the annotated thumbnail keeping an older picture than the shapes |

## Order

Several contain others, and the tips merge into `main` without a conflict:

- Uploads: #1135 → #1140 → #1144 → #1145 → #1149
- Upload queue: #1141 → #1146 → #1147
- Mail and digests: #1142 → #1148 → #1151, and #1150
- Lost sizes: #1138 → #1152
- Oban and thumbnails: #1153 → #1154
- Alone: #1139, #1143

## Checked

All 18 merged together: 20,452 tests, 0 failures (34 skipped, one excluded for a missing database role), the first full run any of them has had; `mix precommit`; 1,765 JS tests; no untranslated or fuzzy string in the nine translated languages.

Not checked: any PR by itself, a browser, a real storage, mail or Telegram service, LiveView 1.1.

## Changed by the review

- A comment in the two upload bundles put back above its function (#1147).
- The Oban rule in `AGENTS.md` (#1153).

## Left open

- Nine unique jobs in automation, billing, bookings, console and customer_support still rely on Oban's default states (see #1153).
- The media browser's panel counts a file it could not store as uploaded (#1145).
- Try in a browser before the release: a batch upload in Media and in the picker, a cancel, a dropped connection, and the tax form on the organization page.
