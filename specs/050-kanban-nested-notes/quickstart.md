# Quickstart: Validating Kanban Nested Child Notes

## Prerequisites

- Repository checked out on branch `050-kanban-nested-notes`
- Xcode 26+ with iOS Simulator runtime installed

## Automated Checks

1. Run iOS guardrails:
   ```sh
   python3 apps/ios/scripts/check-ios-guardrails.py
   ```
2. Run `KanbanTests` (unit + Codable + UIKit hierarchy tests):
   ```sh
   xcodebuild test -project apps/ios/Spiti.xcodeproj -scheme Spiti \
     -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
     -only-testing:SpitiTests/KanbanTests
   ```
3. Verify backend search-engine Swift build & tests (which share `SavedViewModels.swift` and `SavedViewEvaluator.swift`):
   ```sh
   apps/backend/scripts/build-search-engine.sh
   ```

## Manual / Simulator Verification

1. Create a Kanban view matching `path` starts with `work` and `status` is set, with columns `Column 1` (`status: column1`), `Column 2` (`status: column2`), `Column 3` (`status: column3`).
2. Add notes: `work/feature1.md` (`status: column1`), `work/feature1/task1.md` (`status: column1`), `work/feature1/task1/subitem1.md` (`status: column3`), `work/feature1/task2.md` (`status: column2`), `work/feature1/task3.md` (no status).
3. Open Kanban Columns settings and inspect the 3-tile schematic `Nested Notes` picker in Light and Dark mode.
4. Switch between `Separate`, `Hidden`, and `Grouped`:
   - `Separate`: 4 cards across columns (`task3` absent).
   - `Hidden`: 1 card (`feature1`) in `Column 1`.
   - `Grouped`: 1 card (`feature1`) in `Column 1` with `task1` and `task2` attached at the bottom (`subitem1` hidden, `task3` absent).
5. Configure `Column 1` `Child Row Property` = `status` and `Column 3` `Child Row Property` = `phase`.
6. Move `feature1` to `Column 3`: confirm `feature1` moves with `task1` and `task2` attached, `task1`/`task2` still have `status: column1`/`column2`, and their badges switch to their `phase` values.
7. Tap `task1` row and confirm `work/feature1/task1.md` opens directly.
