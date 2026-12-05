# PR #1086 — Duplicate on the Media page

Reviewed at `76dd86733`, including both follow-up commits. No new findings.

Traced the installation’s `media_allow_link` setting and the current library’s viewer restriction through to the component. Duplicate uses the shared folder dialog and inserts a folder link for a homed file. The PostgreSQL-backed tests exercise the normal link, an existing link, a restricted viewer, a managed library and a library switch. The previously documented race in concurrent result counts remains.
