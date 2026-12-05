# PR #1087 — Guard unsaved viewer changes

Reviewed at `76dd86733`, including both follow-up commits. Traced the stacked host dialog’s cancel and backdrop handlers through the viewer guard and its LiveView close event.

**BUG - MEDIUM** — When a host dialog relayed a native cancel to a clean picker viewer, it called `hidePopover()` while the LiveComponent still held its open file. The viewer’s next `updated()` called `showPopover()` again. The picker now declares its existing `close_viewer` event, and the relay sends it to the owning component after the child guard allows dismissal. The regression test covers refusal and a single close sent to the child component, with the host still open. A LiveView assertion checks that the picker renders the event.
