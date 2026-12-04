---
description: Dependency-ordered implementation tasks for the collaborative iOS notes pilot

This checklist records the original pilot implementation. The current [specification](spec.md) and [sync contract](contracts/sync-behavior.md) define automatic merging in place of manual review.
---

# Tasks: Collaborative iOS Notes

**Input** — [Specification](spec.md), [plan](plan.md), [research](research.md), [data model](data-model.md), [sync API](contracts/sync-api.yaml), [sync rules](contracts/sync-behavior.md), and [quickstart](quickstart.md).

**Format** — `[ID] [P?] [Story?] Description`. Paths are relative to the repository root. Tasks marked `[P]` can run alongside other ready tasks with separate file ownership.

## Phase 1: Setup

- [X] T001 [P] Scaffold the Node 24.15+ TypeScript backend with `diff@9.0.0`, a locked dependency set, and typecheck, test, service, and operator commands in `apps/backend/package.json`, `apps/backend/package-lock.json`, and `apps/backend/tsconfig.json`.
- [X] T002 [P] Create the SwiftUI app and XCTest targets for iOS 17+, the shared `HouseholdNotes` scheme, and an isolated Staging configuration for the fixed `https://notes-staging.f7z.io` origin and bundle ID in `apps/ios/HouseholdNotes.xcodeproj/project.pbxproj`, `apps/ios/HouseholdNotes.xcodeproj/xcshareddata/xcschemes/HouseholdNotes.xcscheme`, and `apps/ios/HouseholdNotes/HouseholdNotesApp.swift`.

## Phase 2: Foundation

