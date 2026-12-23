# Research: Reopen Closed Tab (`⇧⌘T`)

## Key Decisions

1. **Immediate teardown vs. deferred live-session resurrection**
   - **Decision**: Keep immediate `onPanesClosed` teardown and reconstruct reopened tabs/panes from immutable value mementos.
   - **Rationale**: Avoids zombie `WKWebView` memory retention, orphaned PTY/plugin processes, and TTL timer complexity. Notes are CRDT-backed and reconstruct cleanly; web/plugin panes re-instantiate from their URL/descriptor.
   - **Alternatives considered**: iTerm2-style 5s deferred teardown grace buffer (deferred as YAGNI unless live PTY resurrection is explicitly requested).

2. **In-memory per-layout history vs. persisted disk snapshots**
   - **Decision**: In-memory per `WorkspaceLayoutID` (`closedHistoryByLayout`), capped at 25 entries, cleared on `deleteLayout(id:)`.
   - **Rationale**: Preserves full `WorkspacePaneState.history` + `historyIndex` (which `PersistedSplitNode` does not currently serialize), avoids bumping `WorkspaceLayoutSnapshot.currentVersion`, and naturally works for detached windows (`layoutStore == nil`).
   - **Alternatives considered**: Persisting in `WorkspaceLayoutSnapshot` v3 + disk reconciliation in `WorkspaceLayoutStore`.

3. **Shortcut conflict resolution with `CommandID.calendarToday`**
   - **Decision**: Move `CommandID.calendarToday`'s `macDefault` from `⇧⌘T` to `⌃⌘T` (`[.command, .control]`), freeing `⇧⌘T` for `CommandID.reopenClosedTab`.
   - **Rationale**: `⇧⌘T` is the universal macOS/browser shortcut for Reopen Closed Tab; `calendarToday` only used `⇧⌘T` because `⌘T` was taken by New Tab, and `⌃⌘T` has zero conflicts across `CommandRegistry.builtIns`.
