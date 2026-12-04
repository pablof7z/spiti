# Data Model · Live Note Collaboration

## Durable state

| Entity | Source of truth | Live use |
| --- | --- | --- |
| Approved credential | Existing SQLite installation record, with token in iOS Keychain | Authorizes sync and live traffic. Multiple phones may share it. |
| Note and revision | Existing SQLite note head and immutable revision body | Defines the shared text that a range refers to. |
| Pending draft and receipt | Existing phone checkpoint and server mutation receipt | Preserve local changes, retries, and acknowledgement order. |
| Display name | Existing local Settings value | Send a bounded copy on join. |

Use the existing storage formats. Live data is absent from both checkpoints and SQLite.

## In-memory state

| Entity | Fields | Lifetime |
| --- | --- | --- |
| Live session | Random server peer ID, authorized credential reference, one note ID, display name, editing state, optional range, last accepted update | One foreground note connection. Close or expire it to remove its state. |
| Remote peer | Peer ID, display name, color for this editor session, editing state, latest range, receipt time | Current editor session. Expire even if the device has yet to detect a broken socket. |
| Cursor range | Positive shared revision, UTF-16 `start` and `end` | `0 <= start <= end <= length`. Equal endpoints represent a caret. |
| Required revision | Highest revision hinted for the active note | Fetch until a successful apply reaches it. Ignore callbacks from a previous connection or editor context. |

## Position rules

1. Publish against the phone's confirmed `sharedBody` and its revision. Verify the selected range against the actual editor text. Compare the exact UTF-16 units of both buffers and require grapheme boundaries.
2. If the editor displays pending text, find the longest exact shared prefix and suffix at grapheme boundaries. A nonoverlapping prefix and suffix identify the changed middle. Refuse projection when their overlap makes alignment ambiguous. Project ranges located strictly outside the changed middle through the length difference. A local caret inside a pure, unambiguous insertion can map back to the shared insertion gap. Withhold a selection that intersects a change or an incoming caret at an ambiguous insertion gap.
3. Keep the latest remote range while it is fresh. Render it only after the referenced revision is confirmed locally and the range maps to the visible text under the same rules. When a later revision supersedes a range, wait for the sender to republish. Refresh after a sync apply even when UIKit emits no selection change.
4. While UIKit has marked text, withhold presence for that selection and defer applying an exchange to the editing state. Commit local composition against its original base, then apply the deferred response in the existing serialized coordinator. On cancellation, rely on the frozen mutation and normal receipt retry. A failed local save keeps its existing retry behavior.

## State transitions

- **Join** — After opening an existing shared note, authorize the socket and load current head and live peers. An offline-created note starts live sharing after it receives its first confirmed revision.
- **Update** — Throttle positions to the latest sample. Renew presence while connected. Send editing state with a null range during an unsafe projection, or when local text input has lost focus.
- **Catch up** — A revision hint or reconnect wakes the same sync loop. Peers update when their editor can publish against the confirmed revision again.
- **Leave** — Close on Back, scene inactivity, credential change, or note switch. Server disconnect or lease expiry removes the peer. Socket reconnect creates a fresh peer ID.
