# Implementation Plan: Archive Items (Recursive Soft-Hide)

**Branch**: `046-archive-items` | **Date**: 2026-12-15 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `/specs/046-archive-items/spec.md`

## Summary

Add non-destructive, recursive item archiving to Spiti+ using plain YAML frontmatter (`archived: true`). Archiving any non-root note recursively hides that note and every descendant under its companion directory (`WorkspacePath.companionDirectory`) across all default listings, search, filters, sidebar, Quick Open, autocomplete, read-view link lists, and CLI `spiti search`, without modifying child files or removing hand-written links from Markdown source. Users archive from a new trailing `Archive` swipe action alongside `Remove` on read-view link lists (plus note menus and properties), explicitly include or isolate archived items via an `ArchiveFilterMode` (`exclude` / `include` / `only`) in Search, Saved Views, and CLI search, and see `(Archived)` on every displayed archived title with one-tap `Unarchive` (or navigation to the outermost archived ancestor).

## Technical Context

**Language/Version**: Swift 6 / SwiftUI + UIKit (iOS 26.0+ & Mac Catalyst), shared Swift package (`spiti-search-engine`) for CLI search  
**Primary Dependencies**: SwiftUI, UIKit (`UICollectionView`, `UICollectionLayoutListConfiguration`, `UICollectionViewListCell`, `UISwipeActionsConfiguration`, `UIContextualAction`), Foundation, `NotesPeer` (existing UniFFI Rust sync layer — no Rust changes required)  
**Storage**: Plain Markdown files with YAML frontmatter (`archived: true`), synced via existing `notes-peer` CRDT layer; Saved Views stored as `type: view` Markdown notes / JSON queries  
**Testing**: XCTest (`SpitiTests` on iOS 26 Simulator including `UIHostingController` positive runtime UIKit hierarchy tests), `swift test --package-path apps/backend/search-engine`, `python3 apps/backend/tests/search_cli.py`, `python3 apps/ios/scripts/check-ios-guardrails.py`  
**Target Platform**: iOS 26.0+ (iPhone, iPad) and Mac Catalyst, plus macOS CLI (`spiti-search-engine`)  
**Project Type**: Native Apple mobile/desktop app (`apps/ios/`) + shared Swift CLI search evaluator (`apps/backend/search-engine/`)  
**Performance Goals**: O(N) single-pass archive inheritance in `WorkspaceIndex.assemble`; zero O(N²) rescans; cached `WorkspaceSidebarTree` invalidates cleanly via `SidebarSignature.isDirectlyArchived`; zero main-thread synchronous folder reconciliation  
**Constraints**: Target iOS 26.0+ directly (no `#available` guards); zero `.ultraThinMaterial`/`.thinMaterial` fake chrome; `spiti list` Rust CLI stays raw in v1; root `README.md` cannot be archived; ancestor `archived: true` always wins over descendants  
**Scale/Scope**: Household workspaces with hundreds to low-thousands of Markdown notes, nested folders, todos, calendar items, contacts, and Saved Views

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

- **I. Household Control**: PASS — Archiving/unarchiving is triggered explicitly by authorized household members using existing note-editing permissions; no automated background writes or untrusted-input execution.
- **II. Privacy by Default**: PASS — Archive state stays strictly local/synced within the household group's Markdown frontmatter; zero external services or diagnostic body logging.
- **III. Clear App Ownership**: PASS — Plain YAML `archived: true` keeps Markdown files readable and editable by household members and external editors. Reuses existing shared Swift evaluator (`SavedViewEvaluator`) for both iOS/Mac and CLI `spiti search` without duplicating logic in Rust.
- **IV. Reliable and Reversible Changes**: PASS — Non-destructive soft-hide; unarchiving removes `archived: true` and restores the item and all descendants intact with zero file moves and zero link-line deletions; root `README.md` is guarded against accidental archive.
- **V. Verification on Real Workflows**: PASS — Verified with synthetic workspace unit tests, `UIHostingController` runtime UIKit hierarchy tests, CLI search tests, iOS guardrails check, and iOS 26 simulator walkthrough in light/dark mode and Accessibility Dynamic Type.

*Post-Phase-1 Re-Check*: All five constitutional gates remain PASS with zero violations or complexity exceptions.

