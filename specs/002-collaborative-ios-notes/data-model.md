# Data Model: Collaborative iOS Notes

## Service records

| Record | Fields and relationships | Rules |
| --- | --- | --- |
| Installation | `installationID` UUID, `tokenDigest`, `revokedAt` | One approved installation has one active digest at a time. Operator rotation preserves installation ID. |
| Note | `noteID` client-generated UUID, `headRevision` | One shared note in this environment. A new offline note retains its ID when it syncs. |
| Revision | `noteID`, `revision` increasing integer within the note, `body` canonical plain text | Immutable. The head references the latest committed revision. |
| Mutation receipt | `installationID`, `mutationID`, canonical request digest, `noteID`, result revision, `submittedBody` | Unique by installation and mutation UUID. Immutable after commit. A later write from the same installation and note may cite the submitted body as its base. The deployed v1 schema retains its historical review ID column. The response supplies an empty array for earlier builds. |
| Historical review | Original mutation, three input texts and optional resolved revision | On service startup, apply queued text to the current note, favoring newer overlapping edits. Mark the record resolved in the same transaction and keep the original texts for recovery. |

The database holds pilot data only. Retain the immutable revisions and receipts across disconnects for the life of the trial because clients can still reference them. Use a separate state directory and approved backups for each environment. Changing the environment or restoring an older database requires operator reconciliation of drafts before resuming sync. [Sync rules](contracts/sync-behavior.md)

## Device checkpoint

| Field | Role |
| --- | --- |
| Environment and local display name | Identify the build's fixed destination and retain the user's chosen nonblank label locally. |
| Notes by UUID | Each entry retains its last received revision and shared body, current draft, pending base reference, and local edit generation. |
| Frozen exchange mutation | At most one immutable outgoing mutation across the device. Retain the exact request, note ID and the draft generation captured before sending. |

Store the credential separately in device-only Keychain. Serialize changes to the checkpoint. Replace it atomically before reporting a local save or dropping pending work. A failed disk write leaves the last checkpoint intact. Keep the current editor buffer available to retry while the app stays open.

## Transitions

1. **Local draft** — Save text, mark the note dirty, and record its current canonical revision as the base if this is its first local change. A new note starts with an empty base.
2. **Frozen for sync** — Save an immutable mutation with a new UUID, the draft, its base and the local generation. Additional typing updates the draft and generation while the frozen request stays the same.
3. **Acknowledged, same generation** — Apply the newest shared head, then clear the frozen request and dirty draft in the same checkpoint write.
4. **Acknowledged, newer generation** — Keep the newer draft. Its next base is the acknowledged request's submitted body, referenced by mutation UUID. Clear the acknowledged request in the same checkpoint write. A subsequent exchange sends the newer draft.
5. **Catch-up without an acknowledgement** — Update clean notes. Keep every dirty draft, frozen request and pending base. Repeat the frozen request after a retryable failure.
