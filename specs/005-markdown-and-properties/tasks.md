# Tasks · Markdown Editing and Note Properties

All paths are relative to the repository root. [Plan](plan.md) · [Validation](quickstart.md)

## Setup

- [x] T001 Confirm platform, tooling, and isolated checkout from `apps/backend/package.json` and `apps/ios/project.yml`.

## Foundation

- [x] T002 [P] Implement lossless document parsing and property editing in `apps/ios/HouseholdNotes/NoteDocument.swift`. Enforce `Note.document`, `Property.key`, and `Property.value` in [data-model.md](data-model.md). FR-002, FR-004, FR-005.
- [x] T003 [P] Implement the corresponding property-aware document merge in `apps/backend/src/note-document.ts` and connect it in `apps/backend/src/sync.ts`. Preserve `Note.document`, `Property.key`, `Property.value`, and `Receipt.submittedBody` in [data-model.md](data-model.md). FR-005, FR-010.
- [x] T004 [P] Define roster decoding and person references in `apps/ios/HouseholdNotes/HouseholdRoster.swift` for `HouseholdMember.id`, `HouseholdMember.name`, `HouseholdMember.detail`, `HouseholdMember.active`, `Roster.currentMemberID`, and `Mention.reference` in [data-model.md](data-model.md). FR-006–FR-009.

## User Story 1 · Format a note

- [x] T005 [P] Add formatting, checklist display, toggle and undo, and the focus-scoped accessory in `apps/ios/HouseholdNotes/CollaborativeNoteEditor.swift` and `apps/ios/HouseholdNotes/NoteMarkdown.swift`. FR-001, FR-002, FR-012.
- [x] T006 Connect the existing editor and summaries to the document body in `apps/ios/HouseholdNotes/NotesView.swift` and retain local drafts in `apps/ios/HouseholdNotes/NoteStore.swift`. FR-002, FR-005, FR-010.

## User Story 2 · Edit Properties

- [x] T007 [P] Verify simple, Unicode, duplicate, malformed, opaque, and CRLF rows in `apps/ios/HouseholdNotesTests/NoteDocumentTests.swift`. FR-004, FR-005.
- [x] T008 Add the top-right action and form in `apps/ios/HouseholdNotes/NotesView.swift` and `apps/ios/HouseholdNotes/NotePropertiesView.swift`. Write through the store’s current note to preserve any newer text. FR-003, FR-004, FR-005, FR-012.

## User Story 3 · Mention and assign

- [x] T009 [P] Add stable roster records, linked provisioning and an authorized roster exchange in `apps/backend/src/db.ts`, `apps/backend/src/household-members.ts`, `apps/backend/src/operator.ts`, `apps/backend/src/sync-contract.ts`, and `apps/backend/src/sync.ts`. Implement `Installation.memberID`, `HouseholdMember.id`, `HouseholdMember.name`, `HouseholdMember.detail`, `HouseholdMember.active`, and `Roster.currentMemberID` in [data-model.md](data-model.md). FR-006–FR-011.
- [x] T010 Implement fresh unlinked invites in `apps/backend/src/http.ts`, `apps/backend/deploy/notes-staging.f7z.io.caddy`, `apps/ios/HouseholdNotes/SyncClient.swift`, `apps/ios/HouseholdNotes/SettingsView.swift`, and `apps/ios/HouseholdNotes/InviteViews.swift`. Verify authorized and denied cases in `apps/backend/test/approval.test.ts`. FR-008, FR-011.
- [x] T011 Persist the roster and fill creator on creation in `apps/ios/HouseholdNotes/SyncContract.swift` and `apps/ios/HouseholdNotes/NoteStore.swift`. Wire people selection in `apps/ios/HouseholdNotes/NotePropertiesView.swift` and `apps/ios/HouseholdNotes/CollaborativeNoteEditor.swift`. FR-006–FR-009.

## User Story 4 · Reconnect

- [x] T012 [P] Verify both conflict orders, first-time assignments, independent edits, replay, and originals retained in `apps/backend/test/overlap.test.ts` or `apps/backend/test/note-properties.test.ts`. FR-010, SC-004.
- [x] T013 Translate live body UTF-16 ranges at the document boundary in `apps/ios/HouseholdNotes/NotesView.swift` and `apps/ios/HouseholdNotes/NoteDocument.swift`. Verify Unicode and metadata-only revisions in `apps/ios/HouseholdNotesTests/LiveCursorTests.swift`. FR-010, FR-012.
- [x] T014 Verify roster cache migration, offline create/edit/reopen and retry in `apps/ios/HouseholdNotesTests/OfflineNotesTests.swift` and `apps/ios/HouseholdNotesTests/SyncTests.swift`. FR-006, FR-009, FR-010, SC-002, SC-003.

## Integration and Verification

- [x] T015 Regenerate `apps/ios/HouseholdNotes.xcodeproj/project.pbxproj` and pass backend typecheck/tests and the `HouseholdNotes` test scheme.
- [ ] T016 Exercise the normal entry points with synthetic data, inspect screenshots, and record actual coverage in `specs/005-markdown-and-properties/quickstart.md`. Cover SC-001–SC-005 using `apps/ios/HouseholdNotesUIReviewTests/MarkdownWorkflowTests.swift` and the isolated service or a controlled staging rollout where available.

## Dependency Order

Setup first. Document parsing, backend merge, and iOS roster types can proceed in parallel. Then the native editor, Properties form, and backend roster can be implemented on their respective files. Integrate body projection, member choices, and invite updates after their foundations. Serialize the backend sync changes in T003 and T009. Independent validation uses the four stories in [spec.md](spec.md). The first demo slice is editing and checking a list on one phone. Full acceptance adds properties, identities, and the two-device cases.
