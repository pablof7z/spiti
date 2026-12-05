# Live WebSocket Contract

## Connection

- Upgrade `GET /v1/live` at `wss://notes-staging.f7z.io`. Authenticate with the existing `Authorization: Bearer <credential>` header before upgrade. Reject invalid or revoked credentials with HTTP 401. Require the exact path without query parameters and reject redirects on iOS.
- The client sends one `join` within five seconds of opening. The server verifies the note exists and assigns a random peer ID for this connection. The pilot's existing approval covers shared notes. Opening another note uses a fresh connection.
- Use UTF-8 JSON text messages, up to 1 KiB per message in either direction, without compression. Cap sessions at 32 for the pilot and close a slow consumer whose pending output exceeds 64 KiB. Send validation or authorization closure codes without private content.

## Client messages

| `type` | Fields | Meaning |
| --- | --- | --- |
| `join` | `noteID` UUID, `name` string | Open a note. Name is a single-line trimmed string, 1–240 UTF-8 bytes. Derive a bounded presentation name in iOS, with “Someone” for an empty name. |
| `presence` | `editing` boolean, `range` object or null | Replace the previous state and renew the lease. An optional `activity` counter increases on committed keyboard input. A range contains integers `revision`, `start`, and `end`. |

Send the latest changed position at most ten times per second. Renew every two seconds, including while idle. Publish promptly after committing local composition or applying a revision if the selection can be located. Send a null range for an unsafe or unavailable selection. An idle viewer can retain their last valid caret. The server checks ranges against the joined note's current revision and UTF-16 length, rejects split surrogate pairs, and treats a stale revision as a null range. Receiving iOS code checks grapheme boundaries after projection. Invalid message sequence or malformed input closes the socket with a policy error.

## Server messages

| `type` | Fields | Meaning |
| --- | --- | --- |
| `joined` | `peerID` UUID, `revision` integer, private `writeID` UUID | Join accepted. Current head is a sync hint. Send current eligible peers separately as `peer` messages. |
| `peer` | `peerID` UUID, `name` string, `editing` boolean, `range` object or null, `leaseMS` integer | Latest peer state and remaining lease, with a maximum of 6,000 ms. Optional `activity` and `typingMS` identify the last input and remaining name-label time. Deliver to other approved sockets for this note. |
| `departed` | `peerID` UUID | Remove the peer and marker immediately. |
| `changed` | `revision` integer, optional `splices` and `author` | A new head committed in the existing sync exchange. Wake durable sync if the local revision is older. |

Use the joined note as the scope of every subsequent frame. Compare authorization and peer identity separately so devices sharing a credential see each other. Check the captured credential against current approval before accepting updates and sending live traffic, and at least every two seconds on the lease timer. Close denied connections with WebSocket policy code 1008 and discard their presence. A socket that misses renewal expires after six seconds, measured from its last accepted update. Remove it on the next timer sweep. The receiving client clears any peer on socket teardown and enforces the advertised expiry independently. On service shutdown close live sockets before closing SQLite.

## Durable exchange and retry

- The sender presents its private `writeID` as `X-Notes-Live-Write` with its ordinary sync write. Attribute the revision only when the writer is currently joined to the same note with the same credential. The author sees their own revision notification without an author label.
- Optional splice entries describe the prior body by UTF-16 `start`, `removed`, and `inserted` lengths. The client tracks surviving highlights in memory and shows them only on the matching revision. Omit these details when they exceed the message limit or bounded diff work.
- Emit `changed` after the durable transaction commits a new head. A receipt replay does not emit it. Emit to every approved subscriber, including the writer, to avoid inferring writer identity from a shared token.
- The client coalesces duplicate or out-of-order hints by maximum revision. If a hint arrives during an exchange, compare it to the result after applying the exchange and fetch again if needed. Retain normal backoff on failure. Reconnect starts a fresh subscription and wakes an exchange. Continue the existing fallback polling with or without the socket.
- Keep the [sync API](../../002-collaborative-ios-notes/contracts/sync-api.yaml) response format compatible with older clients. Presence logs report counts, status, and timing without note identifiers, names, ranges, bodies, or headers.
