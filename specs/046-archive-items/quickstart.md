# Quickstart Validation Guide: Archive Items (Recursive Soft-Hide)

**Feature**: `046-archive-items`  
**Date**: 2026-12-15

## Prerequisites

- Repo root: `/Users/pablofernandez/Work/household`
- Xcode / Swift toolchain with iOS 26 Simulator available (`xcodebuildmcp simulator list`)
- Guardrails script: `python3 apps/ios/scripts/check-ios-guardrails.py`
- Search engine build script: `apps/backend/scripts/build-search-engine.sh`

## 1. Automated Unit & UI Hierarchy Tests (iOS Simulator)

Run the unit test suite covering frontmatter parsing, recursive inheritance, default exclusion across all surfaces, archive filter modes, and positive runtime UIKit hierarchy tests:

```sh
python3 apps/ios/scripts/check-ios-guardrails.py
xcodebuild test \
  -project apps/ios/Spiti.xcodeproj \
  -scheme Spiti \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:SpitiTests/ArchiveItemsTests \
  -only-testing:SpitiTests/SavedViewEvaluatorTests \
  -only-testing:SpitiTests/WorkspaceIndexTests \
  -only-testing:SpitiTests/MarkdownReadParserTests
```

Expected outcomes:
- `check-ios-guardrails.py` exits `0` with no violations.
- All unit tests pass, verifying:
  - `archived: true` round-trip in `NoteDocument` and root `README.md` guard.
  - Recursive inheritance for both `<dir>/README.md` and `<path>.md` companion folders, sibling prefix safety (`gym.md` vs `gym-2.md`), and ancestor-wins-over-`archived: false`.
  - Default exclusion from Sidebar, Quick Open, Autocomplete, Pinned/Recent/Due-soon, Contacts, Tags, Directory Cards, Markdown read-view link lists, and Saved Views (Notes, Todos, Calendar, Contacts, Kanban).
  - Explicit `include` and `only` archive modes and `(Archived)` title formatting.
  - Positive runtime UIKit hierarchy assertions for `NativeMarkdownLinkListView` trailing swipe actions (`UICollectionView` + `UICollectionViewListCell` + `Archive` & `Remove` `UIContextualAction`), `FilterBuilderPopover` archived picker, and archived note status bar.

## 2. CLI Search Parity Verification (`spiti-search-engine`)

Rebuild the Swift search evaluator and run CLI search tests:

```sh
apps/backend/scripts/build-search-engine.sh
swift test --package-path apps/backend/search-engine
python3 apps/backend/tests/search_cli.py
```

Expected outcomes:
- Default `spiti search --text ...` excludes archived notes and descendants of archived folders.
- `{"archived":"include"}` returns both active and archived notes (archived entries marked `isArchived: true` with `(Archived)` title).
- `{"archived":"only"}` returns only archived notes/todos/calendar items.

## 3. End-to-End Simulator UI Walkthrough (Synthetic Data)

1. Launch Spiti+ on an iOS 26 simulator with synthetic workspace data containing a `Projects` note linking to `projects/gym/README.md` (with nested child notes, open todo, calendar date, and hashtag).
2. Open `Projects` in read view and swipe left on `Temporary Training & Gym Space`:
   - Verify both `Archive` (`archivebox`) and `Remove` (`trash`) appear.
   - Tap `Archive` → row disappears immediately from `Projects` read view.
3. Switch `Projects` to edit mode:
   - Verify the hand-written Markdown link line is still intact in source.
4. Check Sidebar, Search, Todos, Calendar, Quick Open:
   - Verify the project and all nested children/tasks/dates are hidden.
5. Open Search → Filter → set Archived to `Include` (and `Only`):
   - Verify the archived project and nested children appear with `(Archived)` on their titles.
   - Tap a nested child → verify `(Archived)` title and `Open <Parent>` ancestor button.
   - Tap the archived project → tap `Unarchive` → verify the project and all children return to `Projects`, Sidebar, Search, Todos, and Calendar.
6. Verify light/dark mode and Accessibility Dynamic Type (`accessibility-extra-extra-extra-large`) screenshots per `apps/ios/DESIGN.md`.
