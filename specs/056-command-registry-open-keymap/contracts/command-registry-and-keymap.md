# Contracts: Command Registry, Keymap, Router & Plugin Prompt

## 1. `SpitiPluginKit` Cross-Package Contract (Landed on `master` in `943b276c`)
File: `apps/ios/SpitiPluginKit/Sources/SpitiPluginKit/SpitiPlugin.swift`

`PluginLauncherPrompt`, `PluginCommandOutcome` (`.handled` | `.promptLauncher(PluginLauncherPrompt)`), and `PluginLauncherCommand` (including `acceptsPathInput: Bool` and `perform: @MainActor @Sendable (_ input: String?) -> PluginCommandOutcome`) are already defined on `master` and consumed by `MosaicoUIPlugin`.

- `SpitiPluginHost.launcherCommands()` (in `apps/ios/Spiti/Plugins/SpitiPluginHost.swift`) preserves `(pluginID: String, command: PluginLauncherCommand)` so the host builds deterministic `CommandTarget.command(id: "plugin.\(pluginID).\(command.id)")`.

## 2. `KeymapStore` Query & Mutation Contract
File: `apps/ios/Spiti/KeymapStore.swift`

```swift
@MainActor
final class KeymapStore: ObservableObject {
    static let shared: KeymapStore
    @Published private(set) var overrides: [CommandTarget: KeymapOverride]
    @Published private(set) var presets: [LauncherPreset]
    @Published var isRecording: Bool

    func binding(for target: CommandTarget) -> HotkeyBinding?
    func activeBinding(for target: CommandTarget, isLauncherOpen: Bool) -> HotkeyBinding?
    func activeShortcut(for target: CommandTarget, isLauncherOpen: Bool) -> KeyboardShortcut?
    func conflictingTarget(for binding: HotkeyBinding, in scope: KeymapScope, excluding target: CommandTarget) -> CommandTarget?
    func setBinding(_ binding: HotkeyBinding?, for target: CommandTarget, title: String? = nil)
    func replaceBinding(_ binding: HotkeyBinding, for target: CommandTarget, title: String? = nil)
    func savePreset(_ preset: LauncherPreset)
    func deletePreset(id: UUID) // atomically removes preset + override
    var customShortcutEntries: [CustomShortcutEntry] { get } // excludes .menuBar / .viewLocal / .launcher hosts
}
```

## 3. `WorkspaceCommandRouter` Dispatch & Catalog Contract
File: `apps/ios/Spiti/SpitiCommands.swift`

```swift
@MainActor
final class WorkspaceCommandRouter: ObservableObject {
    static let shared: WorkspaceCommandRouter
    @Published private(set) var menuCapabilities: CommandMenuCapabilities
    var activeCatalog: CommandTargetCatalog? { get }

    func register(sceneID: String, dispatcher: WorkspaceCommandDispatcher, capabilities: CommandMenuCapabilities, catalog: CommandTargetCatalog)
    func updateCapabilities(_ capabilities: CommandMenuCapabilities, forSceneID sceneID: String) // publishes only on diff; notifies menu system on isLauncherOpen change
    func unregister(sceneID: String)
    func setAppHandler(_ handler: AppCommandHandler)

    @discardableResult
    func dispatch(_ target: CommandTarget, input: String? = nil) -> CommandDispatchResult
}
```

## 4. `LauncherView` Presentation & Inline Capture Contract
File: `apps/ios/Spiti/LauncherView.swift` + `apps/ios/Spiti/HotkeyCapture.swift`

- `LauncherView` binds `@Binding var presentation: LauncherPresentationState` (no duplicate `@State` for `tab`, `scope`, `query`).
- Pressing `launcher.record-hotkey` (`⌘⇧K` default) on a bindable highlighted `LauncherItem` sets `keymap.isRecording = true`, transfers focus to shared `HotkeyCaptureView`, renders inline capture state + inline `Replace` / `Cancel` conflict buttons (native `.bordered` / `.borderedProminent`), and restores `isFocused = true` to `QuickOpenTextField` on completion, clear (`⌫`), or cancel (`Esc`).
- `FloatingPaletteOverlay` disables `.keyboardShortcut(.cancelAction)` and `.onKeyPress(.escape)` while `keymap.isRecording == true`.