## Native UI Surface & Runtime Hierarchy Plan

Every UI control and container in `apps/ios/Spiti/` commits strictly to real native SwiftUI/UIKit platform classes (zero hand-rolled list mimics, zero custom material chrome, zero fake swipe gestures):

| Surface | File(s) | Native Platform Class(es) | Positive Runtime UIKit Hierarchy Test |
| --- | --- | --- | --- |
| Read-view link list trailing `Archive` + `Remove` swipe actions | `apps/ios/Spiti/MarkdownReadView.swift` (`NativeMarkdownLinkListView`) | `UICollectionView` + `UICollectionLayoutListConfiguration` + `UICollectionViewListCell` + `UISwipeActionsConfiguration` + `UIContextualAction` (`title: "Archive"`, `archivebox`, `performsFirstActionWithFullSwipe = false`) | Mount `MarkdownLinkListContainer` in `UIHostingController`, traverse live `UIView` tree to assert `UICollectionView` and `UICollectionViewListCell` exist, invoke `trailingSwipeActionsConfigurationProvider` on an archivable workspace row and assert both `"Remove"` and `"Archive"` `UIContextualAction`s exist, and verify `"Archive"` is absent for external URLs and root `README.md`. |
| Note actions `Archive` / `Unarchive` / `Open Archived Parent` menu item | `apps/ios/Spiti/WorkspaceViews.swift` (`note-actions`) | Native SwiftUI `Menu` inside `.toolbar` / pane header containing `Button` + `Label` (`systemImage: "archivebox"` / `"tray.and.arrow.up"`) | Mount note action bar in `UIHostingController` and assert the real `UIButton` with `accessibilityIdentifier == "note-actions"` (backed by `UIMenu` / SwiftUI `Menu`) exists in the live view hierarchy; unit-test menu state derivation for active, directly archived, ancestor-archived, locked, and root `README.md` notes. |
| Archived note status row (`Unarchive` / `Open <Ancestor>`) | `apps/ios/Spiti/WorkspaceViews.swift` | Native SwiftUI `HStack` + `Label` + bordered `Button` (`.buttonStyle(.bordered)`) using semantic system color `Color(.secondarySystemGroupedBackground)` (no `.ultraThinMaterial`/`.thinMaterial` chrome) | Mount the archived status bar view in `UIHostingController` and assert a real `UIButton` (`Unarchive` for directly archived notes; `Open <Ancestor>` for inherited-archived notes) exists in the live view tree with proper accessibility label. |
| Search & Saved View `Archived` filter picker | `apps/ios/Spiti/SavedViewFilterEditor.swift`, `apps/ios/Spiti/SearchView.swift`, `apps/ios/Spiti/SavedViewDetailView.swift` | Native SwiftUI `Form` + `Section` + `Picker` (`ArchiveFilterMode`: Exclude / Include / Only) inside existing native `.popover`/`.sheet` `FilterBuilderPopover`, plus native `Button` chip in `ActiveFilterPillsBar` | Mount `FilterBuilderPopover` in `UIHostingController` and assert the live view tree contains the real UIKit `UICollectionView`/`UITableView` backing `SwiftUI.Form` and the interactive `UISegmentedControl` (or `UIButton` menu trigger) backing the `Archived` `Picker`. |
| Note Properties `Archived` toggle | `apps/ios/Spiti/NotePropertiesView.swift` | Native SwiftUI `Toggle` inside the existing borderless in-document properties layout (bound to `NotePropertiesView.Change.setArchived(Bool)`) | Mount `NotePropertiesView` for an archived note in `UIHostingController` and assert a real `UISwitch` backing the `Archived` `Toggle` exists in the live UIKit view hierarchy (and is absent on root `README.md`). |
| `(Archived)` title display across lists, cards, tabs, and headers | `WorkspaceViews.swift`, `WorkspaceTabStripView.swift`, `SearchView.swift`, `SavedViewDetailView.swift`, `KanbanCardView.swift`, `TodosView.swift`, `CalendarView.swift`, `ContactsView.swift` | Existing native `SwiftUI.List` / `UICollectionViewListCell` / `UILabel` / `SwiftUI.Text` surfaces displaying `WorkspaceEntrySummary.displayTitle` | Verified via unit tests on `displayTitle` / `WorkspaceArchiveDisplay.titled(_:isArchived:)` and `UIHostingController` snapshot/hierarchy tests on Search/Saved View result rows confirming `" (Archived)"` renders in the live `UILabel`/`UITextView` hierarchy. |

