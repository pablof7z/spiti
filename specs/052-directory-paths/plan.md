# Implementation Plan: Content-Less Directory Paths

**Branch**: `052-directory-paths` | **Date**: 2026-12-17 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `/specs/052-directory-paths/spec.md`

## Summary

Treat intermediate directories created by deep paths (e.g. `/projects/spiti/Product` and `/projects/spiti/Product/Docs` created when storing `/projects/spiti/Product/Docs/CLI`) as first-class **content-less logical paths**—with zero empty `.md` or `README.md` files created on disk or in Loro. Isolate all `README.md` compatibility strictly inside the path↔disk translation layer (`crates/notes-peer/src/logical_path.rs` and `apps/ios/Spiti/WorkspacePath.swift`), enforce that boundary via `check-ios-guardrails.py`, and project content-less child directories uniformly across `WorkspaceIndex.directoryCards`, `WorkspaceSidebarTree`, `WorkspaceViews`, and CLI listings using canonical `LogicalPathCatalog` resolution (`<path>.md` on materialization, never `<path>/README.md`).

## Technical Context

**Language/Version**: Swift 6 (iOS/Mac Catalyst app), Rust 1.99.1 (`crates/notes-peer` & `spiti` CLI), Python 3 (`check-ios-guardrails.py`)  
**Primary Dependencies**: SwiftUI, UIKit (`UICollectionView` compositional layout), `NotesPeer` (UniFFI Rust bridge), Loro CRDT, SQLite WAL  
**Storage**: Loro CRDT + SQLite WAL + on-disk Markdown mirror (`mkdir -p` for intermediate directories; no empty ancestor files)  
**Testing**: `xcodebuild test` (`SpitiTests` on Mac Catalyst / iOS Simulator), `tools/bazelw test //...` (Rust), `python3 apps/ios/scripts/check-ios-guardrails.py`  
**Target Platform**: iOS 26.0+, Mac Catalyst (arm64), macOS CLI (`spiti`), Android (`apps/android` parity follow-up via shared `notes-peer`)  
**Project Type**: Local-first collaborative notes app (Rust core + native iOS/Mac/Android apps + CLI)  
**Performance Goals**: O(N) single-pass `directoryCards` and `WorkspaceSidebarTree.build` (zero per-item `Catalog::load` or O(N²) loops)  
**Constraints**: Offline-first CRDT convergence (zero duplicate-heading merge conflicts on concurrent sibling creation); strict `README.md` isolation to path↔disk layer; native UIKit/SwiftUI controls only  
**Scale/Scope**: Workspaces with 1,000+ notes and arbitrary directory nesting depth

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

- **I. Household Control**: Pass — no new automations, triggers, or external disclosures.
- **II. Privacy by Default**: Pass — purely local path/hierarchy projection; no external network or telemetry changes.
- **III. Clear App Ownership**: Pass — `LogicalPathResolver` (`notes-peer`) + `LogicalPathCatalog` (`WorkspacePath.swift`) own all path↔disk translation; `README.md` is strictly confined there, and on-disk Markdown files remain clean and human-editable (no synthetic empty files or `README.md` clutter).
- **IV. Reliable and Reversible Changes**: Pass — content-less directories create zero files on read, materialize cleanly to `<path>.md` only on explicit user write, flush pending edits before metadata writes, and converge conflict-free across offline peers.
- **V. Verification on Real Workflows**: Pass — covered by `check-ios-guardrails.py` (`no-readme-outside-path-layer`), `SpitiTests` unit tests, `tools/bazelw test //...`, and interactive Mac/iOS smoke verification with synthetic data (`quickstart.md`).

*Post-Phase 1 Re-Check*: All 5 principles remain satisfied with zero violations.

## Project Structure

### Documentation (this feature)

```text
specs/052-directory-paths/
├── spec.md                      # Feature specification
├── plan.md                      # This file
├── research.md                  # Phase 0 design decisions
├── data-model.md                # Entities & state transitions
├── quickstart.md                # End-to-end validation guide
├── contracts/
│   └── directory-paths.md       # Boundary, listing, navigation & CLI contracts
├── checklists/
│   └── requirements.md          # Spec quality checklist
└── tasks.md                     # Phase 2 output ($speckit-tasks)
```

### Source Code (repository root)

