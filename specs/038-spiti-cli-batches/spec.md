# Spiti CLI note batches and properties

**Branch** `038-spiti-cli-batches`  
**Date** 2026-12-14

An agent can publish a set of Markdown notes to an explicitly chosen Spiti group, inspect the changes before publishing, and recover from an interrupted batch. It can read or change individual properties on a note path without rewriting the body.

## User stories

1. **Target a group.** List the groups available on the configured peer, select one by name or UUID, and have the receiving peer verify its UUID for each new request. An old peer or a different group must reject the new operation before it writes.
2. **Publish and resume a batch.** Submit a JSON manifest of Markdown source files and destination paths. Preview reports prospective changes and conflicts with no writes. Create is the default. Replacing a note requires its expected SHA-256. A batch produces one result per path, including partial success, and a retry skips content already present without writing it again. Each page is written as one complete revision. A different existing page, stale revision, or conflicting folder edit is preserved.
3. **Manage properties by path.** List and get leading frontmatter fields by key. Create a missing field, update an existing field, or delete a field using the note revision returned by a read. Preserve the body, unrelated properties, and their formatting. Refuse ambiguous frontmatter and locked notes. Lock control remains with the existing note-lock workflow.
4. **Report what was saved.** Return the group UUID, destination, disposition, resulting SHA-256 where available, and whether the peer's saved checkpoint has confirmed coverage. A successful local write alone does not confirm delivery to a named device.

## Boundaries and acceptance

- New requests use the local control socket and the peer's existing group membership. They accept only workspace Markdown paths, reject aliases within a batch, and leave the current legacy CLI contract available. The process reads manifest content files locally and transfers only their Markdown to the selected peer.
- A synthetic two-group fixture must reject a mismatched write, dry-run an edit without persisting it, preserve a conflicting page, and safely replay a partial batch. An index can be published after its children succeed.
- A synthetic note must round-trip property CRUD and preserve non-target bytes. Tests must cover stale revisions, opaque metadata, and locked note spellings.
- The companion expressive search work must use the existing Saved Views query representation and behavior. It has its own integration plan because it spans the search evaluator and CLI.
