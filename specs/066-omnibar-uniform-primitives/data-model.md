# Data Model: Uniform Omnibar Primitives & Legacy Cleanup (`066-omnibar-uniform-primitives`)

## 1. Pure Schema & Placement Primitives (`SpitiPluginKit`)

### `OpenDisposition` (generated from `schema/placement_vocabulary.json`)
Generated into `SpitiPluginKit` (`PlacementVocabulary.generated.swift`), `crates/notes-peer` (`placement_vocabulary.generated.rs`), and Android `core-domain` (`PlacementVocabulary.generated.kt`) by `tools/gen_placement_vocabulary.py` (drift-checked in guardrails) — zero hand-synced parallel enums or string literals:
- `currentPane = "current"`
- `newTab = "new-tab"`
- `backgroundTab = "background-tab"`
- `splitRight = "split-right"`
- `splitLeft = "split-left"`
- `splitDown = "split-down"`
- `splitUp = "split-up"`
- `newWindow = "new-window"`
- `externalApp = "external"`

### `SplitPaneSize`
Pure value type:
- `.fraction(Double)` (`0 < v < 1`)
- `.pixels(Double)` (`v > 0`)
- `presets`: `25%`, `33%`, `50%`, `67%`, `75%`
- `parse(_ raw: String?) -> SplitPaneSize?`, `wireValue: String`, `shortLabel: String`

### `PanePlacement`
```swift
public struct PanePlacement: Equatable, Hashable, Codable, Sendable {
    public let disposition: OpenDisposition
    public let splitSize: SplitPaneSize?
}
```
Validation: `splitSize` is meaningful only when `disposition` is one of `splitRight`, `splitLeft`, `splitDown`, `splitUp`; ignored/omitted otherwise.

### `OpenTargetCapabilities`
```swift
public struct OpenTargetCapabilities: Equatable, Hashable, Sendable {
    public let defaultDisposition: OpenDisposition
    public let supported: Set<OpenDisposition>
    public init?(from parameters: [CommandParameter])
}
```

### `CommandParameterID` & `CommandParameter`
- Canonical cross-platform wire keys (generated from `schema/placement_vocabulary.json` into Swift, Rust, and Kotlin):
  - `CommandParameterID.disposition = "disposition"`
  - `CommandParameterID.splitSize = "split-size"`
