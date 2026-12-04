# Data Model: Collaborative iOS Notes

## Service records

| Record | Fields and relationships | Rules |
| --- | --- | --- |
| Installation | `installationID` UUID, `tokenDigest`, `revokedAt` | One approved installation has one active digest at a time. Operator rotation preserves installation ID. |
| Note | `noteID` client-generated UUID, `headRevision` | One shared note in this environment. A new offline note retains its ID when it syncs. |
| Revision | `noteID`, `revision` increasing integer within the note, `body` canonical plain text | Immutable. The head references the latest committed revision. Review-only changes also advance the revision so the app can process them consistently. |
| Mutation receipt | `installationID`, `mutationID`, canonical request digest, `noteID`, result revision, `submittedBody`, resulting review IDs | Unique by installation and mutation UUID. Immutable after commit. A later write from the same installation and note may cite the submitted body as its base. Review-only receipts need no submitted body. |
| Review | `reviewID` UUID, `noteID`, originating mutation, base text, current-head text before the merge, submitted text, status, optional resolved revision | Created with the merge revision. The three stored versions are immutable. Explicit review resolution changes the status to resolved. Normal text edits leave review records in place. |

The database holds pilot data only. Retain the immutable revisions and receipts across disconnects for the life of the trial because clients can still reference them. Use a separate state directory and approved backups for each environment. Changing the environment or restoring an older database requires operator reconciliation of drafts before resuming sync. [Sync rules](contracts/sync-behavior.md)

## Device checkpoint

| Field | Role |
| --- | --- |
| Environment and local display name | Identify the build's fixed destination and retain the user's chosen nonblank label locally. |
| Notes by UUID | Each entry retains its last received revision and shared body, current draft, pending base reference, local edit generation, and open reviews. |
| Frozen exchange mutation | At most one immutable outgoing mutation across the device. Retain the exact request, note ID and the draft generation captured before sending. |

Store the credential separately in device-only Keychain. Serialize changes to the checkpoint. Replace it atomically before reporting a local save or dropping pending work. A failed disk write leaves the last checkpoint intact. Keep the current editor buffer available to retry while the app stays open.

## Transitions

1. **Local draft** — Save text, mark the note dirty, and record its current canonical revision as the base if this is its first local change. A new note starts with an empty base.
2. **Frozen for sync** — Save an immutable mutation with a new UUID, the draft, its base and the local generation. Additional typing updates the draft and generation while the frozen request stays the same.
3. **Acknowledged, same generation** — Apply the newest shared head and reviews, then clear the frozen request and dirty draft in the same checkpoint write.
4. **Acknowledged, newer generation** — Keep the newer draft. Its next base is the acknowledged request's submitted body, referenced by mutation UUID. Clear the acknowledged request in the same checkpoint write. A subsequent exchange sends the newer draft.
5. **Catch-up without an acknowledgement** — Update clean notes and cached review state. Keep every dirty draft, frozen request and pending base. Repeat the frozen request after a retryable failure.
6. **Review open → resolved** — From a clean note, users can inspect or copy both versions, edit the shared note normally if needed, and explicitly mark a review resolved once synced. The service accepts the action only against the current head of that note. On a stale head, refresh before permitting another resolution attempt.
