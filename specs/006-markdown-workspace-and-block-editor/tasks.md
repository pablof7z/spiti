---
description: "Actionable task list for Markdown Filesystem Workspace, Loro Sync, and Drill-In Block Editor"
---

# Tasks: Markdown Filesystem Workspace, Live Sync, and Drill-In Block Editor

**Input**: Design documents from `/specs/006-markdown-workspace-and-block-editor/`

## Milestone 1: Real Markdown Files on Disk + Loro CRDT Sync

### Phase 1: Backend Markdown Workspace & Loro Sync

- [X] T001 Add `loro-crdt` dependency to `apps/backend/package.json` and install dependencies
- [X] T002 Create `apps/backend/src/workspace-path.ts` implementing strict workspace-relative POSIX path validation, traversal rejection, and slug helpers
- [X] T003 Create `apps/backend/src/workspace-store.ts` managing real UTF-8 `.md` files in `--notes-dir`, hidden `<state-dir>/loro/` binary snapshots, atomic disk writes, recursive `fs.watch` + stat reconciliation using `LoroText.update()`, legacy SQLite note export on first run, and Loro version-vector exchange
- [X] T004 Create `apps/backend/src/workspace-live.ts` implementing `/v2/live` WebSocket subscriptions, real-time Loro delta relay (from both clients and external disk edits), peer presence, and `workspace_changed` notifications
- [X] T005 Update `apps/backend/src/http.ts` and `apps/backend/src/main.ts` to expose `POST /v2/workspace/sync`, `/v2/live`, and `--notes-dir` (defaulting to `<state-dir>/notes`) while preserving `/ready` and `/v1/invites`
- [X] T006 Add backend unit and integration tests in `apps/backend/test/workspace-store.test.ts` and `apps/backend/test/workspace-sync.test.ts` verifying external editor disk edits, concurrent Loro CRDT merges, path-traversal safety, legacy migration, and HTTP/WS sync; run `npm run typecheck && npm test`

### Phase 2: iOS Loro Package & Workspace Store

- [X] T007 Add `loro-swift` SwiftPM package to `apps/ios/project.yml` and verify `xcodegen generate --spec apps/ios/project.yml` resolves cleanly
- [X] T008 Create `apps/ios/HouseholdNotes/WorkspacePath.swift` implementing Option A path conventions (`README.md` → containing dir, `<stem>.md` → `<stem>/` child dir), relative link resolution, slugging with collision suffixes, and traversal rejection
- [X] T009 Create `apps/ios/HouseholdNotes/WorkspaceStore.swift` managing local `.md` mirrors, per-file `LoroDoc` instances and binary snapshots, offline edits, pending sync tracking, dynamic unlinked-sibling `DirectoryEntry` computation, and global workspace search
- [X] T010 Create `apps/ios/HouseholdNotes/WorkspaceSyncClient.swift` implementing `/v2/workspace/sync` HTTP sync coordinator and `/v2/live` WebSocket Loro delta + peer presence streaming
- [X] T011 Add unit tests in `apps/ios/HouseholdNotesTests/WorkspacePathTests.swift` and `apps/ios/HouseholdNotesTests/WorkspaceStoreTests.swift` covering Option A paths, link resolution, Loro offline merging, and unlinked appendix calculation

## Milestone 2: Block-Based iOS Editor, Drill-In Sub-Notes & Directory-as-Document UX

### Phase 3: Lossless Block Model & Native `UICollectionView` Editor

- [X] T012 Create `apps/ios/HouseholdNotes/MarkdownBlocks.swift` parsing Markdown bodies into lossless `[MarkdownBlock]` (headings, paragraphs, bullets, checklists, fenced code blocks) with exact UTF-16 ranges, link extraction (`[Label](target.md)` and bare `[file.md]`), link promotion, Return continuation/exit, and atomic Backspace/mention deletion
- [X] T013 Add unit tests in `apps/ios/HouseholdNotesTests/MarkdownBlocksTests.swift` verifying lossless round-trip serialization, link parsing & promotion, and block keyboard edits
- [X] T014 Create `apps/ios/HouseholdNotes/BlockNoteEditor.swift` implementing a UIKit `UICollectionView` (`UICollectionLayoutListConfiguration`) editor supporting inline editing cells, optically aligned checkboxes with 44×44pt hit targets, leading swipe-to-toggle on checklists, trailing swipe-to-open/create sub-note (or edit label on linked items), tap-to-toggle unlinked checklists vs. tap-to-navigate linked rows, unlinked sibling/child files appendix section, `MarkdownKeyboard` integration (grouped formatting + active state + rightmost dismiss icon), and VoiceOver `UIAccessibilityCustomAction`s

### Phase 4: Workspace Navigation, Lazy Sub-Notes & Clean Cutover

- [X] T015 Create `apps/ios/HouseholdNotes/WorkspaceViews.swift` implementing root `/README.md` Directory-as-Document home, native `NavigationStack` push history for linked notes & unlinked files, lazy `PendingSubNote` creation & link promotion (discarding empty drafts without writing files), global workspace search sheet/bar, Properties & Settings wiring, and adaptive iPad support
- [X] T016 Update `apps/ios/HouseholdNotes/HouseholdNotesApp.swift` and `apps/ios/HouseholdNotes/NotePropertiesView.swift` to run on `WorkspaceStore` + `WorkspaceSyncCoordinator` (including debug-simulator review scenarios), and retire superseded monolithic editor/UUID-store files cleanly
- [X] T017 Update `apps/ios/project.yml`, regenerate `apps/ios/HouseholdNotes.xcodeproj`, and update/add UI review tests in `apps/ios/HouseholdNotesUIReviewTests/BlockWorkspaceWorkflowTests.swift` covering `/README.md` + unlinked `3.md`, swipe left lazy sub-note creation & link promotion, checkbox tap/swipe toggling, nested `project1/budget.md`, global search, Settings, and Invites with `performAccessibilityAudit()`

### Phase 5: End-to-End Verification & Real Device Delivery

- [X] T018 Run full backend tests (`npm run typecheck && npm test`), iOS unit tests (`HouseholdNotes`), and iOS UI + accessibility audits (`HouseholdNotesUIReview`) on disposable iPhone 16 Pro (Light/Standard & Dark/AXXXL), inspect actual screenshots, clean up disposable simulator, install & launch Staging build on Pablo's iPhone, and commit cleanly