- [X] T003 [P] Set up the environment-specific SQLite store, foreign keys, full synchronous durability, uniqueness and transaction boundaries in `apps/backend/src/db.ts`. Schema fields and invariants follow [Installation.installationID, Installation.tokenDigest, Installation.revokedAt, Note.noteID, Note.headRevision, Revision.noteID, Revision.revision, Revision.body, Mutation receipt.installationID, Mutation receipt.mutationID, Mutation receipt.canonical request digest, Mutation receipt.noteID, Mutation receipt.result revision, Mutation receipt.submittedBody, Mutation receipt.resulting review IDs, Review.reviewID, Review.noteID, Review.originating mutation, Review.base text, Review.current-head text before the merge, Review.submitted text, Review.status, and Review.optional resolved revision in data-model.md](data-model.md#service-records).
- [X] T004 [P] Define request, response, and error types for `/v1/sync` in `apps/backend/src/sync-contract.ts` and `apps/ios/HouseholdNotes/SyncContract.swift`, using [the wire schema](contracts/sync-api.yaml) for validation and byte limits.
- [X] T005 Establish approval lookup and stable-identity credential issue, rotation, and revocation in `apps/backend/src/installations.ts`, after T003. Apply [Installation.installationID, Installation.tokenDigest, and Installation.revokedAt in data-model.md](data-model.md#service-records). Keep token values out of persisted diagnostics.

## Phase 3: User Story 1 — Write a note offline (P1)

**Goal** — Create, open, and edit local or previously downloaded notes without connectivity.

**Independent test** — Disconnect a device, edit a downloaded note, create a second note, and reopen offline. Both texts are intact. An injected save failure keeps the editor buffer available to retry.

- [X] T006 [P] [US1] Write offline creation, durable reopen, and save failure tests with temporary checkpoints in `apps/ios/HouseholdNotesTests/OfflineNotesTests.swift`. Run against the initial scaffold before T007–T008.
- [X] T007 [US1] Implement atomic checkpoint reads and writes, local note IDs, draft edits, and dirty state in `apps/ios/HouseholdNotes/NoteStore.swift`. Use [Note.noteID in data-model.md](data-model.md#service-records) and [Device checkpoint.Environment and local display name, Device checkpoint.Notes by UUID, and Device checkpoint.Frozen exchange mutation in data-model.md](data-model.md#device-checkpoint). Preserve the previous checkpoint and keep the open editor buffer on a save failure.
- [X] T008 [US1] Add the notes list, plain-text editor, local save and retry feedback, and pending state in `apps/ios/HouseholdNotes/NotesView.swift`. Connect the store in `apps/ios/HouseholdNotes/HouseholdNotesApp.swift` and run the offline suite from T006.

## Phase 4: User Story 2 — Catch up after independent offline edits (P1)

**Goal** — Bring approved devices to the same shared note after independent edits, retries, or a service restart. Keep typing available during sync.

**Independent test** — Two approved installations edit separate lines offline and reconnect in sequence. Both changes appear once. Repeat with a lost response after commit and with an edit made during the exchange.

- [X] T009 [P] [US2] Write `POST /v1/sync` tests for poll and write through HTTP, offline UUID creation, immutable receipt replay after a lost response, changed-payload rejection, foreign submission base rejection, failed commit, and restart on the same database in `apps/backend/test/sync.test.ts`. Use an isolated test store and the [sync contract](contracts/sync-api.yaml).
- [X] T010 [P] [US2] Write merge fixtures for disjoint and adjacent edits, Unicode graphemes, whitespace, identical edits, insertion anchors, and ambiguous repeated text in `apps/backend/test/merge.test.ts`. Use the [merge rules](contracts/sync-behavior.md#three-way-merge).
- [X] T011 [P] [US2] Write injected-transport tests for foreground catch-up, receipt matching, no replacement of dirty drafts, lost responses, edits during an exchange, and checkpoint failure before applying an acknowledgement in `apps/ios/HouseholdNotesTests/SyncTests.swift`.
- [X] T012 [US2] Implement lossless grapheme diff spans, half-open overlap rules, and the forward/reverse ambiguity check in `apps/backend/src/merge.ts`, with a bounded merge budget. Pass the fixtures from T010.
- [X] T013 [US2] Implement creation, canonical revision and predecessor-submission base lookup, merged writes, durable open reviews, and immutable receipts in `apps/backend/src/sync.ts`. Commit the head, review, and receipt together after T012. Follow [Note.noteID, Note.headRevision, Revision.revision, Revision.body, Mutation receipt.installationID, Mutation receipt.mutationID, Mutation receipt.canonical request digest, Mutation receipt.noteID, Mutation receipt.result revision, Mutation receipt.submittedBody, and Mutation receipt.resulting review IDs in data-model.md](data-model.md#service-records).
- [X] T014 [US2] Wire the authenticated poll/write route, no-store responses, bounded request handling, loopback readiness check, and metadata-only diagnostics in `apps/backend/src/http.ts` and `apps/backend/src/main.ts` after T013. Validate approval before note and receipt lookup and pass the server cases from T009.
- [X] T015 [US2] Add frozen-request creation, exact replay, and atomic response application to `apps/ios/HouseholdNotes/NoteStore.swift`. Preserve the newer draft generation and use the accepted submission as its next base. Apply [Device checkpoint.last received revision, Device checkpoint.shared body, Device checkpoint.current draft, Device checkpoint.pending base reference, Device checkpoint.local edit generation, Device checkpoint.open reviews, and Device checkpoint.Frozen exchange mutation in data-model.md](data-model.md#device-checkpoint) and its [acknowledgement transitions](data-model.md#transitions).
- [X] T016 [US2] Implement same-origin URLSession requests and the active-only loop with activation, saved edits, polling and bounded backoff in `apps/ios/HouseholdNotes/SyncClient.swift`, `apps/ios/HouseholdNotes/SyncCoordinator.swift`, and `apps/ios/HouseholdNotes/HouseholdNotesApp.swift`. Connect pending and confirmed status in `apps/ios/HouseholdNotes/NotesView.swift`, pass T011, and exercise sequential reconnect against T014.

## Phase 5: User Story 3 — Recover overlapping edits (P1)

**Goal** — Present both contributions, retain them across reopen and restart, and let users mark a review resolved after salvaging the text.

**Independent test** — On a fixture note, make incompatible replacements and then a removal versus rewrite. Reconnect and verify that both installations can reopen and reuse either version. A stale resolution leaves the review open.

- [X] T017 [P] [US3] Write HTTP tests for competing replacements, deletion versus rewrite, open reviews after DB restart, exact replay of resolution, and stale resolution rejection in `apps/backend/test/review.test.ts`.
- [X] T018 [P] [US3] Write XCTest cases for persisted reviews, access to both draft texts, explicit resolution on a clean note, and retry after a stale resolution in `apps/ios/HouseholdNotesTests/ReviewTests.swift`.
- [X] T019 [US3] Complete the `resolveReview` transaction and enforce the expected revision and open status in `apps/backend/src/sync.ts` and `apps/backend/src/http.ts`. Verify overlap persistence from T013 with T017. Use [Review.reviewID, Review.noteID, Review.originating mutation, Review.base text, Review.current-head text before the merge, Review.submitted text, Review.status, and Review.optional resolved revision in data-model.md](data-model.md#service-records).
- [X] T020 [US3] Add a review indicator and sheet showing both copyable drafts and a synced-note resolution action in `apps/ios/HouseholdNotes/ReviewView.swift` and `apps/ios/HouseholdNotes/NotesView.swift`. Wire the resolution exchange, persistence, refresh after a stale result, and edits during resolution in `apps/ios/HouseholdNotes/NoteStore.swift` and `apps/ios/HouseholdNotes/SyncCoordinator.swift`. Use [Device checkpoint.Notes by UUID and Device checkpoint.Frozen exchange mutation in data-model.md](data-model.md#device-checkpoint) and pass T018.

## Phase 6: User Story 4 — Set a name on an approved device (P2)

**Goal** — Persist a display name per installation and let the operator permit or revoke shared access independently.

**Independent test** — Enroll two installations and give them different names. Reopen both. Try reads and writes from a third installation with the same name as an approved one, then verify a revoked token is denied even on a receipt replay.

- [X] T021 [P] [US4] Write operator and endpoint tests for distinct tokens, rotation preserving installation identity, revocation before read, write, and replay, and redacted failures in `apps/backend/test/approval.test.ts`.
- [X] T022 [P] [US4] Write XCTest cases for display-name isolation and reopen, separate credential storage, and approval failure preserving local drafts in `apps/ios/HouseholdNotesTests/SettingsTests.swift`.
- [X] T023 [US4] Expose the local approve, rotate, and revoke commands using T005 in `apps/backend/src/operator.ts`. Limit clear token output to private operator handoff. Pass T021.
- [X] T024 [US4] Add editable display names and secure one-time credential entry in `apps/ios/HouseholdNotes/SettingsView.swift` and `apps/ios/HouseholdNotes/InstallationCredential.swift`. Integrate settings and approval feedback in `apps/ios/HouseholdNotes/HouseholdNotesApp.swift` and `apps/ios/HouseholdNotes/SyncCoordinator.swift`. Follow [Device checkpoint.local display name in data-model.md](data-model.md#device-checkpoint), keep the token in device-only Keychain, and pass T022.

## Final Phase: Integration and Staging

- [X] T025 [P] Prepare the dedicated systemd unit and Caddy route exposing only the staging sync endpoint, with isolated state, loopback binding and redacted logging in `apps/backend/deploy/household-notes-staging.service` and `apps/backend/deploy/notes-staging.f7z.io.caddy`.
- [X] T026 [P] Execute the local validation in `specs/002-collaborative-ios-notes/quickstart.md` against `apps/backend/package.json` and `apps/ios/HouseholdNotes.xcodeproj`. Confirm all four stories pass, including interrupted requests and server restart. Record the simulator OS and validate iOS 17 before claiming that minimum as verified.
- [ ] T027 Recheck kind2 disk space, port `18761`, and the published DNS record. Install the pinned app-local runtime and deploy `apps/backend` with `apps/backend/deploy/household-notes-staging.service` and `apps/backend/deploy/notes-staging.f7z.io.caddy` after T025–T026. Verify loopback readiness, trusted HTTPS on Wi-Fi and cellular, and the public unauthorized response using `specs/002-collaborative-ios-notes/quickstart.md`.
- [ ] T028 Sign and install the Staging build from `apps/ios/HouseholdNotes.xcodeproj` on two approved iOS devices, run the staging trial, and record OS versions, both reconnect timings, conflict recovery, denied access, and log review in `specs/002-collaborative-ios-notes/quickstart.md`.
- [X] T029 Validate the staged pause, SQLite backup and isolated restore, and review of approvals before service reopening. Record results in `specs/002-collaborative-ios-notes/quickstart.md` alongside the acceptance evidence.

## Dependencies & Execution Order

| Phase | Predecessors and handoff |
| --- | --- |
| Setup | T001 and T002 start independently. |
| Foundation | T003 and T004 start after setup. T005 uses T003. |
| US1 | Foundation → T006 → T007 → T008. Local editing is independently usable at this checkpoint. |
| US2 | Foundation → T009, T010, T011. Backend order is T010 → T012 → T013 → T014. iOS order is T008 and T011 → T015 → T016. Real two-device verification uses T014 and T016. |
| US3 | Foundation → T017, T018. Resolution follows T014 and T017 on the backend, and T016 and T018 on iOS. Use an approved fixture to exercise the review flow without running the earlier story tests. |
| US4 | Foundation → T021, T022. The operator CLI uses T005. Connected approval checks use T014. Settings integration follows T020 to keep edits to the app and sync coordinator sequential. |
| Staging | T025 may run alongside local validation T026 after the stories. T027 → T028 → T029. The existing DNS record is checked in preflight. |

### Parallel execution examples

| Story | Independent work |
| --- | --- |
| US1 | T006 can run alongside US2's backend fixtures T009–T010. Implement the US1 checkpoint and editor in order. |
| US2 | T009, T010, and T011 use separate files. The backend merge path and iOS checkpoint path can proceed after their respective test and foundation prerequisites. |
| US3 | T017 and T018 can run together. Service resolution and iOS review work can proceed in parallel once each side's sync integration is ready. |
| US4 | T021 and T022 can run together. The local operator CLI is independent of the settings UI. |

## Implementation Strategy

### MVP First

Ship the first internal increment through US1 and prove the app can save and reopen notes offline. The collaborative staging pilot requires all four stories, including per-device approval before the remote trial.

### Incremental Delivery

Add foreground sync and restart coverage through US2, then conflict review through US3 and approval and display-name controls through US4. Deploy the isolated kind2 service and test the signed app through the quickstart. Use the staging results to assess readiness for household use.
