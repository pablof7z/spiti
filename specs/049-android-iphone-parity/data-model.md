# Parity data model

| Data | Durable identity and owner | Behavior across clients |
| --- | --- | --- |
| Group session | Joined group ID, vault and enrolled peer device | Keep independent cached snapshots and sync state per group. An active selection changes presentation. Flush writes against the originating vault using that group's identity. Removal closes that group's session. |
| Roster | Stable person ID and device endpoints in the peer | Hiding is separate from revocation. A hidden person's identity still resolves in existing records. A revoked device cannot write or use the group Agent. |
| Document | Group ID and peer note ID, canonical workspace path | A folder resolves to its README where present. Keep the underlying file, title, icon and canonical route coherent across rename/move. Frontmatter covers shared fields including inherited archive/lock, attached view references and Quick Actions input. |
| Editor session | Note identity, committed revision, local draft, block/caret selection | Segmentation is derived through the document codec. Focus changes walk blocks without remounting the whole document. Writes preserve concurrent work and keep failed drafts. Explicit save only follows a successful flush. |
| View definition | Markdown note of type `view`, JSON `spiti-view` fence, path references | Resolve at most one base and AND its filter with the overlay. Keep column IDs and list order stable. Use the same date, archive, mentions, assignments, and field semantics as iPhone. |
| Attached view and pin | Attachment ID under page `views`; pin under `pinned_by_person` | History entries carry the selected attachment. Each member's pins sync to their devices, including concurrent updates by other members. |
| Kanban card | The source Markdown note plus ordered column matching | Move effects update only the specified frontmatter keys. Empty values clear a property. A rule-free fallback catches unmatched cards. Check that creation can satisfy its effective rule before writing. |
| Quick Action | Stable ID in path settings, local overrides, bounded scope and target | Compute defaults and applicability against the source path, collect permitted choices and write through normal note creation. |
| History and Agent | Peer version/actor data; Agent group plus session ID | Restore produces a revision. The explicit-save marker is idempotent for a committed edit. Agent streams use an enrolled key and group-scoped cache. |
