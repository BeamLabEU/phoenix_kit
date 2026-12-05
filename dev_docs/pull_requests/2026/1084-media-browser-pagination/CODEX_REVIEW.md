# PR #1084 — Media browser pagination

Reviewed at `76dd86733`, including both follow-up commits. Traced the page-size selector through the LiveComponent, the paginated listing and the host URL patch. Auto remeasurements anchor on the open file when it is on the page and replace the history entry. Pickers retain their host-provided size.

**NITPICK** — The URL parser comment still said a fixed page size ignores `per_page`. The browser uses that value to translate the page number so the first file from the shared URL stays on screen. Corrected the comment. The existing LiveView test exercises that translation.
