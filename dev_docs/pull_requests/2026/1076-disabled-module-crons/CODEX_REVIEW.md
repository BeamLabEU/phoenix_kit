# Review of PR #1076

**BUG - MEDIUM.** The installer bounded each module's state query, then ran its confirmation read synchronously while update mode was lifted. A slow confirmation could exceed the shared deadline. After restoring update mode it also granted each worker's name lookup a fresh timeout, even when several workers belonged to one module.

The confirmation now runs in a monitored process with the remaining budget. A failed or timed-out confirmation discards the advisory notes. Module names share the deadline and are read once per confirmed owner. The tests cover a slow confirmation and two workers sharing a name lookup.

The initial database availability check still precedes lifting update mode. A module that converts a transient read failure to false before a successful confirmation can still receive an inaccurate comment. Its cron entry remains active.

The targeted ExUnit run included both switched-off suites with PostgreSQL, the installer splice tests and the cron backfill tests.
