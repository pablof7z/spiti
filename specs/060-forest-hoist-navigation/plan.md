# Implementation Plan: Forest & Hoisted Sidebar Navigation

**Branch**: `feat/forest-hoist-navigation` | **Date**: 2026-12-22 | **Spec**: [spec.md](./spec.md)
**Input**: Feature specification from `/specs/060-forest-hoist-navigation/spec.md`

## Summary

Retire `/README.md` as a synthetic workspace super-root so top-level pages (`/home`, `/books`, `/contacts`, `/journal`, …) form a peer forest with a synced `start_page` setting in root `.settings.json` (defaulting to `/home`, with idempotent `README.md -> /home` migration). Simplify the iOS/Mac Catalyst sidebar so `Notes` renders a flat depth-1 list of top-level pages at rest (no disclosure triangles or subtrees, keeping `Pinned` above), and automatically hoists `Notes` to `<Group Name> > <Container>` whenever the user enters a top-level container or jumps to any descendant via Search or wikilink, rendering the container's children as a normal expandable tree starting at depth 0.

## Technical Context

**Language/Version**: Rust (edition 2024, Bazel `rules_rust`) + Swift 6 / UIKit / SwiftUI (iOS 26.0 / Mac Catalyst 26.0)
**Primary Dependencies**: `notes-peer` (Loro CRDT, UniFFI), `spiti-host`, `UIKit` (`UICollectionView`, `UICollectionLayoutListConfiguration`, `UICollectionViewListCell`, `UIButton`, `UIStackView`), `SwiftUI`
**Storage**: Loro CRDT rooms (`WORKSPACE_ROOM`, `SETTINGS_ROOM` for `.settings.json`) + local Markdown folder projection
**Testing**: `tools/bazelw test //...`, `tools/bazelw build --config=fmt-check //...`, `python3 apps/ios/scripts/check-ios-guardrails.py`, `tools/xcode-verify test` (`SpitiTests`)
**Target Platform**: Shared Rust (`crates/notes-peer`, `crates/spiti-host`) + Apple (`apps/ios/Spiti` on iOS 26 / iPadOS 26 / Mac Catalyst 26)
**Project Type**: Native cross-platform collaborative notes workspace
**Performance Goals**: Zero extra tree rebuilds on hoist/de-hoist; O(N) path resolution via `PathResolver`
**Constraints**:
- Preserve scope fence with sibling branch `feat/remove-scope-banner-and-sidebar-search` (do not modify `OutOfScopeBannerView` or the sidebar `Search` item unless strictly required to compile).
- Keep all `README.md` handling inside the path/migration boundary layers (no scattered `README.md` special cases).
- Zero legacy shims or dual paths (remove `WorkspaceSidebarSelection.home`; all notes including `/home` use `.note(path:)`).

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

- **I. Household Control**: No new automation triggers or untrusted input paths; `start_page` is validated as a canonical non-root `LogicalPath` before persisting.
- **II. Privacy by Default**: `start_page` stores only a logical path in existing synced `.settings.json`; no external disclosure or logging of note content.
- **III. Clear App Ownership**: Rust `crates/notes-peer/src/start_page.rs` owns `start_page` persistence, resolution, and `README.md -> /home` migration; `WorkspaceSidebarTree.swift` owns forest/hoist projection state; `WorkspaceSidebarOutlineView.swift` owns native UIKit rendering. Markdown files remain plain, readable `.md` files.
- **IV. Reliable and Reversible Changes**: `README.md -> home.md` migration moves the catalog entry (preserving Loro UUID and full history), avoids overwriting an existing `/home` by picking a non-colliding top-level name, and is idempotent across retries and peer syncs. Local directory checkouts (`open_with_local_directory`) are never mutated.
- **V. Verification on Real Workflows**: Verified via Rust integration tests (fresh group, legacy migration, collision, idempotency, CLI), iOS static guardrails, and `tools/xcode-verify` unit + native UIKit hierarchy tests.

## Project Structure

### Documentation (this feature)

```text
specs/060-forest-hoist-navigation/
├── plan.md
├── research.md
├── data-model.md
├── quickstart.md
├── contracts/
│   └── start-page-and-sidebar.md
├── checklists/
│   └── requirements.md
└── tasks.md
```

### Source Code (affected files)

