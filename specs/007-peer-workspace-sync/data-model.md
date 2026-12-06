# Data model · Peer workspace sync

## Identity and enrollment

| Entity | Fields and ownership | Rules |
| --- | --- | --- |
| Workspace | UUID, environment, pinned Kind2 endpoint ID and authority public key, optional custom relay URL (`None` = Iroh default public relays) | The invite pins workspace and authority. The staging identity, keys and root are separate. |
| Peer | Iroh keypair and endpoint ID, stable household person ID, device-local display name | Kind2, each iOS installation, and each desktop folder peer have their own endpoint. Store the phone's secret in Keychain and desktop peer secret with `0600` permissions in its state directory. Link person details through stable IDs. Display names grant no permissions. |
| People file | Root `.household.json` on Kind2 with stable person IDs, display names and optional details (no permission fields) | Operator-editable. Validate updates before publishing. Treat as workspace metadata and exclude it from the ordinary Markdown catalog and editor. |
| Roster | Workspace ID, monotonic sequence, issued and expiry timestamps, people records and authorized endpoint entries, COSE signature | Kind2 is the signer. Peers persist the highest verified roster for offline mentions and properties and for admission. A revocation denies new joins and ends active sessions once the peer receives it. Secrets and invite material stay outside both records. |
| Invite | Workspace ID and Kind2 address, high-entropy invite ID, inviter, proposed person or display name, validity interval, COSE signature | A permitted inviter signs the invite. Kind2 alone consumes the invite ID and binds the recipient's authenticated endpoint in a transaction. Retrying the same redemption returns the same result for that endpoint. A different endpoint fails. |

## Workspace documents

| Entity | Fields and ownership | Rules |
| --- | --- | --- |
| Workspace catalog | One Loro document per workspace. Maps keyed by canonical lowercase document UUID for entries and tombstones. | Entries bind UUID to normalized relative Markdown path. Visibility derives from the catalog. A tombstone takes precedence over that ID's live entry. Reject invalid catalog changes before recording them. |
| Note | Immutable document UUID, Loro text named `content`, current Markdown | Ordinary app-created paths are reserved at creation with a readable slug and stable unique suffix. Markdown relative links use the final path. Keep externally authored paths where safe and unambiguous. A leaf note stays beside its parent, with descendants in its companion directory. |
| Path claim | Catalog UUID and portable path, comparison key for normalization and case folding | Validate NFC, portable byte limits, relative components, extension and uniqueness in the shared core. Reject absolute paths, traversal, backslashes, hidden components and unsafe names. Kind2 opens paths beneath the configured root without following symlinks. |
| Tombstone | Document UUID, delete operation and recoverable content history | Deletion hides the ID from the live index. Later content updates to the ID stay recoverable. A new note at the same path uses a fresh ID. External renames appear as removal plus creation. |
| Directory landing | Canonical `README.md` within a directory | Seed the root landing document. If two peers create a previously missing landing page, select the live claim deterministically and retain the other content as a visible conflict. Links to the landing are links to the directory. Keep ordinary file paths distinct before linking. |
| Presence | Document UUID, authenticated endpoint, session, display name, editing position/activity and expiry | Ephemeral. One open note per installation contributes presence. Discard activity on close, disconnect, expiry or membership loss. Keep it out of persistent logs and checkpoints. |

When external files introduce a conflicting path or unsupported normalization, stop materializing that entry and keep both contents recoverable. Report affected entries without leaking their content into diagnostic logs. The join is scoped to the pinned workspace. Room names carry IDs.

## Persistence and progress

| Record | Durable contents | Write boundary |
| --- | --- | --- |
| Checkpoint | Committed Loro snapshot, optional pending causal bytes, applied version, per-room handoff coverage | Serialize document changes and update these together in SQLite. Restore the snapshot before reimporting pending bytes. iPhone starts offline from this store. |
| Folder file projection | Work queue, target path and expected prior checkpoint or fingerprint, last applied Markdown revision | Used on both Kind2 and desktop folder peers (e.g. `~/Sync/household` on macOS). A transaction records the work before modifying the file. Use atomic filesystem operations and preserve displaced external work before replacement. Replay idempotently if the process stops between a file write and completion. |
| Sync progress | Saved locally, pending Kind2 handoff, or confirmed Kind2 coverage of a document version | Device-to-device exchange can make a change visible on both phones. Confirmation that Kind2 has it comes from Kind2's durability evidence. A failed disk write or missing dependency leaves coverage pending. |

The initial catalog and each note may arrive separately. Show newly discovered notes as available after their content checkpoint is present, and keep an in-flight link target recoverable until catch-up completes. Local creation of a child, its catalog record and its parent link share one local commit. Once peers settle, both notes and links converge without requiring a second wire protocol.

A workspace has one signed roster, one catalog and many document rooms. A person can have multiple endpoint IDs (iPhones, Mac desktop folder peer, etc.). Each local peer has one checkpoint per persistent room. Kind2 and any desktop folder peer maintain real `.md` projections and recoverable displaced edits. The peer engine owns the catalog and Loro state. `apps/backend` owns file materialization for both Kind2 (`serve`) and desktop folder peers (`join` / `sync`). Swift projects editor and connection state through the binding.
