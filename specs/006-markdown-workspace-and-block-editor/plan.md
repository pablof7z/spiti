# Implementation Plan: Markdown Filesystem Workspace, Live Sync, and Drill-In Block Editor

**Branch**: `master` | **Date**: 2026-12-06 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `/specs/006-markdown-workspace-and-block-editor/spec.md`

## Summary

Replace database-stored note bodies and the single-`UITextView` editor with a unified, file-backed Markdown workspace synced via **Loro CRDT** (`loro-crdt` on Node backend, `loro-swift` on iOS) and a native UIKit **block-based editor** (`UICollectionView` with `UICollectionLayoutListConfiguration`) where any folder opens as `README.md` followed by unlinked sibling files, and every bullet or checklist item supports native swipe/tap drill-in with lazy file creation and standard relative Markdown link promotion (`project1.md` + `project1/child.md` without moves or symlinks).

## Technical Context

**Language/Version**: TypeScript / Node.js 22+ (`apps/backend/`), Swift 5 (`apps/ios/`)  
**Primary Dependencies**:
- Backend: `loro-crdt`, `ws`, Node built-in `node:sqlite` (auth/roster/invites only), `node:fs` (`fs.watch`, atomic rename), `node:crypto`
- iOS: `loro-swift` (`https://github.com/loro-dev/loro-swift.git`, product `Loro` via SPM in `apps/ios/project.yml`), SwiftUI, UIKit (`UICollectionView`, `UICollectionLayoutListConfiguration`, `UITextView`), VisionKit, CoreImage

**Storage**:
- Backend: Real UTF-8 `.md` files in `--notes-dir` (default `<state-dir>/notes`), hidden Loro binary sidecar snapshots in `<state-dir>/loro/`, SQLite `<state-dir>/notes.sqlite` for device auth, invites, and household roster only.
- iOS: Local `.md` mirror + `.loro` snapshots in App Support (`HouseholdNotesWorkspace/`), isolated to temp directory during UI Review runs.

**Testing**:
- Backend: `npm run typecheck` and `npm test` (`node --test`)
- iOS: `XCTest` (`HouseholdNotesTests`) and `XCUITest` + `performAccessibilityAudit()` (`HouseholdNotesUIReviewTests`) on disposable iPhone and iPad simulators

**Target Platform**: Node.js Linux/macOS server; iOS 17.0+ (iPhone compact & iPad regular), verified on iOS 26.5 simulator and Pablo's physical iPhone 17 Pro Max  
**Project Type**: Full-stack collaborative workspace (Node backend + native iOS app)  
**Performance Goals**: External disk edits and mobile edits propagate within <2s; 60–120fps block list scrolling and native swipe actions; zero keystroke lag  
**Constraints**: Preserve existing device invite/Bearer token auth, Keychain credential storage, and household privacy boundaries; strictly reject path traversal outside `--notes-dir`; keep synthetic review fixtures behind `#if DEBUG && targetEnvironment(simulator)`; regenerate `HouseholdNotes.xcodeproj` via `xcodegen generate --spec apps/ios/project.yml`

## Constitution Check

| Principle | Before Design | After Phase 1 Design |
|-----------|---------------|----------------------|
| I. Household Control | Pass — existing installation approval & invite gates remain intact. | Pass — `/v2/workspace/sync` and `/v2/live` enforce the same Bearer token checks; path validation blocks any access outside `--notes-dir`. |
| II. Privacy by Default | Pass — no telemetry, no note body logging, credentials stay in Keychain / hashed DB. | Pass — server logs record status/category/duration only; sidecar `.loro/` stays in `0700` state directory outside visible notes tree. |
| III. Clear App Ownership | Pass — explicitly advances Constitution Principle III ("files MUST remain readable and editable by household members"). | Pass — real UTF-8 `.md` files on disk are canonical; external editors work seamlessly; `loro-crdt` & `loro-swift` avoid custom CRDT reinvention. |
| IV. Reliable and Reversible Changes | Pass — CRDT auto-merge eliminates destructive overwrites and manual conflict blocking. | Pass — atomic temp-file writes prevent partial `.md` files; hash/mtime checks prevent watcher echo loops; lazy sub-note drafts prevent empty orphan files. |
| V. Verification on Real Workflows | Pass — automated backend disk-sync + iOS unit + simulator UI/accessibility tests + real device install. | Pass — Milestone 1 verifies external disk ↔ Loro ↔ iOS round-trips; Milestone 2 verifies swipe/tap drill-in, checkboxes, and `README.md` unlinked appendix on simulator & iPhone. |

