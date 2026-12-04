# Implementation Plan · Live Note Collaboration

**Branch** `master` · **Feature** `003-live-note-collaboration` · **Date** 2026-12-04

**Input** [Feature specification](spec.md)

## Summary

Show remote carets, names, and selection highlights in the native note editor. Use one authenticated, note-scoped WebSocket while the editor is open. It carries temporary presence and notifications of committed revisions. The existing HTTP sync coordinator fetches and applies those revisions, keeps retrying offline writes, and polls when the live connection is unavailable.

## Technical Context

| Area | Design |
| --- | --- |
| Language | Existing Swift 5 language mode and TypeScript 5.9 on Node 24.15.x. |
| Dependencies | SwiftUI, UIKit `UITextView`, Foundation `URLSessionWebSocketTask`, and Node `ws` for the server upgrade. Use the existing HTTP server, Caddy proxy, and systemd service. |
| Storage | Existing SQLite revisions and receipts, phone checkpoint, and Keychain. Keep live sessions in memory. |
| Testing | Node integration tests, XCTest for scheduling and cursor mapping, native UI review with synthetic peer events, and the two-phone staging trial. |
| Platform | iOS 17+ and kind2 Linux at `notes-staging.f7z.io`. |
| Performance | At least 9 of 10 text bursts and 9 of 10 cursor or selection updates visible within one second on stable Wi-Fi. Use a six-second lease to meet the 15-second abrupt disconnect limit. |
| Constraints | Plain text, foreground, one note per connection. Preserve normal local editing and iOS input behavior throughout sync interruptions. |
| Scope | Two household members on the same note, including two devices enrolled with one shared credential. |

## Constitution Check

| Principle | Before research | After design |
| --- | --- | --- |
| Household control | Pass. Open a note with an approved credential to join. | The backend applies existing approval rules at connection and while connected. Back, backgrounding, and the operator's proxy rollback end live sharing. |
| Privacy by default | Pass. Use the configured display name, note identity, and range for collaborators on the same note. | The socket carries only the fields in the [live contract](contracts/live-api.md). Credentials remain in the authorization header. Presence is held in memory with bounded lifetime. Logs contain only operational categories and timings. |
| Clear app ownership | Pass. Household Notes owns editing, storage, and presence. | Connect to the existing staging service. Use one native editor and the existing sync exchange. |
| Reliable and reversible changes | Pass. Existing revision and receipt transactions remain the write path. | Publish only after commit, latch fetch hints during an exchange, and recover through poll or reconnect. Use the current overlap semantics and make the merged text visible on both devices. Removing the live route restores polling behavior with the same durable state. |
| Verification on real workflows | Pass. Exercise the normal editor path on two phones. | [Quickstart](quickstart.md) covers physical latency, concurrent edits, offline recovery, authorization, and native UI review with synthetic or approved content. |

No constitution exceptions.

## Design and delivery

1. **Server and wire contract.** Add `GET /v1/live` upgrade handling to the Notes HTTP server. Register one note on each authorized connection and assign an ephemeral peer ID. Relay current-revision ranges and clear them on expiry. After a successful new note revision commits through `/v1/sync`, send that note's subscribers a revision hint. Read the head on join. Keep the existing sync response encoding available to installed clients.
2. **Foreground session and sync.** Open the socket from the active editor for a confirmed note. Cancel it on Back, scene inactivity, credential change, or note change. On join and newer head hints, use the same serialized sync coordinator. Coalesce hints by highest revision and latch them across in-flight requests. Keep the ordinary fallback poll and request backoff. Reconnect with bounded backoff and republish the latest eligible range.
3. **Native editor.** Bridge a single `UITextView` from SwiftUI. Draw clipped, noninteractive peer carets and selections from its own layout geometry. Use revision-scoped UTF-16 ranges and conservative projection through pending changes. Preserve local selection, scroll, and marked text during remote delivery. Apply the [editor interaction contract](contracts/editor.md).
4. **Staging.** Deploy the additive backend and Caddy route before installing the updated iOS build. Confirm old clients still sync, then complete the review and two-phone trials. Disable the Caddy live route for rollback and verify ordinary sync through the original path.

## Project Structure

```text
specs/003-live-note-collaboration/
├── spec.md
├── plan.md
├── research.md
├── data-model.md
├── contracts/
│   ├── live-api.md
│   └── editor.md
└── quickstart.md

apps/backend/
├── src/                 # HTTP upgrade, ephemeral sessions, existing sync
├── deploy/              # Existing kind2 Caddy route and systemd service
└── test/
apps/ios/
├── HouseholdNotes/      # Native editor, presence session, sync coordination
├── HouseholdNotesTests/
└── HouseholdNotesUIReviewTests/
```

Keep the implementation in the two existing apps. Update `project.yml` and regenerate the checked-in Xcode project when source membership or targets change. Use the [native UI guide](../../apps/ios/DESIGN.md) for visual and interaction review.