```text
crates/notes-peer/src/
├── start_page.rs             # NEW: single owning boundary for start_page, shared note-room prioritization helper, and internal README.md -> /home migration
├── lib.rs                    # Export start_page module
├── logical_path.rs           # Retire root README.md -> "/" mapping; keep subfolder <dir>/README.md exclusively inside PathResolver
├── workspace_path.rs         # Delete WorkspacePath::is_readme(); replace with crate-internal is_subfolder_readme() and align cli_display_path & companion_dir
├── workspace.rs              # Delegate room prioritization to shared helper in start_page.rs (no hardcoded README.md/home.md)
├── group_mobile.rs           # Delegate room prioritization to shared helper in start_page.rs; seed /home + start_page on create; run internal migration after remote sync
└── ffi.rs                    # Expose start_page(), set_start_page(), resolved_start_page_path(); run internal migration automatically inside open / open_with_folder (not exposed in FFI)

crates/spiti-host/src/
├── tree_edit.rs              # Reject "/" as a forest namespace (not a note); allow moving top-level notes
└── outline.rs                # Eliminate literal "README.md" branching; derive stems and companion dirs through PathResolver

apps/ios/Spiti/
├── WorkspacePath.swift       # Retire rootStoragePath ("README.md"), synthetic root-document isRoot checks, and local isReadme(_:); delegate folder-readme detection solely to LogicalPathCatalog (Rust PathResolver)
├── WorkspaceStore.swift      # Read/write start_page solely via LocalNotes FFI (no LayeredSettings.swift JSON duplication; SettingsNode preserves unknown keys opaquely); expose startPageLogicalPath, resolvedStartPageStoragePath, setStartPage(); remove README.md root guards
├── WorkspaceSidebarTree.swift # Replace longestPrefixPinnedContainer with topLevelHoistContainer; simplify WorkspaceSidebarHoistState; include groupTitle in HoistContext
├── WorkspaceSidebarOutlineView.swift # Flat depth-1 Notes at rest (no children, no disclosure carets); native UIButton breadcrumb header (<Group Name> > <Container>) when hoisted; remove synthetic .home row
├── WorkspaceSplitView.swift  # Remove .home from WorkspaceSidebarSelection; wire groupTitle & start_page navigation
├── WorkspaceSidebarDrawerView.swift # Wire groupTitle & start_page navigation
├── WorkspaceViews.swift      # Route initial/home selection through resolvedStartPageStoragePath (.note(path:))
├── WorkspaceNavigator.swift  # Route links uniformly through .note(path:)
├── WorkspaceLayoutModels.swift # Update selection switches after removing .home
├── WorkspaceLayoutController.swift # Update selection switches after removing .home
├── WorkspaceScope.swift      # Scope uses forest root "" or container path without README.md assumption
├── WorkspaceIndex.swift      # Remove !WorkspacePath.isRoot archive exemption (top-level pages are peers)
├── SegmentedNoteEditor.swift # Remove !WorkspacePath.isRoot special cases
├── PathShell.swift           # Remove WorkspacePath.isRoot special cases
├── KanbanCardView.swift      # Remove WorkspacePath.isRoot special cases
└── SpitiReviewFixtures.swift # Update fixtures to use /home + forest top-level containers

apps/ios/SpitiTests/
├── WorkspaceSidebarTreeTests.swift     # Unit tests for flat forest, top-level auto-hoist, breadcrumb de-hoist, edge cases
├── LayoutNativeUIHierarchyTests.swift  # Positive runtime UIKit hierarchy tests for flat Notes & hoisted <Group> > <Container> breadcrumb header
└── WorkspaceStoreTests.swift           # Tests for start_page resolution, fallback, and migration
```

## Native UI Surfaces & Runtime Hierarchy Tests

| Surface | Native Platform Class | Runtime Hierarchy Test |
| --- | --- | --- |
| Sidebar container & flat depth-1 `Notes` list (unhoisted) | `UICollectionView` + `UICollectionLayoutListConfiguration(appearance: .sidebar)` + `UICollectionViewListCell` (`UIListContentConfiguration.sidebarCell()`) | `LayoutNativeUIHierarchyTests.testUnhoistedSidebarRendersFlatDepthOneNotesWithoutDisclosureCarets` (mounts `WorkspaceSidebarOutlineView` in `UIHostingController`, asserts `UICollectionView` and `UICollectionViewListCell` exist, snapshot contains only depth-1 items, and cells have no disclosure caret accessory) |
| Hoisted `Notes` breadcrumb header (`<Group Name> > <Container>`) | `UICollectionViewListCell` (section header supplementary view) hosting `UIStackView` with native `UIButton` (`sidebar-hoist-breadcrumb-root`) + `UIImageView` (`chevron.right`) + native `UIButton` (`sidebar-hoist-root-<path>`) | `LayoutNativeUIHierarchyTests.testHoistedSidebarRendersNativeBreadcrumbHeaderAndChildTree` (mounts hoisted `WorkspaceSidebarOutlineView` in `UIHostingController`, asserts supplementary `UICollectionViewListCell` contains real `UIButton`s for group and container, tapping group button triggers de-hoist callback, and `.notes` snapshot renders container's children at depth 0 with disclosure carets on sub-containers) |

## Architectural Boundaries (Zero Special-Case Audit)

| Concern | Single Owning Boundary | Why No Special Case Is Needed |
| --- | --- | --- |
| Group `start_page` setting, room prioritization, & internal `README.md -> /home` migration | `crates/notes-peer/src/start_page.rs` | `WorkspaceStore` reads/writes `start_page` solely through `LocalNotes` FFI (`LayeredSettings.swift` `SettingsNode` preserves unknown keys opaquely); `workspace.rs` and `group_mobile.rs` share one room-prioritization helper; migration runs automatically inside `notes-peer` (`open`/`open_with_folder`/post-sync) and is never exposed in FFI. |
| Storage ↔ Logical path mapping & subfolder index detection | `crates/notes-peer/src/logical_path.rs` (`PathResolver`) + `apps/ios/Spiti/WorkspacePath.swift` (`LogicalPathCatalog`) | `WorkspacePath::is_readme()` and Swift `WorkspacePath.isReadme(_:)` are deleted; literal `"README.md"` checks in `crates/spiti-host/src/outline.rs` are replaced by `PathResolver`; root `README.md` is no longer a synthetic super-root. |
| Sidebar forest/hoist state machine | `WorkspaceSidebarTree.topLevelHoistContainer` + `WorkspaceSidebarHoistState` | Pure state model in `WorkspaceSidebarTree.swift` shared by both full sidebar (`WorkspaceSplitView`) and compact drawer (`WorkspaceSidebarDrawerView`). |
| Uniform page selection | `WorkspaceSidebarSelection.note(path:)` | Removing `.home` eliminates all `isRoot ? .home : .note(path:)` dual-path branches across views, navigator, and layout controller. |

## Complexity Tracking

No constitution violations. Retiring `/README.md` and `.home` reduces net complexity and deletes legacy special-case branches across Rust and Swift.
