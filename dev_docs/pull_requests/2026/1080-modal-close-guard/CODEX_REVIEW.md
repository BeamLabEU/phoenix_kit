# PR #1080 — Ask before discarding modal changes

Reviewed the modal and resizable modal components, the client-side question, close notification, dirty-state tracking, and Escape handling.

- **BUG - MEDIUM** — Pressing Escape in a focused field with its own LiveView Escape binding both canceled the inline edit and opened the discard prompt. The dialog now recognizes that binding on the event target and suppresses the native close request while letting the key reach LiveView. The hook test also checks that a binding for Enter leaves Escape available to the dialog.

The hook tests simulate DOM events. Native browser handling of a non-cancelable close request remains a limitation of the guard.