- `CommandParameter` (renamed from `PluginCommandParameter`):
  - `id: String`
  - `placeholder: String`
  - `kind: Kind` (`.entity`, `.path`, `.text`)
  - `semanticType: CommandSemanticType` (includes `.disposition`, `.splitSize`)
  - `isOptional: Bool`
  - `defaultValue: CommandValue?`
  - `allowedValues: [CommandValue]?`
  - `implicitInput: ImplicitInput?`
  - `reuse: Reuse?`
  - `definesDynamicParameters: Bool?`
  - `completionDependencyIDs: [String]` (default `[]`; explicit parameter IDs whose values may influence this parameter's completions)
  - `acceptsFreeformPath: Bool?`
- Extension `[CommandParameter].resolvePlacement(from arguments: [String: CommandValue]) -> PanePlacement?` reads `CommandParameterID.disposition` and `CommandParameterID.splitSize` uniformly.

### `ParameterTypeRegistry` (pure, `Sendable`)
- Registers `ParameterTypeProvider` by `CommandSemanticType`:
  - `.disposition`: completions from `parameter.allowedValues` (marking `parameter.defaultValue` as `"Default"`); dynamic parameters emit `CommandParameter(id: CommandParameterID.splitSize, placeholder: "Width" | "Height", kind: .entity, semanticType: .splitSize, isOptional: true)` for split values, `[]` otherwise.
  - `.splitSize`: completions from `SplitPaneSize.presets` + parsed `SplitPaneSize.parse(query)`.
- Single schema resolver & provenance-aware mutator:
  - `DynamicParameterGroup`: `{ parentParameterID: String, parameters: [CommandParameter] }` returned per-selector by `PluginLauncherCommandProviding.dynamicParameters(for:selectorParameterID:selectorValue:)` (keyed by `(workspaceID, pluginID, commandID, selectorParameterID, selectorValue)` across discovery, `StepParameterEditor`, pipeline validation, and execution).
  - `completeLauncherArgument(for:parameterID:query:dependencyValues:)` receives **only** declared `completionDependencyIDs` values, keyed by `(workspaceID, pluginID, commandID, parameterID, query, projectedDependencyValues)` across editing and execution.
  - `ParameterProvenance`: `.base` | `.typeDynamic(parentID: String)` (Layer 1) | `.pluginDynamic(parentID: String)` (Layer 2).
  - `ResolvedCommandParameter`: `{ parameter: CommandParameter, provenance: ParameterProvenance }`.
  - `ResolvedParameterSchema`: `{ entries: [ResolvedCommandParameter] }` (with `parameters: [CommandParameter]` projection and `provenance(for id: String) -> ParameterProvenance?`).
  - `ParameterTypeRegistry.resolveSchema(base: [CommandParameter], boundArguments: [String: CommandValue], pluginDynamic: [DynamicParameterGroup]) -> ResolvedParameterSchema`:
    - Inserts Layer-1 `.typeDynamic(parentID:)` parameters immediately after their parent parameter and appends Layer-2 `.pluginDynamic(parentID:)` parameters.
    - Deduplicates by `id` with strict precedence (`.base` > `.typeDynamic` > `.pluginDynamic`), recording the **winning** `ParameterProvenance` for each `id` (colliding losers are discarded and never acquire ownership of that `id`).
  - `ParameterTypeRegistry.prunedParameterIDs(afterMutating parameterID: String, previousSchema: ResolvedParameterSchema, nextSchema: ResolvedParameterSchema) -> Set<String>` and binding-agnostic generic `ParameterTypeRegistry.mutateBinding<Value>(bindings: [String: Value], set value: Value?, for parameterID: String, previousSchema: ResolvedParameterSchema, nextSchema: ResolvedParameterSchema) -> [String: Value]`:
    - Pure and binding-agnostic inside `SpitiPluginKit` (zero dependency on app-level `CommandStepArgument`); app callers (`CommandPipelineStep`, `StepParameterEditor`, `PathPinnedCommandsSettingsView`) instantiate `Value = CommandStepArgument` or `Value = CommandValue` at the app boundary.
    - Derives pruning strictly from **effective ownership**: removes only bindings whose winning provenance in `previousSchema` was `.typeDynamic(parentID: parameterID)` or `.pluginDynamic(parentID: parameterID)` and that are no longer effectively owned by `parameterID` in `nextSchema`. A colliding plugin declaration that lost resolution to `.base` or `.typeDynamic` never owns that `id`, so mutating the plugin selector can never delete a base or Layer-1 binding.
  - Consumed uniformly by discovery, pipeline validation, Omnibar editors (`StepParameterEditor`), execution (`WorkspaceCommandDispatch.swift:38-58`), and pin settings (`PathPinnedCommandsSettingsView.swift:331-367`).

## 2. Unified Command & Pipeline Engine (`apps/ios/Spiti`)

### `CommandTarget` (4 cases; `.path` and `.scopedCommand` deleted)
- `.command(id: String)`
- `.parameterizedCommand(id: String, boundArguments: [String: CommandValue])`
- `.launcherPreset(id: UUID)`
- `.pipeline(id: UUID)`

Invariant: empty `boundArguments` collapses to `.command(id:)`; pinned/bound paths use `.parameterizedCommand(id: CommandID.openURI, boundArguments: ["uri": .string(path)])`; path-scoped actions use `.parameterizedCommand(id: ..., boundArguments: ["path": .string(path)])` or `["directory": .string(path)]`.

### `StepParameterEditor`
Shared parameter editing and dependency-scoped refresh/completion primitive owned by `LauncherCommandOptionsSession`, `LauncherPipelineComposition`, and `PathPinnedCommandsSettingsView` (leaving `PathPinnedCommandsSettingsView` responsible strictly for presentation and calling `WorkspaceSyncCoordinator.setSharedPathPinnedCommands` for persistence):
- Holds `commandID`, `baseParameters`, `boundArguments: [String: CommandStepArgument]`, `layer2DynamicParameters: [DynamicParameterGroup]`, and cached per-parameter completions.
- Computed `resolvedSchema: ResolvedParameterSchema` via `ParameterTypeRegistry.resolveSchema(...)` (and `resolvedParameters` projected from `resolvedSchema.parameters`).
- Mutation `setBinding(_:for:)` delegates directly to `ParameterTypeRegistry.mutateBinding(...)` using `previousSchema` and `nextSchema` so pruning is driven purely by effective provenance ownership and sibling layers or colliding higher-precedence parameters are never clobbered.
- Dependency-scoped bounded refresh & explicit retirement: dynamic-group caches/requests key on `(workspaceID, pluginID, commandID, selectorParameterID, selectorValue)` and completion caches/requests key on `(workspaceID, pluginID, commandID, parameterID, query, projectedDependencyValues)`. Mutations outside projected dependencies (such as `disposition` or `split-size`) resolve Layer-1 schema & completions synchronously via `ParameterTypeRegistry` and reuse cached Layer-2 plugin results with zero provider calls. Mutations to declared selectors/dependencies submit replaceable refreshes through a dedicated per-stream `ParameterRefreshCoalescer`: pending work is keyed by `(editorSessionID, stepID, outputKey)` (preserving `LauncherCompositionSession` session + step identity, where `outputKey` is `.dynamicGroup(selectorParameterID)` | `.completions(parameterID)`) bound to a monotonic `ownerToken` so only superseded requests for the same step and output coalesce (repeated commands in separate pipeline steps and separate live windows never overwrite each other), while backend admission is bounded by a fixed per-`(workspaceID, pluginID)` concurrency pool backed by end-to-end provider cancellation (`CancellationFlag` propagated through `PluginProviderFFI` into Rust handlers) plus a bounded backend deadline (keeping independent live windows, committed mutations, and `pollVirtualDelta` long waits isolated). Editor dismissal, `LauncherCompositionSession.reset()`, workspace switch, window close, or workspace teardown explicitly retires the stream—evicting pending work, detaching the UI caller immediately, cancelling both schema-refresh and save-validation `Task`s, triggering the provider `CancellationFlag`, and invalidating `ownerToken` so the underlying backend call terminates promptly and releases its permit without starving live windows.
- `makeSavedPipeline(title:)` emits a canonical `CommandPipeline` (no side-channel `disposition`).

### State Transitions (`LauncherCommandOptionsTier` & `LauncherPresentationState`)
- `LauncherCommandOptionsTier`: `.root` ↔ `.parameter(String)` | `.saveTitle`.
- `LauncherPresentationState.defaultParameterOverrides: [CommandSemanticType: CommandValue]` (replaces `lockedDisposition`):
  - `⌘T` sets `[.disposition: .string("new-tab")]`.
  - Applied on submit/options open iff the target command declares a parameter with that `semanticType` and `allowedValues` (if non-nil) contains the value.
  - `popTopContext` clears `defaultParameterOverrides` when at top level.

### `LauncherDispatchOutcome`
```swift
enum LauncherDispatchOutcome: Equatable, Sendable {
    case dismiss
    case keepOpen(feedback: String?)
    case present(LauncherPresentationState)
}
```
Single return contract for `LauncherView.onDispatch`.

## 3. Deep-Link Models (`crates/notes-peer/src/workspace_url.rs` → UniFFI → `SpitiDeepLink.swift` & `core-peer/SpitiDeepLinkNativeCodec.kt`)

One single codec in `crates/notes-peer/src/workspace_url.rs` (exported via UniFFI to Swift `SpitiDeepLink.swift` and Android `apps/android/core-peer/SpitiDeepLinkNativeCodec.kt` behind a pure JVM `core-domain` interface) owns canonical `spiti://` note and folder URL parsing/formatting (using the generated `placement_vocabulary::OpenDisposition`, `SplitPaneSize`, and parameter IDs) with uniqueness scopes that match each workspace kind—never leaking registry-scoped local storage IDs or raw internal group UUID representations onto the consumer side of the codec:
- **Synced groups (`SpitiNoteDeepLink`):** Decoded as an opaque `SpitiWorkspaceAddress.opaque(String)` value passed unchanged to the workspace owner (`GroupRegistry`), which resolves it strictly by immutable group identity behind the codec/registry boundary.
- **Default unnamed local workspace (`SpitiNoteDeepLink`):** `"local"` (`SpitiWorkspaceAddress.defaultLocal`), matching strictly the single default local workspace—never a contextual fallback to another focused/active workspace.
- **Separately addressable local-folder workspaces (`SpitiFolderDeepLink`):** Canonical `spiti://folder?path=<canonical-folder-path>&file=<logical-path>[&create=1][&disposition=<kebab>][&split-size=<wireValue>]`, identifying the exact local folder on disk without exposing internal registry-scoped storage IDs (`WorkspacePool.swift:1212-1236`, `local_workspaces.rs:91-105`).

Resolution passes the opaque `SpitiWorkspaceAddress` unchanged to the workspace owner (for `SpitiNoteDeepLink`) or resolves by canonical folder path (for `SpitiFolderDeepLink`)—never by mutable display name and never falling back to another workspace when the target is missing/unlinked (returning an exact `.unavailable` / `.failed` result). Verified by unit tests covering: (a) two distinct local-folder workspaces with identical logical paths round-tripping strictly to their own folders via `SpitiFolderDeepLink`, and (b) cross-registry collision / unlinked workspace returning unavailable.

### `SpitiNoteDeepLink` (in new `apps/ios/Spiti/SpitiDeepLink.swift`, extracted out of `AppleCalendarMirror.swift`)
- `workspaceAddress: SpitiWorkspaceAddress` (`.opaque(String)` | `.defaultLocal` — opaque on the consumer side; raw group identity stays behind the codec/workspace-owner boundary)
- `path: String` (logical path without `.md`)
- `itemID: String?`
- `placement: PanePlacement?`
- Canonical URL: `spiti://<opaque-workspace-host>/<logical-path>?disposition=<kebab>&split-size=<wireValue>`

### `SpitiFolderDeepLink` (in `apps/ios/Spiti/SpitiDeepLink.swift`)
- `path: String`, `file: String?`, `createIfMissing: Bool`, `placement: PanePlacement?`
- Canonical URL: `spiti://folder?path=...&file=...&create=1&disposition=<kebab>&split-size=<wireValue>`

### Typed URI Relocation (`WorkspaceURINavigation.swift`)
- `relocateCommandURIArgument(_:workspaceAddress:relocation:)` and `isMissingWorkspaceURIArgument(_:workspaceAddress:existingPaths:)` operate strictly on typed decoded destinations (`WorkspaceURIAddress` / `SpitiNoteDeepLink`) matching `SpitiWorkspaceAddress` through the codec boundary—handling bare local paths, workspace-qualified `spiti://<opaque-workspace-host>/<path>` links matching the active workspace's immutable identity, and passing external URIs through untouched, keeping `KeymapStore` and `CommandTarget` free of ad-hoc URI string parsing.