## Project Structure

### Documentation (this feature)

```text
specs/046-archive-items/
├── plan.md                              # This file ($speckit-plan command output)
├── research.md                          # Phase 0 output
├── data-model.md                        # Phase 1 output
├── quickstart.md                        # Phase 1 output
├── contracts/
│   └── archive-query-contract.md        # Phase 1 output
├── checklists/
│   └── requirements.md                  # Spec quality checklist
└── tasks.md                             # Phase 2 output ($speckit-tasks — not created here)
```

### Source Code (repository root)

```text
apps/ios/Spiti/
├── NoteDocument.swift                   # Add isArchived, settingArchived(_:), built-in "archived" key
├── WorkspaceIndex.swift                 # Add isDirectlyArchived, archivedAncestorPath, isArchived, displayTitle; O(N) inheritance in assemble(); filter default collections
├── WorkspaceStore.swift                 # Add isDirectlyArchived(path:), isArchived(path:), archivedAncestorPath(for:), setArchived(_:path:) with root README guard
├── WorkspaceSyncCoordinator.swift       # Add setArchived(_:path:) mirroring setPinned(_:path:)
├── WorkspaceSidebarTree.swift           # Add isDirectlyArchived to SidebarSignature; exclude archived entries from tree & unseenKindByNodeID
├── QuickOpenView.swift                  # Exclude archived entries from Quick Open
├── SegmentedAutocompletePopover.swift   # Exclude archived entries from link autocomplete
├── SavedViewModels.swift                # Add ArchiveFilterMode enum & SavedView.archived property (backwards-compatible JSON)
├── SavedViewEvaluator.swift             # Apply ArchiveFilterMode across notes, todos, calendar, contacts, kanban (+ explicit property:archived opt-in)
├── SavedViewFilterEditor.swift          # Add native Archived Picker to FilterBuilderPopover & summary/pill formatting
├── SearchView.swift                     # Wire ArchiveFilterMode into Search state, hasActiveSearch, previewView, and result titles
├── SavedViewDetailView.swift            # Wire ArchiveFilterMode & displayTitle into Saved View detail & editor
├── MarkdownReadView.swift               # Hide archived targets in read-view link lists; add trailing Archive UIContextualAction alongside Remove
├── WorkspaceViews.swift                 # Wire onArchiveLink, note-actions Archive/Unarchive menu, (Archived) header title, archived status bar
├── NotePropertiesView.swift             # Add Change.setArchived(Bool) and native Toggle when archived/editing
├── WorkspaceTabStripView.swift          # Display (Archived) on open archived tab titles
├── KanbanCardView.swift                 # Display displayTitle on Kanban cards
├── TodosView.swift                      # Display displayTitle on archived todo page headers
├── CalendarView.swift                   # Display displayTitle on archived calendar items
└── ContactsView.swift                   # Display displayTitle on archived contacts when included

apps/ios/SpitiTests/
└── ArchiveItemsTests.swift              # Unit tests for frontmatter, recursive inheritance, all default exclusions, query modes, and UIHostingController runtime UIKit hierarchy tests

apps/backend/search-engine/
├── main.swift                           # Emit isArchived + displayTitle in CLI search JSON output
└── Tests/SavedQueryTests/               # Add CLI search evaluator tests for exclude/include/only archive modes

apps/backend/tests/
└── search_cli.py                        # Add end-to-end spiti search CLI archive test cases
```

**Structure Decision**: Keep all archive logic in the existing Swift domain/UI modules (`apps/ios/Spiti/`) that are already symlink-compiled into `apps/backend/search-engine/`, so iOS, Mac Catalyst, and `spiti search` CLI share a single source of truth with zero Rust daemon changes. Add `apps/ios/SpitiTests/ArchiveItemsTests.swift` and regenerate `apps/ios/Spiti.xcodeproj` via `xcodegen generate --spec apps/ios/project.yml`.

## Complexity Tracking

No Constitution Check violations; no complexity exceptions required.
