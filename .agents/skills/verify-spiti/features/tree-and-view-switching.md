# Tree and view switching

Tree and view switching lets a household member navigate nested folders and notes in the sidebar, open notes directly in always-live `SegmentedNoteEditor`, and switch to file-backed Views (`Todos`, `Calendar`, `Contacts`, `Kanban`) without stalling or losing filter state.

## Sub-features

- `sidebar-tree-navigation` builds nested folder/note hierarchies across `.top` (`Home`, `Search`), `.pinned`, and `.notes`, renders continuous vertical guides and icons, handles compact drawer mode, and persists note moves and pins.
- `views-switching` evaluates personal and household file-backed Views (`Todos`, `Calendar`, `Contacts`, `Kanban`) with nested predicates, `@me` / mention filters, sticky todo retention, and sort options.
- `kanban-nested-notes` configures Kanban boards with `Separate`, `Grouped`, or `Hidden` nested-child modes via an Apple-style schematic + segmented picker, renders direct depth-1 children as native `UICollectionViewListCell` rows (capped at 5 with `Show N more`), resolves per-column `childPropertyKey` badges (including `assigned_to` roster names), and moves grouped parent cards without modifying children.
- `linked-note-swipe` offers Unlink when a reference will remain and confirms Delete when the swiped row is the only incoming link.
- `large-workspace-snapshot-isolation` benchmarks navigation against a read-only `sqlite3 .backup` snapshot of a large workspace without ever touching `~/Library/Containers/app.pfer.spiti/`.

## How to get to it (user POV)

- On Mac Catalyst or iPad, click any folder, pinned note, or file-backed View (`Todos`, `Calendar`, `Contacts`) in the left sidebar (`.top`: `Home`, `Search`; `.pinned`; `.notes`), or press `⌘O` / `⇧⌘F` for Quick Open / Search.
- On compact iPhone, tap the leading `sidebar.left` button (or swipe from the leading edge at root) to open the slide-over drawer and choose a note or View.
- Switch between a long prose note (opens directly editable in always-live `SegmentedNoteEditor`) and file-backed Views (`Todos`, `Calendar`, `Contacts`, `Kanban`) in `Pinned` or `Notes`.

- In Search or a View, open **Folder / Path**, select a path, and use **Path Options** beside the summary to limit it to immediate children or enter a maximum depth. Restore **All Levels** from that menu.

## Driving it with verify-spiti.sh

Preconditions:

- `.agents/skills/verify-spiti/scripts/verify-spiti.sh doctor` passes with exit code `0`.
- `build/notes-peer/NotesPeer/Package.swift` is present.
- If testing against a large real workspace database, create an isolated read-only snapshot first — never point any tool at `~/Library/Containers/app.pfer.spiti/`.

- **Create an isolated read-only snapshot (optional, for large-workspace profiling).** Run `.agents/skills/verify-spiti/scripts/verify-spiti.sh snapshot-db /path/to/source/workspace.sqlite`. The command writes a read-only `sqlite3 .backup` copy to `/tmp/verify-spiti-scratch-db-<timestamp>/workspace.sqlite` and refuses any destination inside `~/Library/Containers/app.pfer.spiti/`.
- **Run tree and Views suite.** Run `.agents/skills/verify-spiti/scripts/verify-spiti.sh drive tree-and-view-switching --platform ios --config Debug`. All `WorkspaceSidebarTreeTests`, `ViewsTests`, `KanbanTests`, `TodosTests`, and `CalendarTests` pass (`tests_failed: 0`).
- **Drive the pinned sidebar on Mac.** On an unlocked Mac with Accessibility access and two minutes of keyboard and mouse inactivity, run `.agents/skills/verify-spiti/scripts/verify-spiti.sh drive pinned-sidebar`. The driver clicks the pinned project, opens its link to Personal Notes, checks that the full tree returns, and clicks Back. It opens the nested editor toolbar note and Settings through the visible sidebar. Inspect `report.json` and screenshots in the evidence directory.
- **Check the regular-width sidebar on iPad.** On an iPad simulator, use the `SpitiUIReview` tests `testFollowingLinkOutsidePinnedProjectRestoresWorkspaceTree` and `testPinnedHoistHeaderElidedBreadcrumbsAndTopSettings`. They exercise the sidebar with taps.
- **Verify interactive UI navigation (optional simulator UI pass).** Run `tools/xcode-verify test -project apps/ios/Spiti.xcodeproj -scheme SpitiUIReview -configuration Debug -destination "platform=iOS Simulator,id=<SIM_ID>" -only-testing:SpitiUIReviewTests/BlockWorkspaceWorkflowTests` with `SPITI_UI_REVIEW_ID=$(uuidgen)` and export screenshots from `.xcresult` into `/tmp/verify-spiti-evidence/`.
- **Verify path depth disclosure.** Run the same UI review with `-only-testing:SpitiUIReviewTests/BlockWorkspaceWorkflowTests/testSearchPathDepthIsDisclosedAfterSelectingPath`. Check the screenshots before selection, with Path Options open, and with an active limit.
- **Verify linked-note swipes.** Run the iPhone UI review with `-only-testing:SpitiUIReviewTests/BlockWorkspaceWorkflowTests/testLinkedBulletSwipeUnlinksSharedNoteAndDeletesSoleReference`. Check the Unlink and Delete labels, cancellation, and the remaining rows in the result bundle. Run the notes-peer history tests for a reference added before confirmation.
- **Inspect proof artifacts and clean up.** Read `/tmp/verify-spiti-evidence/<timestamp>-tree-and-view-switching/summary.json`, run `.agents/skills/verify-spiti/scripts/verify-spiti.sh cleanup` (which removes `/tmp/verify-spiti-dd` and `/tmp/verify-spiti-scratch-db-*`), and verify the evidence directory still exists.

## Gotchas

- Never open `~/Library/Containers/app.pfer.spiti/` directly with `sqlite3` in read-write mode or launch a test app against it; WAL files can corrupt or lock the user's live household workspace. Always use `verify-spiti.sh snapshot-db`.
- Notes open directly editable in always-live mode; tapping a prose paragraph places the caret immediately.
- Folder reconciliation runs through the workspace store’s async coalescer. The `no-sync-reconcile-on-main` guardrail checks for direct synchronous calls.
