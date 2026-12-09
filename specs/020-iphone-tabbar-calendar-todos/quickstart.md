# Quickstart & Validation Guide: iPhone Bottom Tab Bar — Calendar & Todos Parity

**Feature**: `020-iphone-tabbar-calendar-todos` | **Date**: 2026-12-09 | **Spec**: [spec.md](spec.md) | **Contract**: [tabbar-navigation-contract.md](contracts/tabbar-navigation-contract.md)

## Prerequisites

- macOS with Xcode and an installed compact iPhone simulator (e.g. iPhone 16 / iPhone 17).
- `xcodebuildmcp` CLI available (or `xcodebuild`).
- All verification runs against disposable synthetic workspaces (`SpitiTests` / `SpitiUIReview`).

## 1. Unit Tests (`SpitiTests`)

Run unit tests verifying `WorkspaceTab` ordering, labels, SF Symbols, and bidirectional compact↔sidebar selection mapping:

```sh
xcodebuildmcp simulator test \
  --project-path apps/ios/Spiti.xcodeproj \
  --scheme Spiti \
  --configuration Debug \
  --simulator-id "$NOTES_SIMULATOR_ID" \
  --only-testing SpitiTests/WorkspaceSidebarTreeTests
```

**Expected outcomes**:
- `WorkspaceTab.allCases` equals `[.home, .calendar, .todos, .contacts, .search]` with titles `["Home", "Calendar", "Todos", "Contacts", "Search"]` and symbols `["house", "calendar", "checklist", "person.crop.circle", "magnifyingglass"]`.
- `WorkspaceTab.tab(for:)` and `defaultSidebarSelection` map `.calendar` ↔ `.calendar` and `.todos` ↔ `.todos` 1:1 alongside `.home`, `.contacts`, and `.search`.

## 2. Simulator UI Review & Accessibility Audits (`SpitiUIReview`)

Run the compact iPhone UI review suite in **Light / Standard** and **Dark / Accessibility-XXXL** (per [apps/ios/DESIGN.md](../../apps/ios/DESIGN.md#review-a-running-build)):

```sh
# 1. Light / Standard
xcodebuildmcp simulator-management set-appearance --simulator-id "$NOTES_SIMULATOR_ID" --mode light
xcrun simctl ui "$NOTES_SIMULATOR_ID" content_size large
xcodebuildmcp simulator test \
  --project-path apps/ios/Spiti.xcodeproj \
  --scheme SpitiUIReview \
  --configuration Debug \
  --simulator-id "$NOTES_SIMULATOR_ID" \
  --derived-data-path build/notes-ui-review

# 2. Dark / Accessibility-XXXL
xcodebuildmcp simulator-management set-appearance --simulator-id "$NOTES_SIMULATOR_ID" --mode dark
xcrun simctl ui "$NOTES_SIMULATOR_ID" content_size accessibility-extra-extra-extra-large
xcodebuildmcp simulator test \
  --project-path apps/ios/Spiti.xcodeproj \
  --scheme SpitiUIReview \
  --configuration Debug \
  --simulator-id "$NOTES_SIMULATOR_ID" \
  --derived-data-path build/notes-ui-review

# Restore simulator defaults
xcrun simctl ui "$NOTES_SIMULATOR_ID" content_size large
xcodebuildmcp simulator-management set-appearance --simulator-id "$NOTES_SIMULATOR_ID" --mode light
```

**End-to-end validation scenarios exercised**:
1. **5-tab bottom bar parity**: Launch on Home (`/README.md`), verify `app.tabBars.buttons.count == 5` with `Home`, `Calendar`, `Todos`, `Contacts`, and `Search` present and no redundant `Notes` tab.
2. **Calendar tab flow**: Tap `Calendar` tab → verify `CalendarView` loads with `calendar-today-button` and `calendar-filter-button`; tap a dated event → verify source note opens with clean title-free nav bar and `<` Back button; tap Back → verify return to `Calendar` tab with filters/view intact.
3. **Todos tab flow**: Tap `Todos` tab → verify `TodosView` loads with `todos-filter-button` and `todos-sort-button`; complete a checkbox → verify bottom `Undo` banner does not overlap the tab bar; tap a todo → verify source note opens and Back returns to `Todos` tab.
4. **Independent tab stacks**: Switch `Home` → open a nested note → switch to `Calendar` → switch to `Todos` → switch back to `Home` and confirm the nested note is still open on `Home`.
5. **Screenshots & Accessibility audit**: Inspect before/after screenshots of the 5-tab bar in Light/Standard and Dark/AXXXL; verify zero `performAccessibilityAudit()` findings across all settled screens.

## 3. Mac Catalyst Build & Regression Check

Verify Mac Catalyst compiles cleanly and preserves regular-width sidebar navigation:

```sh
xcodebuild -project apps/ios/Spiti.xcodeproj \
  -scheme Spiti \
  -configuration Debug \
  -destination 'platform=macOS,variant=Mac Catalyst' \
  build
```

**Expected outcomes**:
- Clean build with zero errors or warnings in modified files.
- Regular-width sidebar and detail pane behavior remain 100% unchanged.
