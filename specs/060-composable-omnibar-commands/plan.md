# Implementation Plan: Composable Omnibar Primitive (`060-composable-omnibar-commands`)

## Constitution & Architecture Alignment

- **Household Control & Privacy:** Context snapshots capture only the active note path and current editor selection when the user explicitly invokes the Omnibar or a bound hotkey; no background scraping or logging of selection text.
- **Clear Ownership & Zero Dual Paths:** One unified `PluginLauncherCommand` parameter contract in `SpitiPluginKit`, one `LauncherCommandComposition` state machine in `LauncherView`/`LauncherModel`, and one canonical `CommandTarget` identity shared by `LauncherPinStore`, `LauncherHistoryStore`, and `KeymapStore`. Obsolete `acceptsPathInput`, `PluginLauncherPrompt`, `PluginCommandOutcome`, and `LauncherCommandPrompt` are deleted in the same wave.

## Module & Type Design

### 1. `apps/ios/SpitiPluginKit/Sources/SpitiPluginKit/SpitiPlugin.swift`
- Add:
  - `public struct PluginCommandParameter: Identifiable, Hashable, Codable, Sendable` (`id: String`, `placeholder: String`, `kind: Kind` where `Kind` is `.entity` | `.path` | `.text`)
  - `public struct PluginCommandCompletion: Identifiable, Hashable, Sendable` (`id: String`, `title: String`, `subtitle: String?`, `systemImage: String?`, `badge: String?`)
  - `public struct PluginCommandInvocation: Sendable` (`logicalPath: String?`, `selection: PluginEditorSelection?`, `boundArguments: [String: String]`)
- Update `PluginLauncherCommand`:
  - Remove `acceptsPathInput`, `PluginLauncherPrompt`, and `PluginCommandOutcome`.
  - Add `parameterSummary: String? = nil`, `parameters: [PluginCommandParameter] = []`, and `perform: @MainActor (_ invocation: PluginCommandInvocation, _ disposition: PluginOpenDisposition?) -> Void`.
- Extend `PluginLauncherCommandProviding` with default implementations:
  - `func completeLauncherArgument(commandID: String, parameterID: String, query: String, boundArguments: [String: String], context: any PluginHostContext) async -> [PluginCommandCompletion]`
  - `func dynamicParameters(for commandID: String, boundArguments: [String: String], context: any PluginHostContext) -> [PluginCommandParameter]` (appends trailing inline `.text` or `.entity` slots dynamically once earlier slots like `action` are chosen, e.g., `{ask:...}` questions)
  - `func displayTitle(for commandID: String, parameterID: String, value: String, context: any PluginHostContext) -> String?`

### 2. `apps/ios/Spiti/CommandTarget.swift`
- Add `case parameterizedCommand(id: String, boundArguments: [String: String])` and canonical factory `CommandTarget.command(id:boundArguments:)` that collapses empty `boundArguments` to `.command(id:)`.
- Canonical `storageID` sorts keys deterministically (`cmd:<id>?k1=v1&k2=v2`, percent-encoded) so `Hashable`, `Codable`, `LauncherPinStore`, `LauncherHistoryStore`, and `KeymapStore` stay deterministic with zero display labels in identity.
- Delete `LauncherCommandPrompt`; add `LauncherCommandComposition` (`targetCommandID`, `title`, `parameterSummary`, `parameters`, `contextSnapshot`, `boundArguments`, `activeParameterIndex`).
- Replace `LauncherPresentationState.commandPrompt` with `composition: LauncherCommandComposition?`.

### 3. `apps/ios/Spiti/Plugins/SpitiPluginHost.swift` & `WorkspaceViews.swift`
- Snapshot active pane's `logicalPath` and `editor.activeSelection()` into `PluginCommandInvocation` when opening the Omnibar or invoking a bound `CommandTarget.parameterizedCommand` hotkey/pin.
- Bridge `completeLauncherArgument(...)` and `displayTitle(...)` through `SpitiPluginHost` by canonical plugin command ID.
- Migrate all existing `PluginLauncherCommand` callers (`MosaicoUIPlugin`, `TerminalUIPlugin`, `PadUIPlugin`) to the new `perform(invocation:disposition:)` signature (converting any `acceptsPathInput: true` command to `parameters: [PluginCommandParameter(id: "path", placeholder: "path", kind: .path)]`).

### 4. `apps/ios/Spiti/LauncherModel.swift` & `LauncherView.swift`
- Parse `parameterSummary` (`"Send {action} to {agent}"`) into ordered static text and parameter pill tokens.
- Render leading dynamic context badge (`[Note Title]`) in `searchHeader` using `Color(uiColor: .secondarySystemFill)` distinct from active/bound argument pills.
- While `composition != nil`:
  - `resultsList` (`SwiftUI.List`) displays async plugin completions (or `ContentUnavailableView` when empty) for the active `.entity` slot, or path-resolution confirmation for `.path` slots, or Ready-to-Run + Pin/Hotkey rows when all slots are bound.
  - `Tab` completes/advances to the next slot; `Enter` completes an unbound slot or executes when all slots are bound; `Backspace` on empty query clears/steps back; `⌘⇧P` pins `CommandTarget.command(id:boundArguments:)`; `⌘K` records a hotkey for it.
- Preserve decoded `LauncherPinStore`/`LauncherHistoryStore` and row icon caches so keystroke latency stays fast.

## Native UI Component Commitments

| Surface | Native Platform Class | Runtime UIKit Hierarchy Test (`apps/ios/SpitiTests/LauncherTests.swift`) |
| --- | --- | --- |
| Omnibar composition header (context badge + inline pills + `QuickOpenTextField`) | `SwiftUI.HStack` + `SwiftUI.Button` pills + `UITextField` (`QuickOpenTextField`) inside `LauncherView` | `testLauncherCompositionHeaderMountsNativeTextFieldAndPillButtons` mounts `LauncherView` in `UIHostingController` and asserts `UITextField` and pill `UIButton` controls exist in live view hierarchy. |
| Scoped plugin completion list & empty state | `SwiftUI.List` (`.listStyle(.plain)`) + `SwiftUI.Button` rows + `SwiftUI.ContentUnavailableView` | `testLauncherCompositionCompletionListMountsNativeListAndEmptyState` mounts `LauncherView` in `UIHostingController` and asserts `UICollectionView`/`UITableView` when populated and `UIContentUnavailableView` when completions are empty. |
| Footer bar & hotkey recording | Existing `LauncherView.targetFooter` (`HStack` + `SwiftUI.Button` + `HotkeyCaptureView`) | Covered by existing `LauncherTests` + new `testParameterizedCommandPinAndHotkeyPreserveDynamicContext`. |
