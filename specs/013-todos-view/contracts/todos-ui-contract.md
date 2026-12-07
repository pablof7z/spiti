# UI & Component Contract: Workspace Todos View

**Feature**: `013-todos-view` | **Date**: 2026-12-07

## 1. Navigation & Entry Points

### Home Tab — New `Views` Section (`HomeView.swift`)
- **No new bottom tab or sidebar destination**: `TabView` and `WorkspaceSplitView` sidebar remain **Home**, **Notes**, and **Contacts** (`⌘1`–`⌘3` unchanged).
- Inside `HomeTabView`'s existing `NavigationStack`, add a new **`Views`** section (positioned directly below any sync-status warning and above **Due This Week** / **Recently Modified**, whenever the workspace has entries):
  - Section header: `"Views"` (`HighContrastTint.secondaryText`, matching `"Due This Week"` and `"Recently Modified"`).
  - Row: native `NavigationLink` to `TodosView` (or `HomeDestination.todos` pushed onto Home's `NavigationStack`):
    - Leading icon: `Image(systemName: "checklist")` tinted with `Color.spitiAccent` (scaled cleanly with Dynamic Type).
    - Title: `"Todos"` (`.body.weight(.medium)`, `.primary`).
    - Trailing open count: live count of open unchecked todos across the workspace (`.subheadline`, `HighContrastTint.secondaryText`, e.g. `"12"` or `"0"`) before the native disclosure chevron.
    - Accessibility identifier: `"home-view-todos"`.
    - Accessibility label: `"Todos"`, value: `"\(openCount) open"`, hint: `"Opens all unchecked items grouped by page"`.
- Navigation stack flow (identical on iPhone, iPad, and Mac Catalyst):
  - `Home` → tap **Todos** → `TodosView` (`< Home` back button) → tap any todo row or page section header → `WorkspaceDestinationRouter` (`< Todos` back button, preserving active filters and sort state on return).
  - `HomeTabView` binds a `NavigationStack(path: $homeNavPath)` supporting `.todos` and `.destination(WorkspaceDestination)` (or passes a `pushDestination` callback to `TodosView` wired to `WorkspaceDestinationRouter` with `onOpenTagSearch: onShowSearch`).

---

## 2. Screen Layout (`TodosView.swift`)

### Navigation Bar & Search
- `.navigationTitle("Todos")`
- `.searchable(text: $filter.searchQuery, prompt: "Filter todos, pages, or #tags")`
- Trailing `ToolbarItemGroup(placement: .topBarTrailing)`:
  1. **Filter `Menu`**:
     - Label: `Label("Filter", systemImage: filter.hasFacetFilters ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")`
     - Accessibility identifier: `"todos-filter-button"`
     - Accessibility value: when active, `"\(filter.activeFacetCount) active"`
     - Sections / Submenus:
       - **Due** (`Picker` / menu items with checkmark): `Any Due Date`, `Overdue`, `Due This Week`, `Has Due Date`
       - **Person** *(shown only when `store.roster != nil || !index.todoMentionedMemberIDs.isEmpty`)*: `Anyone`, `Mine` *(when currentMember exists)*, each member in roster/mentions, `Unassigned`
       - **Tag** *(shown only when `!index.todoTags.isEmpty`)*: `Any Tag`, each `#tag (count)`
       - **Scope**: `All Pages`, `Notes Only`, `Contacts Only`, top-level folders with open todos, and a **Page** submenu listing pages with open todos
       - When `filter.hasFacetFilters`: destructive/clear action `Reset Filters`
  2. **Sort `Menu`**:
     - Label: `Label("Sort", systemImage: "arrow.up.arrow.down")`
     - Accessibility identifier: `"todos-sort-button"`
     - Accessibility value: current `sortOption.label` (e.g. `"Most Recent"`)
     - `Picker("Sort By", selection: $sortOption)` listing all 5 `TodoSortOption` cases with checkmarks (`Most Recent`, `Oldest First`, `Due Date`, `Page Name`, `Most Todos`).

### List Structure (`.listStyle(.insetGrouped)`)
1. **Sync / Save-Failure Warning Section** *(conditional)*:
   - Mirrors `HomeTabView` when `store.folderUnavailable || sync.status == .approvalRequired`.
   - If the most recent toggle failed to save (`saveErrorPath != nil`), shows an inline high-contrast failure row with **Retry** button (`todos-retry-save-button`).
2. **Quick Filters & Summary Section** *(shown when workspace has ≥1 open todo and quick chips or active filters exist)*:
   - Uses `TagFlowLayout(spacing: 8)` (wrapping cleanly on iPhone SE and AXXXL accessibility sizes).
   - Quick toggle chips (minimum 44pt height, matching `ContactsView` / `SearchView` styling):
     - `"All"` (resets facet filters)
     - `"Due Soon"` (toggles `.dueThisWeek`)
     - `"Mine"` *(only when `store.roster?.currentMember` exists)*
     - Up to 6 most frequent `#tags` on open todos (`"#home 3"`, etc.)
   - When any toolbar-only filter is active (e.g. `Overdue`, a specific folder/page, or another person), displays a removable active pill with trailing `xmark` so the user always sees why the list is narrowed (Nielsen #1).
   - Concise footer or subtle header showing status: e.g. `"12 open across 4 pages · Sorted by Most Recent"` or `"4 of 12 open · Filtered"`.
3. **Grouped Page Sections** (`ForEach(groups)`):
   - **Section Header** (interactive `Button` opening the page):
     - Leading icon: frontmatter emoji if set, else `"person.crop.circle"` for contacts or `"doc.text"` for notes.
     - Page title (`.subheadline.weight(.semibold)`, primary/high-contrast secondary text, wrapping at accessibility sizes) + count badge (`"\(group.items.count)"`).
     - Secondary line when relevant: folder path (`projects`), due status badge (`Due tomorrow` / `Overdue` using `HighContrastTint`), and relative modified time (`2m ago` via `WorkspaceEntryRow.relativeTimestamp`).
     - Trailing subtle `chevron.right` to signal tap-to-open affordance.
     - Accessibility identifier: `"todos-page-header-\(group.pagePath)"`.
     - Accessibility label: `"\(group.title), \(group.items.count) open \(group.items.count == 1 ? "todo" : "todos")"`, hint: `"Opens page"`.
   - **Todo Rows** (`ForEach(group.items)`):
     - Leading checkbox `Button`:
       - Minimum 44×44pt hit target (`.frame(minWidth: 44, minHeight: 44)`).
       - Symbol: `Image(systemName: "circle")` (22pt, tinted with `HighContrastTint.secondaryText` or `.spitiAccent` on press).
       - Triggers light haptic (`UIImpactFeedbackGenerator(style: .light)`) and calls `onToggleTodo(item)`.
       - Accessibility identifier: `"todo-checkbox-\(item.pagePath)-\(item.occurrenceIndex)"`.
       - Accessibility label: `"Complete \(item.displayText)"`.
     - Row body `Button` (pushes `.file(path: item.pagePath, autoFocus: false)`):
       - Displays `item.displayText` (`.body`, `.primary`, `.fixedSize(horizontal: false, vertical: true)` — never truncated to 1 line).
       - Indents nested items (`min(item.indentLevel, 3) * (typeSize.isAccessibilitySize ? 10 : 16)` pt) so hierarchy stays readable without crushing narrow text columns.
       - Optional subtle metadata line beneath text when the item itself carries inline `#tags` (colored with `MarkdownPresentation.hashtagColor`).
       - Accessibility identifier: `"todo-row-\(item.pagePath)-\(item.occurrenceIndex)"`.
       - Accessibility hint: `"Opens \(group.title)"`.

### Empty States
1. **No open todos anywhere in workspace**:
   - `ContentUnavailableView`:
     - Label: `"All Caught Up"` (`checkmark.circle`)
     - Description: `"Unchecked checkboxes from your notes and contacts will appear here."`
     - Primary action button: `"Open Notes"` (`.borderedProminent`, calls `onJumpToNotes`)
2. **Workspace has open todos, but active filters / search match zero**:
   - `ContentUnavailableView`:
     - Label: `"No Matching Todos"` (`line.3.horizontal.decrease.circle`)
     - Description: `"Try clearing a filter or changing your search."`
     - Primary action button: `"Reset Filters"` (`.borderedProminent`, resets `filter` including `searchQuery`, accessibility identifier: `"todos-reset-filters-button"`)

### Undo Completion Banner
- Floating bottom bar pinned via `.safeAreaInset(edge: .bottom)` when `completedUndo != nil`:
  - Material background (`.regularMaterial` with subtle border/shadow, respecting dark mode & contrast).
  - Concise copy: `"Completed “\(undo.displayText)”"` (lineLimit 1, tail-truncated) + prominent `"Undo"` button (min 44pt height, accessibility identifier: `"todos-undo-button"`).
  - Auto-dismisses after 4 seconds (cancelled cleanly if another item is completed or view disappears).
  - Respects `@Environment(\.accessibilityReduceMotion)` (fade instead of slide when Reduce Motion is enabled).

---

## 3. Accessibility & Platform Checklist

- [ ] Every interactive control (checkbox, row, page header, quick filter chip, Undo button) has ≥ 44×44pt hit area.
- [ ] All text uses semantic SwiftUI font styles (`.body`, `.subheadline`, `.caption`, `.footnote`) and wraps cleanly at `.accessibilityExtraExtraExtraLarge`.
- [ ] All colors use system semantic colors or `HighContrastTint` / `Color.spitiAccent` with ≥ 4.5:1 contrast in Light and Dark appearances.
- [ ] VoiceOver separates checkbox completion ("Complete Buy milk", Button) from opening the page ("Buy milk, opens Kitchen List", Button), preventing accidental completion when exploring by touch.
- [ ] Works identically on iPhone (compact), iPad (regular split view), and Mac Catalyst (Home `Views` section -> Todos -> Page editor).