## Project Structure

### Documentation (this feature)

```text
specs/006-markdown-workspace-and-block-editor/
├── spec.md
├── plan.md
├── research.md
├── data-model.md
├── quickstart.md
├── checklists/requirements.md
├── contracts/workspace-sync.md
└── tasks.md
```

### Source Code (repository root)

```text
apps/backend/
├── package.json                       # Add loro-crdt
├── src/
│   ├── main.ts                        # Add optional --notes-dir (default <state-dir>/notes)
│   ├── workspace-path.ts              # NEW: strict workspace-relative path & slug validation
│   ├── workspace-store.ts             # NEW: real .md files + .loro/ sidecar + fs.watch + LoroText.update() bridge + legacy SQLite migration
│   ├── workspace-live.ts              # NEW: /v2/live WebSocket for Loro delta broadcast, presence, and workspace_changed events
│   ├── http.ts                        # Wire POST /v2/workspace/sync + /v2/live alongside existing /ready & /v1/invites
│   └── db.ts                          # Retain installation & household_member auth tables
└── test/
    ├── workspace-store.test.ts        # NEW: real .md read/write, external edit diff, concurrent Loro merge, path safety, legacy migration
    └── workspace-sync.test.ts         # NEW: /v2/workspace/sync & /v2/live HTTP/WS end-to-end tests

apps/ios/
├── project.yml                        # Add loro-swift SPM dependency; update source files
├── HouseholdNotes/
│   ├── WorkspacePath.swift            # NEW: path normalization, companion folder (Option A), slug & collision avoidance, relative link resolution
│   ├── WorkspaceStore.swift           # NEW: local .md + LoroDoc store, offline edits, pending sync, directory appendix computation, workspace search
│   ├── WorkspaceSyncClient.swift      # NEW: /v2/workspace/sync HTTP + /v2/live WebSocket Loro delta & presence sync
│   ├── MarkdownBlocks.swift           # NEW: lossless Markdown <-> [MarkdownBlock] parser/serializer with exact UTF-16 ranges, link parsing & promotion
│   ├── BlockNoteEditor.swift          # NEW: UIKit UICollectionView (UICollectionLayoutListConfiguration) block editor with native swipe actions, inline editing, checkboxes, unlinked appendix & VoiceOver custom actions
│   ├── WorkspaceViews.swift           # NEW: root /README.md Directory-as-Document home, NavigationStack drill-in, lazy PendingSubNote promotion, global workspace search, Settings/Properties/Sync banners
│   ├── HouseholdNotesApp.swift        # Wire WorkspaceStore + WorkspaceSyncCoordinator + review scenarios
│   ├── MarkdownEditorControls.swift   # Reuse MarkdownKeyboard (formatting capsule + active states + rightmost dismiss button)
│   ├── NoteDocument.swift             # Preserve YAML frontmatter & properties cleanly
│   ├── NotePropertiesView.swift       # Wire to WorkspaceStore path-based edits
│   └── SettingsView.swift / InviteViews.swift / NoteSummary.swift # Kept intact & aligned
├── HouseholdNotesTests/
│   ├── WorkspacePathTests.swift       # NEW: Option A paths, relative link resolution, path traversal rejection, collision suffixes
│   ├── MarkdownBlocksTests.swift      # NEW: lossless block parse/round-trip, link promotion, Return/Backspace block edits
│   └── WorkspaceStoreTests.swift      # NEW: Loro CRDT offline merge, unlinked sibling appendix, lazy sub-note promotion
└── HouseholdNotesUIReviewTests/
    └── BlockWorkspaceWorkflowTests.swift # NEW + updated UI/accessibility tests for /README.md, unlinked 3.md appendix, swipe/tap drill-in, checkbox gestures, search
```

## Complexity Tracking

- **External dependency justification (`loro-crdt` & `loro-swift`)**: Explicitly requested by the project owner to replace ad-hoc 3-way text merge and SQLite note rows with true conflict-free collaborative Markdown syncing across devices and external editors.
- **Retiring superseded paths**: Once Milestone 1 + Milestone 2 are complete and verified, obsolete UUID-only monolithic editor/sync code (`NoteStore.swift`, `SyncCoordinator.swift`, `SyncClient.swift`, `CollaborativeNoteEditor.swift`, `NotesView.swift`, and legacy backend `/v1/sync` / `merge.ts` / `sync.ts`) will be cleanly retired rather than maintained as dead parallel paths (keeping legacy SQLite migration helper on backend startup so existing staging notes convert to `.md` files automatically).
