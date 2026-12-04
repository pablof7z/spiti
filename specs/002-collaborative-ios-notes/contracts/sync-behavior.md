# Sync and Editor Contract

The staging app has one compiled HTTPS origin. It sends its Keychain credential in the Authorization header and rejects redirects. The shared service authenticates before reading or writing notes and before returning a stored receipt. It never uses the display name for access. Token issuance, rotation, and revocation are local operator commands on the service host. [OpenAPI](sync-api.yaml)

## Exchange

- The active client sends `POST /v1/sync` with an optional single mutation. With no mutation this is a poll. A successful response contains all current authorized notes with their open reviews, and a receipt if the client sent a mutation. Response bodies are private and non-cacheable.
- A write uses an empty base for an offline creation, a committed revision for a normal edit, or a previous accepted submission when the editor changed during an exchange. A submission reference must belong to the same installation and note and point to a write receipt. Base text always comes from stored service state.
- For a new mutation, the service validates the authenticated request, loads the current head inside the write transaction, then commits the revision, review changes and receipt together. A retried UUID with the same semantic request returns the original receipt plus a fresh set of notes. Reuse with changed content returns `409`.
- A resolution references a single open review and the current expected note revision. It advances the revision without changing the note text. If either precondition fails, it returns `409 stale_review`. The client refreshes and leaves the user to confirm again. Text typed during a resolution request keeps its original write base.
- The client checkpoints the outgoing mutation before transmitting it. A timeout, disconnected network, or service/disk failure leaves that mutation frozen for exact replay. Only a matching receipt acknowledges it. Apply the response and advance the checkpoint together. If additional typing was saved, keep it and use the accepted submission as its next base. Polls never replace dirty drafts.
- An approval failure pauses sending and leaves the draft intact. A definite input rejection keeps the editable draft and explains the correction, such as shortening an oversized request. An unknown base, UUID collision, or changed mutation during replay leaves the frozen draft recoverable and requires operator diagnosis. Retrying a failed first exchange does not create a second note.
- Use a finite HTTP timeout, bounded retry backoff, and a five-second idle poll while active. Cancel on inactivity and resume on activation. Report local save, waiting to sync, confirmed sync, and review as distinct states. A local save error keeps the text in the editor and offers retry.

## Three-way merge

1. Use the retained base, submitted text, and current head. Fast-path equality or a change from one side only. Tokenize by grapheme without losing whitespace or normalizing the input.
2. Derive and coalesce the two sets of changes into half-open ranges in base coordinates. Identical edits apply once. Nonempty ranges overlap only when their interiors intersect. Different insertions at the same anchor overlap, as does an insertion strictly inside another edit's range. An insertion at a range boundary composes at that boundary, before a replacement beginning there or after one ending there.
3. Group connected cross-branch overlaps. Apply independent edits in base order. For an incompatible group, keep the current shared contribution in the merged note and create one review for the mutation with the three full input texts. A removal is an empty replacement. Show each competing version for copying or reuse without embedding markers in the note.
4. Compare a reverse-token diff with the forward diff for concurrent text changes. When the two alignments suggest different merged text or a different conflict result, retain the current head and surface the complete competing drafts for review. Deterministic span alignment cannot recover exact editor intent from repeated text. The regression fixtures must include adjacent edits, repeats, and graphemes.
5. Bound merge processing and the incoming body for this pilot. If a valid request cannot be processed within the merge budget, return a failure and keep the client draft pending. Any fallback that saves a review must follow the same transaction and acknowledgement rules.

## Operations

Keep the staging database, credentials, application ID, and origin separate. Bind the service to loopback and publish only `POST /v1/sync` through Caddy. Provide a loopback-only readiness probe with a database check. Record only operational metadata in app and proxy logs. Pause by stopping the service. When restoring a consistent backup, keep the service closed until the operator checks retained device drafts and rotates or revalidates approvals in the restored store. [Quickstart](../quickstart.md)
