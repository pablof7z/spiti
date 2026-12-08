# Quickstart Validation Guide: Workspace Calendar View

**Feature**: `016-calendar-view`  
**Date**: 2026-12-08  
**Spec**: [spec.md](spec.md) · **Data Model**: [data-model.md](data-model.md) · **UI Contract**: [contracts/calendar-ui-contract.md](contracts/calendar-ui-contract.md)

## Prerequisites

- macOS with Xcode installed, `xcodegen` available on `PATH`, and an installed iOS 17.5+ compact iPhone simulator (plus optional iPad simulator).
- Repository root working directory: `/Users/pablofernandez/Work/household`.
- Regenerate the checked-in Xcode project whenever new Swift files are added:
  ```sh
  xcodegen generate --spec apps/ios/project.yml
  ```

## 1. Unit Test Validation (`SpitiTests`)

Run the unit test suite against disposable temporary workspaces:

```sh
xcodebuildmcp simulator test \
  --project apps/ios/Spiti.xcodeproj \
  --scheme Spiti \
  --configuration Debug \
  --simulator-id "$NOTES_SIMULATOR_ID" \
  --derived-data-path build/spiti-unit-tests \
  --only-testing SpitiTests/CalendarTests \
  --only-testing SpitiTests/TodosTests \
  --only-testing SpitiTests/TodoLinkTests \
  --only-testing SpitiTests/NoteDocumentTests
```

**Expected outcomes**:
- `NoteDocumentTests` confirms quoted/unquoted `date:` and `date-range:` (date-only, timed, same-day shorthand, ISO interval, inline array) parse, serialize canonically, and never trigger `hasUnsupportedProperties`; malformed/inverted inputs are safely ignored without altering source text.
- `CalendarTests` confirms single-pass extraction of `date` (whole-day), `due`, and `date-range` (inclusive multi-day and timed intervals), multiple date fields on one note emitting distinct items, week/month boundary clipping, DST-safe day bucketing, timed overlap columns, `CalendarLinkParser` (`[[calendar:...]]`), and 100% shared filter parity (`WorkspaceFilterMatcher`: typo search, `#tags`, `due`, `person`, `scope`, `pathPattern`, `propertyFilters`).
- `TodosTests` and `TodoLinkTests` pass with zero regressions after adopting shared `WorkspaceFilterModel`.

## 2. Mac Catalyst Build & Sidebar Verification

Build and run the Mac Catalyst target to verify desktop sidebar navigation and regular-width calendar layouts:

```sh
xcodebuild -project apps/ios/Spiti.xcodeproj \
  -scheme Spiti \
  -configuration Debug \
  -destination 'platform=macOS,variant=Mac Catalyst' \
  -derivedDataPath build/spiti-mac-catalyst \
  build
```

**Manual / visual verification checklist on Mac Catalyst**:
1. Launch Spiti+ on Mac and inspect the left sidebar top section: confirm **Home → Calendar → Todos → Contacts → Search** appear in exact order above **Pinned** and **Notes**.
2. Test `⌘1` (Home), `⌘2` (Calendar), `⌘3` (Todos), `⌘4` (Contacts), `⌘5` / `⌘K` (Search), and `⌘[` / `⌘]` (Back/Forward history).
3. In **Calendar**, switch between **Week** (7-column All-Day/Due band + 24-hour timed grid) and **Month** (7-column grid with inline event pills and `"+N more"` overflow).
4. Apply search, multi-select `#tags`, **Due**, **Person**, and **Scope** filters via the toolbar **Filter** sheet; verify identical controls and removable pills as **Todos**.
5. Click a calendar item to open its source Markdown page, press Back, and confirm **Calendar** restores the same view mode, visible period, and active filters.
6. Toggle `[...]` → **Properties** on a note, add/edit `date` and `date-range` (both date-only and timed), and confirm the **Calendar** view updates immediately.

## 3. Compact iPhone Simulator UI Review & Accessibility Audit (`SpitiUIReview`)

Run the automated UI review suite on a dedicated compact iPhone simulator in both Light/Standard and Dark/Accessibility-XXXL:

```sh
# Standard Light
xcodebuildmcp simulator-management set-appearance --simulator-id "$NOTES_SIMULATOR_ID" --mode light
xcrun simctl ui "$NOTES_SIMULATOR_ID" content_size large
xcodebuildmcp simulator test \
  --scheme SpitiUIReview \
  --configuration Debug \
  --simulator-id "$NOTES_SIMULATOR_ID" \
  --derived-data-path build/notes-ui-review

# Dark + Accessibility XXXL
xcodebuildmcp simulator-management set-appearance --simulator-id "$NOTES_SIMULATOR_ID" --mode dark
xcrun simctl ui "$NOTES_SIMULATOR_ID" content_size accessibility-extra-extra-extra-large
xcodebuildmcp simulator test \
  --scheme SpitiUIReview \
  --configuration Debug \
  --simulator-id "$NOTES_SIMULATOR_ID" \
  --derived-data-path build/notes-ui-review

# Restore standard simulator appearance & text size
xcodebuildmcp simulator-management set-appearance --simulator-id "$NOTES_SIMULATOR_ID" --mode light
xcrun simctl ui "$NOTES_SIMULATOR_ID" content_size large
```

**Expected outcomes**:
- Compact iPhone keeps the 3-tab bottom bar (**Home**, **Contacts**, **Search**) and opens **Calendar** cleanly from empty **Search** (`search-quick-calendar`) and inline `[[calendar:...]]` links.
- Switching between **Week** (7-day strip + chronological day sections) and **Month** (compact dot grid + Selected Day Agenda), tapping `<` / `>` / **Today**, applying and clearing shared filters, and drilling into a source page and pressing Back all succeed cleanly.
- Zero `performAccessibilityAudit()` findings across Light/Standard and Dark/Accessibility-XXXL; exported `.xcresult` screenshots show zero text clipping, zero overlapping controls, and clear non-color-only indicators for `date`, `due` (including overdue), and timed/multi-day `date-range` items.
