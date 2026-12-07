# Quickstart Validation Guide: Workspace Todos View

**Feature**: `013-todos-view` | **Date**: 2026-12-07

## Prerequisites

- macOS with Xcode & `xcodegen` installed.
- Available iOS Simulator (e.g., compact iPhone SE / iPhone 16) via `xcodebuildmcp simulator list`.
- Synthetic review workspace only (Constitution Principle V — never use live personal household data).

## 1. Regenerate Xcode Project

After adding `TodosModel.swift`, `TodosView.swift`, and `TodosTests.swift`:

```sh
xcodegen generate --spec apps/ios/project.yml
```

## 2. Unit Tests (`SpitiTests`)

Run the pure-Swift unit test suite covering `TodosModel` and `WorkspaceStore` todo toggling:

```sh
xcodebuildmcp simulator test \
  --project apps/ios/Spiti.xcodeproj \
  --scheme Spiti \
  --configuration Debug \
  --simulator-id "$NOTES_SIMULATOR_ID" \
  --derived-data-path build/todos-unit-tests \
  --only-testing:SpitiTests/TodosTests
```

**Expected outcomes** (referencing [data-model.md](data-model.md)):
- Extracts unmarked checkboxes (`- [ ]`, `* [ ]`, `+ [ ]`) across root `README.md`, nested pages, and `/crm/` contacts while ignoring `[x]`/`[X]`, fenced code blocks, and blank checkboxes.
- Preserves nested sub-task indentation and document order within each page group.
- Handles duplicate checkbox lines on the same page with unique IDs and exact-occurrence toggling.
- Safely relocates or no-ops when a remote edit shifts offsets before a toggle.
- Completing a todo writes `[x]` + checklist auto-sort to the source `.md` file while preserving YAML frontmatter; Undo restores `[ ]`.
- All 5 sort modes (`Most Recent`, `Oldest First`, `Due Date`, `Page Name`, `Most Todos`) produce deterministic page ordering.
- All combinable filters (typo-tolerant search, Due, Tag [item + inherited page], Person [inline `@mention` + frontmatter `Assigned to` + Unassigned], Scope [Notes / Contacts / Folder / Page]) return exact expected groups and prune empty pages.

## 3. Simulator UI Review & Accessibility Audit (`SpitiUIReview`)

Run the end-to-end UI review test on a compact iPhone simulator in **Light/Standard** and **Dark/Accessibility-XXXL**:

```sh
# Light / Standard
xcodebuildmcp simulator-management set-appearance --simulator-id "$NOTES_SIMULATOR_ID" --mode light
xcrun simctl ui "$NOTES_SIMULATOR_ID" content_size large
xcodebuildmcp simulator test \
  --project apps/ios/Spiti.xcodeproj \
  --scheme SpitiUIReview \
  --configuration Debug \
  --simulator-id "$NOTES_SIMULATOR_ID" \
  --derived-data-path build/notes-ui-review \
  --only-testing:SpitiUIReviewTests/BlockWorkspaceWorkflowTests/testTodosViewGroupingFiltersSortingAndToggle

# Dark / Accessibility XXXL
xcodebuildmcp simulator-management set-appearance --simulator-id "$NOTES_SIMULATOR_ID" --mode dark
xcrun simctl ui "$NOTES_SIMULATOR_ID" content_size accessibility-extra-extra-extra-large
xcodebuildmcp simulator test \
  --project apps/ios/Spiti.xcodeproj \
  --scheme SpitiUIReview \
  --configuration Debug \
  --simulator-id "$NOTES_SIMULATOR_ID" \
  --derived-data-path build/notes-ui-review-axxxl \
  --only-testing:SpitiUIReviewTests/BlockWorkspaceWorkflowTests/testTodosViewGroupingFiltersSortingAndToggle

# Restore standard size
xcrun simctl ui "$NOTES_SIMULATOR_ID" content_size large
```

**Scenario verified** (referencing [todos-ui-contract.md](contracts/todos-ui-contract.md)):
1. Launch synthetic `sample-workspace` (or `todos-showcase` fixture with multiple pages, tags, due dates, distinct `updatedAt` timestamps, and a contact todo).
2. On **Home**, verify the **Views** section shows **Todos** (`home-view-todos`) with the live open count and tap it; verify unchecked items appear grouped by page and checked/code-block items do not.
3. Switch sort order via `todos-sort-button` (`Most Recent` → `Oldest First` → `Page Name` → `Due Date`) and verify section order updates visibly.
4. Apply a tag chip (`#home`) and search query; verify non-matching items/pages disappear and `todos-reset-filters-button` restores all items when filtering to zero matches.
5. Tap a todo checkbox (`todo-checkbox-...`); verify the item disappears, `"Undo"` banner (`todos-undo-button`) appears, tap **Undo**, and verify the item reappears.
6. Tap a todo row (`todo-row-...`); verify the source page opens in the editor, tap Back, and verify return to **Todos** with active filter state preserved.
7. Run `performAccessibilityAudit()` on settled screens (0 failures) and inspect exported screenshots in `build/notes-ui-review/attachments`.

## 4. Mac Catalyst & iPad Verification

Verify Mac Catalyst builds cleanly:

```sh
xcodebuild build \
  -project apps/ios/Spiti.xcodeproj \
  -scheme Spiti \
  -configuration Debug \
  -destination 'platform=macOS,variant=Mac Catalyst' \
  CODE_SIGNING_ALLOWED=NO
```

**Expected outcome**: Clean build with zero warnings/errors in touched files; iPad/Mac check confirms **Home** renders the **Views** section with **Todos** (`home-view-todos`) and pushes the grouped Todos view inside the detail pane.
