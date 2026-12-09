# Stable menus during workspace sync

A household member can open a native dropdown in a shared workspace and take time to choose an action. A completed sync check with the same status should leave the menu steady.

## Acceptance

- With a shared workspace synchronized and a toolbar dropdown open, let several successful polls complete. Repeated polls with unchanged status emit zero sync-status notifications and cause zero menu updates through that publisher.
- The first successful poll still reports the transition to synced. Pending changes, connectivity failures, recovery, and approval requirements continue to report their real status transitions.
- Workspace synchronization still imports remote changes and retains pending local changes for retry. Verification uses a disposable group and synthetic notes.
