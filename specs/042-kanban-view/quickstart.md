# Quickstart Validation: Fizzy-Style Kanban View (`042-kanban-view`)

Use synthetic test data in a disposable workspace or test simulator. Never test against live household data.

## 1. Static Guardrails & Project Sync

From the repository root:

```sh
xcodegen generate --spec apps/ios/project.yml
python3 apps/ios/scripts/check-ios-guardrails.py
```

**Expected**: Zero guardrail violations (`no-ios-availability-guard`, `no-custom-material-chrome`, `pbxproj-in-sync`, etc.).

## 2. Unit & Runtime UIKit Hierarchy Tests

Run the `SpitiTests` suite (targeting `KanbanTests` and `SavedViewsTests`) on an iOS 26 simulator:

```sh
xcodebuild test \
  -project apps/ios/Spiti.xcodeproj \
  -scheme Spiti \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:SpitiTests/KanbanTests \
  -only-testing:SpitiTests/SavedViewsTests
```

**Expected**:
- All unit tests pass:
  - Fizzy starter defaults (`Not Now` folded, `Maybe?` enabled, `Done` folded).
  - Left-to-right first-match-wins placement across multi-rule columns (`assigned_to: me`, `assigned_to: empty + status: research`, `assigned_to: dev-agent + status: implement`).
  - `showMaybeColumn` toggle hides/shows unmatched notes without modifying files.
  - `applyKanbanMove` updates only target column keys, removes `empty` keys, preserves body and unrelated frontmatter, blocks locked notes, and detects earlier-column overlap.
  - `.settings.json` / `SavedView` round-trip codable compatibility.
- All positive runtime UIKit hierarchy tests pass:
  - `KanbanCompactBoardView` mounted in `UIHostingController` contains a live `UICollectionView`.
  - `KanbanWideBoardView` mounted in `UIHostingController` contains a live horizontal `UIScrollView` and per-column `UICollectionView` (`SwiftUI.List`).
  - `KanbanColumnsEditorSheet` mounted in `UIHostingController` contains a live `UINavigationBar` and `UICollectionView` (`Form`/`List`).

## 3. Live Simulator Visual & Interaction Review (iPhone, iPad, Mac Catalyst)

Build and launch on a disposable compact iPhone simulator and an iPad simulator (plus Mac Catalyst) with synthetic project notes:

1. Open a Saved View → tap `...` → **View as** → **Kanban**.
2. Confirm Fizzy defaults appear (`Not Now` folded, `Maybe?` expanded, `Done` folded).
3. Tap `...` → **Columns…**: add `Research` (`assigned_to: empty`, `status: research`) and `Implement` (`assigned_to: dev-agent`, `status: implement`), reorder columns, toggle `Maybe?` off and back on.
4. On iPad/Mac: click folded `Done` strip to expand it, fold it back, drag a card from `Maybe?` to `Research` and verify the note's frontmatter updates cleanly.
5. On iPhone: expand/collapse sections, move a card via **Move to…**, verify locked-note refusal alert, tap a card to open its note, and tap Back.
6. Recheck Light mode, Dark mode, and Accessibility XXXL Dynamic Type (`xcrun simctl ui <id> content_size accessibility-extra-extra-extra-large`) with zero clipped controls.
