# Contract · Loro Protocol v1 over Iroh

The [upstream v1 specification](https://github.com/loro-dev/protocol/blob/1776306b473e2dd618975383c498a282851c1837/protocol.md) governs message encoding and room behavior. Household supplies a transport binding and document schemas. The same binding runs on both iPhones and Kind2.

## Transport binding

- Advertise one ALPN for Household's binding of Loro Protocol v1. Endpoints connect via authenticated Iroh using Iroh's default public relays (`presets::N0` / `RelayMode::Default`) unless a workspace pins a custom relay URL or loopback fixture port. Each endpoint can dial and accept. A relayed connection uses the same stream and room semantics.
- Carry each unmodified binary Loro Protocol v1 message as a Tokio length-delimited frame on an ordered bidirectional stream. Use a big-endian unsigned 32-bit payload length and a 256 KiB payload cap. Use upstream fragment messages for larger logical updates. Validate frame headers and `DocUpdate` element counts against remaining frame bytes before calling `loro_protocol::decode()`, bounding allocations deterministically against malformed input.
- The opener is requester for that stream. Its peer is receiver. Each side can open a requester stream on the same connection for the outgoing updates it needs acknowledged. Apply the upstream receiver-push acknowledgement rules. Use QUIC liveness and reconnect to restore sessions.
- Use current v1 messages and status codes. Unexpected disconnect discards transient session state. Rejoin using the durable local version, recover missing changes and resend outstanding work idempotently. Honor explicit eviction and the upstream rejoin rule.

## Room contract

| Room | Loro kind | Admission and purpose |
| --- | --- | --- |
| `membership` | `%LOR` | Approved peers may read authority-signed roster records. Kind2 is the writer. Kind2 verifies new enrollment and returning identities against its current membership records before returning the roster. The signed roster includes people IDs, names and details for locally cached mentions and properties. Kind2 validates root `.household.json` before signing updates. Endpoint signing secrets and invite tokens remain private. |
| `catalog` | `%LOR` | Approved workspace peers read and write the shared file index and tombstones. Catalog validation precedes durable acceptance. |
| `note/<uuid>` | `%LOR` | Approved workspace peers exchange content for catalog-listed IDs. Subscribe as IDs become known. Observe tombstone and recovery rules before projecting a path. |
| `note/<uuid>` | `%EPH` | Approved peers viewing or editing the note exchange transient presence on a dedicated push stream. |

Provisioning data selects the workspace before rooms open. UUID room identifiers are bounded independently of path length. Each peer uses the same workspace-level verification and room policy. A future restricted directory requires an access-scoped catalog and room policy before it may be shared. Read-only roster updates are accepted as authority data only after signature, freshness, workspace and sequence validation.

## Admission

1. The invite selects the workspace authority, Kind2 endpoint and the relay address. The joining installation creates and retains its own endpoint identity.
2. The standard Loro join authorization payload carries signed roster proof, or a signed invite for initial enrollment. Kind2 verifies current issuer permission and consumes the invite against the authenticated remote endpoint atomically. A returning approved endpoint may refresh an expired roster in the Kind2 membership room because Kind2 verifies it against current authoritative state. That join gives access only to the roster.
3. Before granting a regular room, verify both endpoint identities against the latest valid signed roster for the workspace. Treat signed records as workspace data. Reject expired, revoked or cross-workspace access before returning room contents.
4. Revalidate when the roster changes, membership expires or a peer reconnects. A newer verified roster can travel with normal joins. Phones with expired grants keep their local workspace and reconnect to Kind2 to refresh approval.

## Progress and failures

- A Kind2 requester can pull missing room updates. A phone pushes work awaiting Kind2 confirmation on its requester stream. Before sending a successful update ACK, the receiver verifies its durable integrated coverage. Kind2 completes any corresponding Markdown write before acknowledging that change. A successful ACK for a catalog entry alone cannot confirm its note contents.
- Save unresolved causal data but leave it unconfirmed. Use the existing application-error acknowledgement and a version-aware rejoin for a batch that needs missing dependencies. On retry ACK only when the exact batch is covered. Successful reconnect can also establish coverage from the receiver's persisted advertised version when required file writes are complete.
- Return the standard join or update failures for denied access and invalid data. Back off after recoverable connection or storage failures. The binding adds no message types for status, repair or enrollment.
- Local editor status reflects local write failure, pending Kind2 confirmation and confirmed handoff. Presence is scoped to the active editor. Backgrounding closes foreground subscriptions. Bring them back on activation and recover from stale state.

## Live presence

- Keep one ordered, bidirectional presence session per peer pair and note. Public peers agree on a requester using endpoint ID order. A loopback fixture uses its configured invite route. The presence connection uses the same Iroh endpoint, ALPN and relay path selection as document sync. It can reuse a warm connection when the open note changes.
- The requester advertises `push/1` in the ephemeral room join version. A supporting receiver returns `push/1` in the join response metadata. Both endpoints verify current group membership and the note's catalog entry. A membership or catalog change revalidates the running session.
- The stream carries the latest viewing, editing or UTF-16 selection state in `DocUpdate` messages. The requester limits outstanding batches and the receiver acknowledges them. Rapid cursor changes coalesce before sending. Presence stays in memory and only appears while the local device has the same note open.
- A requester sends `Leave` when it closes or changes notes. A receiver sends an empty state when its local note changes. Transport closure, permission loss and lease expiry clear the remote state. A two-second heartbeat renews the eight-second lease.
- The Rust peer engine signals visible state changes immediately to Swift. Document synchronization and local presence each advance independently. A peer that hasn't updated to `push/1` can still exchange documents and needs the new version for live presence.

## Local boundaries

Swift submits workspace content, edits, invite actions and activation to the peer engine and receives document and UI-ready status changes. It owns editor rendering, selection and navigation. The Rust desktop/server binary (`notes-kind2`) supports two roles:
- **Authority peer (Kind2):** `bootstrap`, `invite`, `revoke`, `serve <state> <markdown-dir>` — owns `authority.key`, signs the roster from root `.household.json`, serves peers, and projects/watches Kind2's Markdown directory.
- **Desktop folder peer (macOS / Linux, e.g. `~/Sync/household`):** `join <state> <invite>` and `sync <state> <markdown-dir>` — enrolls as an ordinary approved member peer (no `authority.key`), exchanges catalog/notes with Kind2 and sibling peers over Iroh, projects accepted notes to real `.md` files, and reconciles external edits (such as Obsidian) back into Loro.
