# PR #1085 — Resize the media viewer

Reviewed at `76dd86733`, including both follow-up commits. Checked the grip markup, saved sizes, portrait and landscape drag math, and the instant viewer’s reuse of the saved size.

**BUG - MEDIUM** — In landscape, moving down an east grip by 20 pixels and right by only one pixel fixed the width and wrote it to local storage. The next open restored that accidental width. The drag now starts only when travel reaches the threshold on an axis the grip can resize. The regression test exercises both vertical and horizontal edges and checks the styles, storage writes and resize events.
