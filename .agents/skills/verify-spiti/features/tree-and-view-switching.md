# Tree and view switching

Tree and view switching lets a household member navigate nested folders and notes in the sidebar, read long notes in coalesced Read-mode text views, and switch to Saved Views (`Todos`, `Calendar`, `Contacts`) without stalling or losing filter state.

## Sub-features

- `sidebar-tree-navigation` builds nested folder/note hierarchies, renders continuous vertical guides and icons, handles compact drawer mode, and persists note moves and pins.
- `read-mode-coalesced-textview` coalesces consecutive prose blocks into a single `UITextView` segment on Read mode while splitting cleanly around interactive blocks (checklists, link lists, code cards, tables).
- `saved-views-switching` evaluates personal and household Saved Views (`Todos`, `Calendar`, `Contacts`, `Kanban`) with nested predicates, `@me` / mention filters, sticky todo retention, and sort options.
- `kanban-nested-notes` configures Kanban boards with `Separate`, `Grouped`, or `Hidden` nested-child modes via an Apple-style schematic + segmented picker, renders direct depth-1 children as native `UICollectionViewListCell` rows (capped at 5 with `Show N more`), resolves per-column `childPropertyKey` badges (including `assigned_to` roster names), and moves grouped parent cards without modifying children.
- `large-workspace-snapshot-isolation` benchmarks navigation against a read-only `sqlite3 .backup` snapshot of a large workspace without ever touching `~/Library/Containers/app.pfer.spiti/`.

## How to get to it (user POV)

- On Mac Catalyst or iPad, click any folder, pinned note, or Saved View (`Todos`, `Calendar`, `Contacts`) in the left sidebar (`Home`, `Agent`, `Views`, `Pinned`, `Notes`), or press `⌘K` / `⇧⌘F` for Quick Open / Search.
- On compact iPhone, tap the leading `sidebar.left` button (or swipe from the leading edge at root) to open the slide-over drawer and choose a note or Saved View.
- Switch between a long prose note (opens in `.reading` coalesced mode) and `Todos`, `Calendar`, or `Contacts` under `Views`.

## Driving it with verify-spiti.sh

Preconditions:

- `.agents/skills/verify-spiti/scripts/verify-spiti.sh doctor` passes with exit code `0`.
- `build/notes-peer/NotesPeer/Package.swift` is present.
- If testing against a large real workspace database, create an isolated read-only snapshot first — never point any tool at `~/Library/Containers/app.pfer.spiti/`.

- **Create an isolated read-only snapshot (optional, for large-workspace profiling).** Run `.agents/skills/verify-spiti/scripts/verify-spiti.sh snapshot-db /path/to/source/workspace.sqlite`. The command writes a read-only `sqlite3 .backup` copy to `/tmp/verify-spiti-scratch-db-<timestamp>/workspace.sqlite` and refuses any destination inside `~/Library/Containers/app.pfer.spiti/`.
- **Run tree, Read-mode coalescing, and Saved Views suite.** Run `.agents/skills/verify-spiti/scripts/verify-spiti.sh drive tree-and-view-switching --platform ios --config Debug`. All `WorkspaceSidebarTreeTests`, `MarkdownReadParserTests/testMacCoalescingCombinesConsecutiveProseAndSplitsAroundInteractiveBlocks`, `SavedViewsTests`, `KanbanTests`, `TodosTests`, and `CalendarTests` pass (`tests_failed: 0`).
- **Verify interactive UI navigation (optional simulator UI pass).** Run `xcodebuild test -project apps/ios/Spiti.xcodeproj -scheme SpitiUIReview -configuration Debug -derivedDataPath /tmp/verify-spiti-dd -destination "platform=iOS Simulator,id=<SIM_ID>" -only-testing:SpitiUIReviewTests/BlockWorkspaceWorkflowTests` with `SPITI_UI_REVIEW_ID=$(uuidgen)` and export screenshots from `.xcresult` into `/tmp/verify-spiti-evidence/`.
- **Inspect proof artifacts and clean up.** Read `/tmp/verify-spiti-evidence/<timestamp>-tree-and-view-switching/summary.json`, run `.agents/skills/verify-spiti/scripts/verify-spiti.sh cleanup` (which removes `/tmp/verify-spiti-dd` and `/tmp/verify-spiti-scratch-db-*`), and verify the evidence directory still exists.

## Gotchas

- Never open `~/Library/Containers/app.pfer.spiti/` directly with `sqlite3` in read-write mode or launch a test app against it; WAL files can corrupt or lock the user's live household workspace. Always use `verify-spiti.sh snapshot-db`.
- Existing unlocked notes always open in `.reading` mode first; do not expect a text caret until the user enters `.editing` via `[...]` → `Edit` or double-tapping the body.
- Synchronous `reconcileFolder()` / `refreshFolder()` calls from live UI paths are forbidden by `check-ios-guardrails.py` (`no-sync-reconcile-on-main`); if view switching regresses, check `guardrails.log` first.
