# Sync and Editor Contract

The Release app has one compiled HTTPS origin. It sends its Keychain credential in the Authorization header and rejects redirects. The shared service authenticates before reading or writing notes and before returning a stored receipt. It never uses the display name for access. Token issuance, rotation, and revocation are local operator commands on the service host. [OpenAPI](sync-api.yaml)

## Exchange

- The active client sends `POST /v1/sync` with an optional single mutation. With no mutation this is a poll. A successful response contains all current authorized notes, and a receipt if the client sent a mutation. Response bodies are private and non-cacheable.
- A write uses an empty base for an offline creation, a committed revision for a normal edit, or a previous accepted submission when the editor changed during an exchange. A submission reference must belong to the same installation and note and point to a write receipt. Base text always comes from stored service state.
- For a new mutation, the service validates the authenticated request, loads the current head inside the write transaction, then commits the revision and receipt together. A retried UUID with the same semantic request returns the original receipt plus a fresh set of notes. Reuse with changed content returns `409`.
- Earlier app builds can still decode v1 responses. Notes and receipts carry empty review arrays. A previously committed review action can replay its receipt. An uncommitted review action receives `409 stale_review` and the client clears the action from its queue.
- The client checkpoints the outgoing mutation before transmitting it. A timeout, disconnected network, or service/disk failure leaves that mutation frozen for exact replay. Only a matching receipt acknowledges it. Apply the response and advance the checkpoint together. If additional typing was saved, keep it and use the accepted submission as its next base. Polls never replace dirty drafts.
- An approval failure pauses sending and leaves the draft intact. A definite input rejection keeps the editable draft and explains the correction, such as shortening an oversized request. An unknown base, UUID collision, or changed mutation during replay leaves the frozen draft recoverable and requires operator diagnosis. Retrying a failed first exchange does not create a second note.
- Use a finite HTTP timeout, bounded retry backoff, and a five-second idle poll while active. Cancel on inactivity and resume on activation. Report local save, waiting to sync, confirmed sync, as distinct states. A local save error keeps the text in the editor and offers retry.

## Three-way merge

1. Use the retained base, submitted text, and current head. Fast-path equality and edits made by only one device.
2. Diff lossless line tokens. Apply independent groups in base order and apply identical changes once. Different lines inserted at the same spot appear in sync order.
3. For an overlapping group of lines, try merging disjoint grapheme changes in both diff directions. If the results disagree or the edits still overlap, take the incoming text for that group. A removal is an empty replacement. Store the resulting revision and original submission together so the submitted text stays available for recovery.
4. Bound the diff work and incoming request size. If line alignment exceeds the diff budget, try grapheme alignment across the note. If both exceed the budget, use the incoming text and retain the prior revision.
5. On upgrade, reapply queued edits from newest to oldest in one transaction. Rebase the recovered portion against the current note, giving newer overlapping edits priority. Keep the saved records and mark them applied once the transaction succeeds.

## Operations

Keep the synthetic database, credentials, application ID, and origin separate. Bind the service to loopback and publish only `POST /v1/sync` through Caddy. Provide a loopback-only readiness probe with a database check. Record only operational metadata in app and proxy logs. Pause by stopping the service. When restoring a consistent backup, keep the service closed until the operator checks retained device drafts and rotates or revalidates approvals in the restored store. [Quickstart](../quickstart.md)
