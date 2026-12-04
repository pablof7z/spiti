---
description: Dependency-ordered implementation tasks for live collaboration in Household Notes
---

# Tasks · Live Note Collaboration

**Input** [Specification](spec.md), [plan](plan.md), [research](research.md), [data model](data-model.md), [live API contract](contracts/live-api.md), [editor contract](contracts/editor.md), and [verification guide](quickstart.md).

**Format** Each task names a repository-relative path. `[P]` identifies independent work after its listed prerequisites. Story labels identify the behavior each task delivers.

## Phase 1 · Setup

- [X] T001 Run the existing Notes backend, iOS unit, and native UI review checks from `specs/003-live-note-collaboration/quickstart.md` to establish the baseline.
- [X] T002 Add the planned `ws` server library and TypeScript types to `apps/backend/package.json` and update `apps/backend/package-lock.json`. Use the existing service and Node runtime.

## Phase 2 · Shared foundations

- [X] T003 [P] Define and validate the client and server WebSocket messages, bounded frames, and join fields in `apps/backend/src/live-contract.ts`. Use the [live API contract](contracts/live-api.md) and [data-model.md for `Live session.note ID`, `Live session.display name`, `Live session.editing state`, and `Live session.optional range`](data-model.md#in-memory-state).
- [X] T004 [P] Add the matching Codable wire values and nullable range to `apps/ios/HouseholdNotes/LiveNoteProtocol.swift`, using the [live API contract](contracts/live-api.md) and [data-model.md for `Cursor range.revision`, `Cursor range.start`, and `Cursor range.end`](data-model.md#in-memory-state).

## Phase 3 · US1 · See a collaborator edit the same note (P1, MVP)

**Goal** See a named collaborator's edits, caret, and selection while typing in the same note.

**Independent test** On a stable connection, two devices sharing one invite credential open the same note with distinct display names. Move each caret, select text, then type in separate places and in overlapping text. Both devices show the merged text and keep their own editing positions. The name tag fades while the caret stays visible. See SC-001 and SC-002 in [spec.md](spec.md#success-criteria).

### Tests

- [X] T005 [P] [US1] Write WebSocket contract tests for approved join, note isolation, two peers sharing a credential, current and stale ranges, malformed frames, newly committed revision hints, and receipt replay in `apps/backend/test/live.test.ts`. Check the existing sync response shape.
- [X] T006 [P] [US1] Test UTF-16 projection, composed-character boundaries, local pending insertions, ambiguous or replaced text, and a range arriving ahead of text in `apps/ios/HouseholdNotesTests/LiveCursorTests.swift`.
- [X] T007 [P] [US1] Test that a newer revision hint survives an in-flight exchange, duplicate hints coalesce, and a response deferred during marked text applies after the local composition is saved against its original base in `apps/ios/HouseholdNotesTests/SyncTests.swift`.
- [X] T008 [P] [US1] Add a synthetic peer UI review scenario in `apps/ios/HouseholdNotesUIReviewTests/NotesWorkflowTests.swift` for named caret, wrapped selection, offscreen collaborator, and unchanged local typing and scroll during peer movement.

### Implementation

- [X] T009 [P] [US1] Implement approved upgrades, one-note join, independent peer identities, current-head range checks, and note-scoped broadcast in `apps/backend/src/live.ts`. Follow [data-model.md for `Live session.peer ID`, `Live session.authorized credential reference`, `Live session.note ID`, `Live session.editing state`, `Live session.optional range`, `Cursor range.revision`, `Cursor range.start`, and `Cursor range.end`](data-model.md#in-memory-state).
- [X] T010 [P] [US1] Implement conservative projection in `apps/ios/HouseholdNotes/LiveCursor.swift` using [data-model.md for `Cursor range.revision`, `Cursor range.start`, `Cursor range.end`, and `Remote peer.latest range`](data-model.md#position-rules). Publish and display against the correct snapshot, and withhold positions that cannot be located.
- [X] T011 [P] [US1] Extend the existing sync loop in `apps/ios/HouseholdNotes/SyncCoordinator.swift` with coalesced hints and a composition-aware application boundary. Preserve the frozen mutation and normal retry behavior. Follow [data-model.md for `Required revision.highest revision hinted for the active note`](data-model.md#in-memory-state) and the [marked text rule](data-model.md#position-rules).
- [X] T012 [P] [US1] Implement the authorized foreground WebSocket client in `apps/ios/HouseholdNotes/LiveNoteSession.swift`, using the normal staging origin and credential. Send the latest eligible range and route joined and changed hints to a sync callback. Apply [data-model.md for `Remote peer.peer ID`, `Remote peer.display name`, `Remote peer.editing state`, and `Remote peer.latest range`](data-model.md#in-memory-state).
- [X] T013 [US1] Attach the live server and publish a hint only after a new revision commits in `apps/backend/src/http.ts` and `apps/backend/src/sync.ts`. Keep receipt replay and the older client's response encoding compatible.
- [X] T014 [US1] Bridge one native text view in `apps/ios/HouseholdNotes/CollaborativeNoteEditor.swift`. Implement clipped caret and selection drawing, a fading name tag, selection and viewport preservation, and marked-text reporting under the [editor contract](contracts/editor.md). Use [data-model.md for `Remote peer.color for this editor session` and `Remote peer.latest range`](data-model.md#in-memory-state).
- [X] T015 [US1] Connect the editor, initials indicator, sync callbacks, and review-only synthetic input in `apps/ios/HouseholdNotes/NotesView.swift` and `apps/ios/HouseholdNotes/HouseholdNotesApp.swift`. Connect only for a confirmed shared note and stop the subscription when its editor closes. Update source membership via `apps/ios/project.yml` and regenerate `apps/ios/HouseholdNotes.xcodeproj/project.pbxproj`.

## Phase 4 · US2 · Keep writing through a disconnect (P1)

**Goal** Keep local writing available while peers come and go, and resume collaboration after reconnect.

**Independent test** With the first story working, leave a note, background one phone, and test airplane mode while editing. Verify the other phone stops showing the marker within 15 seconds of abrupt disconnect. Relaunch the disconnected phone and check its saved edits, then reconnect and see both devices catch up. Open different notes and repeat with the live route disabled. See SC-003 in [spec.md](spec.md#success-criteria).

### Tests

- [X] T016 [P] [US2] Test denied upgrades, live credential revocation and rotation, lease expiry, departure, restart with connected sockets, and privacy of operational logs in `apps/backend/test/live-recovery.test.ts`.
- [X] T017 [P] [US2] Test peer expiry, callbacks from an old note or socket, reconnect and republish, and offline draft and polling recovery in `apps/ios/HouseholdNotesTests/LiveSessionTests.swift` and `apps/ios/HouseholdNotesTests/OfflineNotesTests.swift`.

### Implementation

- [X] T018 [P] [US2] Revalidate active authorization, enforce renewal and expiry, notify departures, and close upgraded sockets before SQLite teardown in `apps/backend/src/live.ts` and `apps/backend/src/main.ts`. Keep operational logs free of live and note data. Follow [data-model.md for `Live session.last accepted update` and `Live session.authorized credential reference`](data-model.md#in-memory-state).
- [X] T019 [P] [US2] Add renewal, local expiry, cancellation, and reconnect with bounded backoff in `apps/ios/HouseholdNotes/LiveNoteSession.swift`. Ignore obsolete callbacks and republish after catch-up. Clear on Back, a note switch, scene inactivity, or credential change via `apps/ios/HouseholdNotes/NotesView.swift` and `apps/ios/HouseholdNotes/HouseholdNotesApp.swift`. Preserve the existing poll when the socket is unavailable. Follow [data-model.md for `Remote peer.receipt time`](data-model.md#in-memory-state).

## Phase 5 · Review and staging

- [X] T020 [P] Add the live WebSocket route to `apps/backend/deploy/notes-staging.f7z.io.caddy` alongside the existing routes. Validate the Caddy configuration before reloading.
- [ ] T021 [P] Run all local suites and the native UI review in `specs/003-live-note-collaboration/quickstart.md`. Inspect the synthetic screenshots and exercise keyboard, selection, IME input, VoiceOver names, Reduce Motion, color appearances, and large Dynamic Type using `apps/ios/DESIGN.md`.
- [ ] T022 Roll out the backend and Caddy route on kind2 before installing the updated iOS build. Verify loopback readiness, denial on the public live route, and sync from an existing client using `specs/003-live-note-collaboration/quickstart.md` and `apps/backend/deploy/household-notes-staging.service`.
- [ ] T023 Install the same signed Staging build on both phones and run the complete two-phone trial in `specs/003-live-note-collaboration/quickstart.md`. Record the latency samples, convergence, expiry and recovery results, and access checks. Exercise live-route rollback and verify polling before restoring the route.

## Dependencies and execution order

- **Setup → Foundation** — T001 and T002 precede T003–T004. The shared contract gives backend and iOS work a common boundary.
- **Foundation → US1** — Write T005–T008 before implementing and confirm the missing behavior is detected. T009 and T013 form the working server slice. T010–T012 feed T014 and T015. Validate US1 after both slices are connected.
- **US1 → US2** — US2 extends the connected path with expiry and recovery. Write T016–T017 first. T018 and T019 own separate server and iOS lifecycles and can run together.
- **Both stories → Staging** — Prepare T020 and run T021 in parallel. T022 follows those checks. T023 uses the deployed backend and records release evidence.

### Parallel examples

- **US1** — Write T005, T006, T007, and T008 in parallel. After the test contracts are set, T009, T010, T011, and T012 can proceed on separate files.
- **US2** — Write T016 and T017 in parallel, then implement the independent lifecycles in T018 and T019.

## Implementation strategy

Deliver US1 as the local MVP. Prove that two devices can see text and selection updates in the same note while they keep their own editing positions. Add US2 as the next increment and prove recovery with the socket interrupted or absent. Roll out to kind2 and both phones after the local checks for both stories pass.
