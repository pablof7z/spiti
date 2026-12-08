# Quickstart Validation Guide: Spec 015 — Unified Home, Embedded Widgets & Filtered Todos Links

**Feature**: `015-unified-home-and-embedded-widgets`  
**Date**: 2026-12-07

## Prerequisites

- Regenerate Xcode project if files were added/removed:
  ```sh
  xcodegen generate --spec apps/ios/project.yml
  ```
- Choose an installed compact iPhone simulator UUID (`NOTES_SIMULATOR_ID`) via `xcodebuildmcp simulator list`.

## 1. Unit Tests (iOS Simulator & Mac Catalyst)

Run the full `SpitiTests` suite (covers `EmbeddedWidgetModel`, `TodoLinkModel`, `TodosModel` path/property filters, `WorkspaceIndex`, and navigation state):

```sh
xcodebuildmcp simulator test \
  --project-path apps/ios/Spiti.xcodeproj \
  --scheme Spiti \
  --simulator-id "$NOTES_SIMULATOR_ID" \
  --derived-data-path build/spec015-tests
```

Verify Mac Catalyst compiles and passes unit tests:

```sh
xcodebuild test \
  -project apps/ios/Spiti.xcodeproj \
  -scheme Spiti \
  -destination 'platform=macOS,variant=Mac Catalyst' \
  -derivedDataPath build/spec015-catalyst
```

## 2. Simulator UI Review & Accessibility Audit

Run `SpitiUIReview` in **Light / Standard** and **Dark / Accessibility-XXXL** on compact iPhone simulator:

```sh
xcodebuildmcp simulator test \
  --project-path apps/ios/Spiti.xcodeproj \
  --scheme SpitiUIReview \
  --simulator-id "$NOTES_SIMULATOR_ID" \
  --derived-data-path build/spec015-ui-review
```

Then switch to Dark Mode + `accessibility-extra-extra-extra-large`, re-run `SpitiUIReview`, inspect exported screenshots, and restore standard text size (`large`) and Light Mode.

## 3. End-to-End Scenarios to Verify Visually

1. **Unified Home Tab (iPhone)**:
   - Bottom tab bar has exactly 2 tabs: **Home** and **Contacts** (no separate Notes tab).
   - **Home** opens `/README.md` with **Settings** top-left and **Search**, `[...]`, `[+]` top-right.
   - Tapping a note inside a ```` ```pinned ```` or ```` ```recent ```` widget opens the note within **Home**'s navigation stack; tapping Back returns directly to **Home** (zero tab switch).
2. **Embedded Markdown Widgets**:
   - ```` ```pinned ```` and ```` ```recent ```` render live interactive cards inline inside `/README.md` (and inside a nested folder page with `path:` scoping).
   - Tapping the widget's edit button reveals the raw fenced Markdown text; moving focus away restores the live rendered widget.
   - Root directory cards do not duplicate files when `/README.md` includes a ```` ```recent ```` widget.
3. **Special `[[todo:...]]` Links**:
   - `[[todo:|Open TODO view]]` renders cleanly as `Open TODO view` and opens unfiltered **Todos**.
   - `[[todo:path=^/projects/project1,status=blocked|Blocked TODO items]]` renders as `Blocked TODO items`, opens **Todos** titled `Blocked TODO items` showing only matching blocked project1 tasks, displays removable active filter pills, preserves filters when drilling into a source page and tapping Back, and returns to the originating page on the second Back tap.
4. **Insert Helper & Upgraded Workspace Continuity**:
   - `[...]` → **Insert** offers **Pinned Widget**, **Recent Widget**, **Due Widget**, and **Todos Link**.
   - Opening **Search** with an empty query includes a quick **Todos** shortcut with open count.
5. **iPad / Mac Catalyst Sidebar**:
   - Top sidebar section has only **Home** and **Contacts** directly above the workspace tree; `⌘1` selects **Home**, `⌘2` selects **Contacts**.
