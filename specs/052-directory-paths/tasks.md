# Tasks: Content-Less Directory Paths

**Input**: Design documents from `/specs/052-directory-paths/`  
**Prerequisites**: `plan.md`, `spec.md`, `research.md`, `data-model.md`, `contracts/directory-paths.md`, `quickstart.md`

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependencies)
- **[Story]**: Maps to user stories in `spec.md` (`[US1]`, `[US2]`, `[US3]`, `[US4]`)

## Phase 1: Setup & Boundary Enforcement

- [x] T001 Contain all `README.md` special-casing inside `apps/ios/Spiti/WorkspacePath.swift` (`LogicalPathCatalog` / `WorkspacePath.isRoot`, `rootLogicalPath`, `displayName(forDirectory:)`) per `data-model.md` (`LogicalPath`) and `contracts/directory-paths.md` §1
- [x] T002 [P] Add `no-readme-outside-path-layer` guardrail to `apps/ios/scripts/check-ios-guardrails.py` and document in `AGENTS.md`

## Phase 2: Foundational Logical Directory Projection

- [x] T003 Update `apps/ios/Spiti/WorkspaceSidebarTree.swift` to address content-less folders via canonical `<dir>.md` (zero `README.md` synthesis) per `data-model.md` (`PathNodeKind`)
- [x] T004 [P] Update `apps/ios/Spiti/MarkdownBlocks.swift` to extract `[[wikilink]]`, `[[wikilink|alias]]`, and `[[wikilink#anchor]]` in `extractLinkedWorkspacePaths`

## Phase 3: User Story 1 & 2 — Directory Page Rendering & Parent Child Lists (Priority: P1) 🎯 MVP

**Goal**: Opening any content-less directory displays its path-derived title and direct children without autofocusing an empty placeholder; every parent's child list includes content-less child directories without duplicates.  
**Independent Test**: Open `/projects/spiti`, `/projects/spiti/Product`, and `/projects/spiti/Product/Docs` in a workspace containing only `projects/spiti/README.md` and `projects/spiti/Product/Docs/CLI.md`.

- [x] T005 [US2] Emit direct content-less child directories (`DirectoryChildCard.storagePath`, `DirectoryChildCard.logicalPath`, `DirectoryChildCard.updatedAt`, `DirectoryChildCard.isHidden` per `data-model.md`) in `apps/ios/Spiti/WorkspaceIndex.swift` (`directoryCards(forDocumentPath:excludingLinkedInBody:includeHidden:)`)
- [x] T006 [US1] Wire `unlinkedForMissingFile` (`includeHidden: store.showHiddenPaths`) and non-autofocus link navigation (`isSynthesizedDirectory`) in `apps/ios/Spiti/WorkspaceViews.swift`
- [x] T007 [P] [US1] Add positive `UIHostingController` runtime UIKit hierarchy test `testContentLessDirectoryPageRendersNativeTextAndListWithoutAutoFocus` (asserting live `UITextView`, `UICollectionView`, `UICollectionViewListCell`, and `isFirstResponder == false`) in `apps/ios/SpitiTests/DirectoryPathsRuntimeHierarchyTests.swift`
- [x] T008 [P] [US2] Add positive `UIHostingController` runtime UIKit hierarchy test `testSidebarTreeShowsContentLessDirectoryInNativeList` in `apps/ios/SpitiTests/DirectoryPathsRuntimeHierarchyTests.swift`

## Phase 4: User Story 3 — Zero Empty Files / `README.md` & Safe Materialization (Priority: P1)

**Goal**: Creating deep paths writes only the leaf file (`mkdir -p` for directories); offline concurrent sibling subtrees converge with zero conflicts; authoring content or metadata on a content-less directory materializes `<path>.md` while preserving heading and children.  
**Independent Test**: Create `/Product/Docs/CLI` and `/Product/Specs/API` on separate offline peers, sync, verify zero `Product.md`/`README.md` files created and zero conflicts; edit properties/body on `/Product` and verify `Product.md` is written with heading + children intact.

- [x] T009 [US3] Flush buffered editor edits and seed `metadataBaseSource(for:)` in `handlePropertyChange` in `apps/ios/Spiti/WorkspaceViews.swift`
- [x] T010 [P] [US3] Add `testPropertiesMaterializationPreservesDirectoryHierarchy` in `apps/ios/SpitiTests/DirectoryPathsRuntimeHierarchyTests.swift` verifying metadata/property edits flush and write `<path>.md` (never `<path>/README.md`) while keeping heading and child links
- [x] T011 [P] [US3] Add Rust unit test in `crates/notes-peer/src/local.rs` (or `crates/notes-peer/tests/`) verifying nested note creation writes only the leaf `.md` file (0 ancestor `.md` or `README.md` files) and concurrent offline creation of `/Product/Docs/CLI` + `/Product/Specs/API` converges with 0 conflicts

## Phase 5: User Story 4 — Filtering, Visibility & Lifecycle Parity (Priority: P2)

**Goal**: Contact-only, archived-only, and hidden-only subtrees are excluded by default; moving/deleting the last child removes the content-less directory automatically.  
**Independent Test**: Verify `Spec010FeatureTests`, `HiddenPathsTests`, and `ArchiveItemsTests` pass on Mac Catalyst.

- [x] T012 [US4] Verify unit tests in `apps/ios/SpitiTests/Spec010FeatureTests.swift` and `apps/ios/SpitiTests/HiddenPathsTests.swift` covering contact-only, hidden-only, mixed-case, and coexisting `<dir>.md` suppression
- [x] T013 [US4] Add test in `apps/ios/SpitiTests/DirectoryPathsRuntimeHierarchyTests.swift` verifying moving/deleting the last child under a content-less directory removes it cleanly from `directoryCards` and `WorkspaceSidebarTree`

## Phase 6: Polish, Verification & Release

- [x] T014 Regenerate `apps/ios/Spiti.xcodeproj` via `xcodegen generate --spec apps/ios/project.yml` if needed and run `python3 apps/ios/scripts/check-ios-guardrails.py`
- [x] T015 Run Mac Catalyst `xcodebuild test` (`DirectoryPathsRuntimeHierarchyTests`, `Spec010FeatureTests`, `HiddenPathsTests`, `NoteMarkdownTests`) and `tools/bazelw test //...`
- [x] T016 Complete mandatory `after_implement` hooks (`architecture-audit`, `native-ui-audit`, `maintain-verification`, `ship-verify`) and deploy verified Spiti+ build
