# Native UI & Runtime Hierarchy Verification Contract (`066-omnibar-uniform-primitives`)

Every iOS and Mac Catalyst UI surface touched by this refactor commits strictly to real native SwiftUI / UIKit platform controls—zero hand-rolled mimics.

| UI Surface | File(s) | Native Platform Component(s) | Mounted UIKit Hierarchy & Runtime Interaction Verification |
| --- | --- | --- | --- |
| Omnibar results list & empty state | `apps/ios/Spiti/LauncherView.swift` | `SwiftUI.List` (`.listStyle(.plain)`), `Button`, `ContentUnavailableView`, `.secondarySystemFill` selection | Assert mounted `UICollectionView` / `UITableView` backing `SwiftUI.List` in `SpitiUIReviewTests`; verify `↩` executes optional-only commands immediately and prompts on unbound required parameters |
| Omnibar search input & Row 1 context/override pills | `apps/ios/Spiti/LauncherSearchHeaderView.swift` | `QuickOpenTextField` (`UITextField` via `UIViewRepresentable`), native `Button` pills | Assert mounted `UITextField` in hierarchy; verify `⌘T` renders `"New Tab"` pill via accessibility label and `⇧Tab` unwinds `defaultParameterOverrides` |
| Omnibar command options surface (3 generic tiers) | `apps/ios/Spiti/LauncherCommandOptionsView.swift` | `SwiftUI.List`, `Button`, `ContentUnavailableView` | Assert mounted `UICollectionView`/`UITableView`; drive `→` on `New Note` → `Target` → `Split Right` → verify `Width` row appears dynamically → switch `Target` to `New Tab` → verify `Width` row disappears and `Execute` is highlighted |
| Omnibar pipeline composition surface | `apps/ios/Spiti/LauncherPipelineCompositionView.swift` | `SwiftUI.List`, `Button`, `ContentUnavailableView` | Assert mounted `UICollectionView`/`UITableView`; verify Layer-1 `disposition` change prunes `split-size` without clearing Layer-2 plugin parameters |
| Kanban column open-target picker | `apps/ios/Spiti/KanbanColumnsEditorSheet.swift` | `SwiftUI.Picker` inside `SwiftUI.Form` / `Section` | Assert mounted `UICollectionView`/`UITableView` backing `Form` and native picker control via accessibility; verify only `KanbanBoardConfig.openTargetCapabilities` options are offered (no `.external`, `.splitLeft`, `.splitUp`) |
| Path pinned commands & modifier settings | `apps/ios/Spiti/PathPinnedCommandsSettingsView.swift`, `apps/ios/Spiti/EditorSettingsView.swift` | `SwiftUI.Form`, `Section`, `List`, `Picker`, `Button` | Assert mounted `UICollectionView`/`UITableView` backing `Form`; verify saving a pinned command persists canonical `"disposition"` and `"split-size"` inside `arguments` |

## Explicit Non-Mimic Guarantees
- No `VStack`/`ForEach`/`Divider` pretending to be a list.
- No custom press-highlight `ButtonStyle` pretending to be a native list cell.
- No custom overlay/material chrome pretending to be a native toolbar, sheet, or navigation bar.
- No `TimelineView(.animation)` polling and no new `@Published` properties on `WorkspaceStore.swift`.