```text
crates/notes-peer/
└── src/
    └── logical_path.rs          # Canonical logical<->storage path disambiguation (sole Rust README.md compat layer)

apps/ios/
├── scripts/
│   └── check-ios-guardrails.py  # Adds `no-readme-outside-path-layer` guardrail
├── Spiti/
│   ├── WorkspacePath.swift      # Sole Swift README.md disk-compatibility layer (`LogicalPathCatalog`)
│   ├── WorkspaceIndex.swift     # Direct children + content-less logical directories via `LogicalPathCatalog`
│   ├── WorkspaceSidebarTree.swift # Logical-path-backed folder nodes (no hardcoded `/README.md`)
│   ├── MarkdownBlocks.swift     # Wikilink + Markdown link extraction for logical-path deduplication
│   └── WorkspaceViews.swift     # Synthesized directory page rendering, non-autofocus nav, metadata flush/seed
└── SpitiTests/
    ├── Spec010FeatureTests.swift
    ├── HiddenPathsTests.swift
    ├── WorkspaceStoreTests.swift
    └── DirectoryPathsRuntimeHierarchyTests.swift # UIHostingController runtime UIKit hierarchy tests

AGENTS.md                        # Rule Enforcement Table entry for `no-readme-outside-path-layer`
```

**Structure Decision**: Keep path↔disk compatibility (`README.md` fallback) confined to `crates/notes-peer/src/logical_path.rs` and `apps/ios/Spiti/WorkspacePath.swift`. Drive all UI, sidebar, index, and child-listing behavior from `LogicalPathCatalog` using canonical logical paths and `resolveStoragePath(forLogical:)` (`<path>.md` when unbacked), reusing existing native SwiftUI/UIKit components (`SegmentedNoteEditor`, `NativeEditableLinkListCollectionView`, `WorkspaceSidebarDrawerView`, `NotePropertiesView`) with zero custom chrome.

## Native UI Audit Commitment

No new custom UI controls or fake chrome are introduced. Every affected surface commits to real native SwiftUI/UIKit platform classes and positive `UIHostingController` runtime UIKit hierarchy tests in `apps/ios/SpitiTests/DirectoryPathsRuntimeHierarchyTests.swift`:

| Surface | Native Platform Class | Runtime UIKit Hierarchy Test |
| --- | --- | --- |
| Directory page heading & body (`WorkspaceViews.swift` / `SegmentedNoteEditor`) | `UITextView` (heading & prose blocks) | `DirectoryPathsRuntimeHierarchyTests.testContentLessDirectoryPageRendersNativeTextAndListWithoutAutoFocus`: mounts in `UIHostingController` inside a live `UIWindow`, asserts `UITextView` exists in the live `UIView` hierarchy and `isFirstResponder == false` on initial navigation (FR-004) |
| Child list (`SegmentedLinkListSection` / `NativeEditableLinkListCollectionView`) | `UICollectionView` + `UICollectionViewCompositionalLayout.list(using:)` + `UICollectionLayoutListConfiguration` + `UICollectionViewListCell` | Same `UIHostingController` test asserts live `UICollectionView` and `UICollectionViewListCell` instances exist in the view hierarchy for synthesized child directory links |
| Sidebar tree (`WorkspaceSidebarTree` / `WorkspaceSidebarContent`) | `NavigationSplitView` + `SwiftUI.List` (hierarchical outline rows) | `DirectoryPathsRuntimeHierarchyTests.testSidebarTreeShowsContentLessDirectoryInNativeList`: mounts sidebar `SwiftUI.List` in `UIHostingController` inside a live `UIWindow` and asserts the backing `UICollectionView` / `UICollectionViewListCell` hierarchy exists |
| Metadata / properties (`NotePropertiesView` / `WorkspaceViews.swift`) | `.inspector(isPresented:)` (regular/Mac Catalyst) and `.sheet(isPresented:)` (compact) with `SwiftUI.List` / `SwiftUI.Form` native controls | `DirectoryPathsRuntimeHierarchyTests.testPropertiesMaterializationPreservesDirectoryHierarchy`: verifies metadata edits on a content-less directory flush buffered edits and preserve native `UITextView` + `UICollectionView` child list |

## Complexity Tracking

No constitution violations; no complexity justifications required.
