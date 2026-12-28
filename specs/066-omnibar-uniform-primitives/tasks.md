---

description: "Executable task list for Uniform Omnibar Primitives & Legacy Cleanup (066-omnibar-uniform-primitives)"
---

# Tasks: Uniform Omnibar Primitives & Legacy Cleanup (`066-omnibar-uniform-primitives`)

**Input**: Design documents from `/specs/066-omnibar-uniform-primitives/`
**Prerequisites**: [plan.md](plan.md), [spec.md](spec.md), [research.md](research.md), [data-model.md](data-model.md), [contracts/wire-and-rpc.md](contracts/wire-and-rpc.md), [contracts/native-ui.md](contracts/native-ui.md), [quickstart.md](quickstart.md)

**Tests**: Unit, contract, and runtime UI hierarchy tests explicitly required by `plan.md`, `contracts/native-ui.md`, and `quickstart.md` are included within each story and the verification phase.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependencies on incomplete tasks)
- **[Story]**: User story label (`[US1]`, `[US2]`, `[US3]`) for story phases only

---

## Phase 1: Setup (Single-Source Vocabulary & Codegen)

**Purpose**: Establish the transport-independent placement vocabulary and Kanban open-targets schemas with deterministic code generation and CI guardrail drift checks.

- [X] T001 Create canonical generic placement wire schema (`OpenDisposition` kebab-case wire tokens, `"disposition"` / `"split-size"` parameter IDs, and `SplitPaneSize` bounds/presets/grammar per `data-model.md` `OpenDisposition`, `SplitPaneSize`, and `CommandParameterID`) in `schema/placement_vocabulary.json`
- [X] T002 [P] Create Kanban-owned allowed-placements subset schema (mapping canonical `OpenDisposition` tokens allowed for Kanban card opens, kept separate from generic `placement_vocabulary.json`) in `schema/kanban_open_targets.json`
- [X] T003 Implement deterministic generator emitting `PlacementVocabulary.generated.swift` (`apps/ios/SpitiPluginKit/Sources/SpitiPluginKit/`), `placement_vocabulary.generated.rs` (`crates/notes-peer/src/`), `PlacementVocabulary.generated.kt` (`apps/android/core-domain/.../views/`), `KanbanOpenTargets.generated.swift` (`apps/ios/Spiti/`), and `KanbanOpenTargets.generated.kt` (`apps/android/core-domain/.../views/`), with `--check` mode, in `tools/gen_placement_vocabulary.py`
- [X] T004 Run `python3 tools/gen_placement_vocabulary.py` to generate initial Swift, Rust, and Kotlin artifacts and wire `--check` drift enforcement into `apps/ios/scripts/check-ios-guardrails.py` and `apps/android/scripts/check-android-guardrails.py`

---

## Phase 2: Foundational (Blocking Prerequisites)

**Purpose**: Core `SpitiPluginKit` primitives, policy-free O(1) scene/window readiness infrastructure, and the shared Rust `spiti://` URL codec. **BLOCKS all user stories.**

- [X] T005 Update `CommandSemanticType` (adding `.disposition` and `.splitSize`) in `apps/ios/SpitiPluginKit/Sources/SpitiPluginKit/CommandValue.swift`
- [X] T006 [P] Create `PanePlacement` (`data-model.md` `PanePlacement.disposition`, `PanePlacement.splitSize`) and generic `OpenTargetCapabilities` (`data-model.md` `OpenTargetCapabilities.defaultDisposition`, `OpenTargetCapabilities.supported`) in `apps/ios/SpitiPluginKit/Sources/SpitiPluginKit/PlacementPrimitives.swift`
- [X] T007 [P] Update `CommandParameter` (renamed from `PluginCommandParameter` with `data-model.md` `CommandParameter.{id,placeholder,kind,semanticType,isOptional,defaultValue,allowedValues,implicitInput,reuse,definesDynamicParameters,completionDependencyIDs,acceptsFreeformPath}`), add `DynamicParameterGroup`, update `PluginLauncherCommandProviding.dynamicParameters(for:selectorParameterID:selectorValue:)` and `completeLauncherArgument(for:parameterID:query:dependencyValues:)` with dependency projection, add `[CommandParameter].resolvePlacement(from:)`, and remove `disposition:` from `PluginLauncherCommand.perform(_ invocation:)` in `apps/ios/SpitiPluginKit/Sources/SpitiPluginKit/PluginCommands.swift`
- [X] T008 [P] Update `PluginNavigationTarget` to use `OpenTargetCapabilities` and `PluginNavigationHost.openPluginTarget(_:placement:revealIfOpen:)` / `openPath(_:placement:)` to accept `placement: PanePlacement? = nil` (removing `PluginOpenDisposition` and `PluginDispositionSupport`) in `apps/ios/SpitiPluginKit/Sources/SpitiPluginKit/SpitiPlugin.swift`
- [X] T009 Implement pure `Sendable` `ParameterTypeRegistry` (registering `.disposition` and `.splitSize` providers consuming generated `OpenDisposition`/`SplitPaneSize`, `ParameterProvenance`, `ResolvedCommandParameter`, `ResolvedParameterSchema`, `resolveSchema(base:boundArguments:pluginDynamic:)`, binding-agnostic `prunedParameterIDs(afterMutating:previousSchema:nextSchema:)`, and generic `mutateBinding<Value>` per `data-model.md` `ParameterTypeRegistry`) in `apps/ios/SpitiPluginKit/Sources/SpitiPluginKit/ParameterTypeRegistry.swift`
- [X] T010 [P] Introduce policy-free O(1) `OrderedRecencyIndex<ID>` (dictionary-backed doubly-linked list) replacing `ActiveSceneTracker`'s array and `SceneRegistry.insertionOrder` (`:131-152`), keeping generic `SceneRegistry<Entry>` policy-free with scoped attach/detach/focus/foreground lifecycle signals in `apps/ios/Spiti/ActiveSceneRegistry.swift`
- [X] T011 [P] Extract cohesive `WorkspaceWindowRegistry` (≤300 LOC) owning window registration, O(1) `primaryWindowOrder` and `windowsByLocation` (`OrderedRecencyIndex<UUID>`), bidirectional `windowToScene`/`sceneToWindow` join, and keyed `ReadinessWaiter<WindowReadinessKey, Value>` in `apps/ios/Spiti/WorkspaceWindowRegistry.swift`
- [X] T012 Implement shared value-carrying `ReadinessWaiter<Key, Value>` (with deadline `Task` cancellation on completion/timeout/cancellation), command-routing O(1) projections (`eligibleForegroundScenes`, `eligibleRecencyScenes`, `eligibleScenesByGroup`, `scenesBySession` deleting `SceneRegistry.allEntries` fallback `:628-636`), `NewWindowOpenRequest(requestID:)` correlation, `onSceneDispatcherRegistered(sceneID)`, `updateWorkspaceGroup(forSession:to:)`, prompting-aware dismissal, `AppCommandRegistration.perform` with `activate`, and delete `CommandInvocationInput.disposition` in `apps/ios/Spiti/CommandRouter.swift`
- [X] T013 [P] Implement canonical `spiti://` note and folder URL codec in `crates/notes-peer/src/workspace_url.rs` (consuming generated `placement_vocabulary::OpenDisposition`, `SplitPaneSize`, and parameter IDs; encoding synced groups as opaque immutable workspace hosts, `"local"` for the default unnamed local workspace, and `spiti://folder?path=<canonical-folder-path>&file=<logical-path>` for local folders; deleting display-name/slug resolution and legacy `spiti://note?`/`.md` normalization; exporting via UniFFI)
- [X] T014 Extract `SpitiDeepLink.swift` (≤250 LOC) wrapping `notes-peer` UniFFI deep-link codec with `SpitiWorkspaceAddress` (`.opaque(String)` | `.defaultLocal`), `SpitiNoteDeepLink` (`data-model.md` `SpitiNoteDeepLink.{workspaceAddress,path,itemID,placement}`), and `SpitiFolderDeepLink` (`data-model.md` `SpitiFolderDeepLink.{path,file,createIfMissing,placement}`) in `apps/ios/Spiti/SpitiDeepLink.swift`, shrinking `apps/ios/Spiti/AppleCalendarMirror.swift` below its line ceiling

**Checkpoint**: Foundation ready — `SpitiPluginKit` primitives, O(1) scene/window readiness, and the shared `spiti://` codec are in place; User Stories 1, 2, and 3 can proceed.

---

## Phase 3: User Story 1 — `disposition` and `split-size` behave identically to any other command parameter (Priority: P1) 🎯 MVP

**Goal**: Make `disposition` and `split-size` ordinary typed `CommandParameter`s with uniform prompting, a single 3-tier options UI, unified `StepParameterEditor` across Omnibar options, pipeline composition, and pin settings, and `@TaskLocal` placement propagation into plugins.

**Independent Test**: Highlight `New Note`, `Open`, `Go to Home`, `Switch Group`, and `New Terminal` in the Omnibar: pressing `↩` executes optional-only commands immediately; pressing `→` shows `Execute`, parameters (including `Target`), and `Save as Command`; selecting `Split Right` reveals dynamic `Width` (`split-size`) and switching to `New Tab` prunes `split-size` without clobbering sibling plugin parameters; saving/pinning/hotkeying honors both `disposition` and `split-size` including for `New Terminal`.

### Implementation for User Story 1

- [X] T015 [P] [US1] Reduce `apps/ios/Spiti/OpenDisposition.swift` to presentation helpers re-exporting `SpitiPluginKit.OpenDisposition` (deleting all legacy aliases and dual decoders)
- [X] T016 [US1] Make `apps/ios/Spiti/BuiltInCommandCatalog.swift` the sole authoritative owner of `parameters: [CommandParameter]` for every built-in command (promoting `CommandID.goHome` in place; deleting `explicitDispositionSupport` and duplicate `parameters` on `BuiltInExecutableCommands.Definition`)
- [X] T017 [US1] Project parameters from `BuiltInCommandCatalog` in `apps/ios/Spiti/ExecutableCommand.swift` (zero duplicate parameter declarations; register `workspace.switch-group` and the 7 path actions; delete `width` and `composesInLauncher`)
- [X] T018 [P] [US1] Delete `step.disposition` and route pipeline validation, `.ask`, `promptSlots`, and binding mutation through `ParameterTypeRegistry.resolveSchema` + `mutateBinding` in `apps/ios/Spiti/CommandPipeline.swift`, and delete `SnapshotContext.disposition` in `apps/ios/Spiti/CommandPipelineRunner.swift`
- [X] T019 [P] [US1] Update `apps/ios/Spiti/CommandDiscovery.swift` to use `ParameterTypeRegistry.resolveSchema` (zero duplicate `.app`/`.window` descriptors) and update `apps/ios/Spiti/ParameterizedCommandCatalog.swift` to delegate type-owned completions/expansion to `ParameterTypeRegistry` and expose `semanticType` per parameter
- [X] T020 [US1] Implement `StepParameterEditor` and `ParameterRefreshCoalescer` (per `data-model.md` `StepParameterEditor`: keyed pending work by `(editorSessionID, stepID, outputKey)` with `ownerToken`, per-`(workspaceID, pluginID)` backend concurrency pool with `CancellationFlag` + deadline, explicit stream retirement on dismissal/`reset()`/workspace switch/teardown, and type-owned edits invoking zero plugin provider calls) in `apps/ios/Spiti/StepParameterEditor.swift`
- [X] T021 [P] [US1] Collapse `apps/ios/Spiti/LauncherDrillDownModel.swift` to 3 generic tiers (`data-model.md` `LauncherCommandOptionsTier`: `.root`, `.parameter(String)`, `.saveTitle`) and 5 row kinds, deleting `LauncherDispositionOptionTree`
- [X] T022 [P] [US1] Delete `step.disposition` and delegate to `StepParameterEditor` in `apps/ios/Spiti/LauncherPipelineModel.swift`; delete unstructured schema-refresh and save-validation `Task`s (`:90-147`) in `apps/ios/Spiti/LauncherCompositionSession.swift` (routing schema refresh through `StepParameterEditor` / `ParameterRefreshCoalescer` and cancelling tracked save-validation `Task` + `CancellationFlag` on `reset()`/dismissal)
- [X] T023 [US1] Update `apps/ios/Spiti/WorkspaceCommandDispatcher.swift` to delete `dispatchCommandTargetSync` split, wrap `PluginLauncherCommand.perform` with `@TaskLocal activeCommandPlacement`, and route `WorkspaceCommandDispatch.swift:38-58` through `ParameterTypeRegistry.resolveSchema`; migrate `apps/ios/Spiti/WorkspaceNavigator.swift` and `apps/ios/Spiti/WorkspacePaneTargeting.swift` to `PanePlacement` (deleting `NavigationModifierAction` and `widthSpec:`)
- [X] T024 [P] [US1] Update plugins for the new ABI: pass `placement: nil` in `plugins/terminal/SpitiTerminalPlugin/Sources/SpitiTerminalPlugin/TerminalUIPlugin.swift` to inherit `@TaskLocal PanePlacement`, set `acceptsFreeformPath: false` on existing-note path param in `plugins/pad/SpitiPadPlugin/Sources/SpitiPadPlugin/PadLauncherCommands.swift`, and adapt `dynamicParameters(for:selectorParameterID:selectorValue:)` to return `DynamicParameterGroup` in `plugins/mosaico/SpitiMosaicoPlugin/Sources/SpitiMosaicoPlugin/MosaicoUIPlugin.swift`
- [X] T025 [P] [US1] Delete `KanbanNoteOpenTarget` in `apps/ios/Spiti/KanbanModels.swift` and bind `SwiftUI.Picker` in `apps/ios/Spiti/KanbanColumnsEditorSheet.swift` to `OpenDisposition` filtered by `KanbanBoardConfig.openTargetCapabilities` (backed by generated `KanbanOpenTargets.generated.swift`)
- [X] T026 [US1] Delegate parameter editing, dependency-scoped refresh, and completion loading (`:331-367`) in `apps/ios/Spiti/PathPinnedCommandsSettingsView.swift` to shared `StepParameterEditor` (keeping the view strictly on presentation and calling `WorkspaceSyncCoordinator.setSharedPathPinnedCommands`)

### Tests for User Story 1

- [X] T027 [P] [US1] Add unit tests covering `ParameterTypeRegistry` provenance collision/pruning, optional `.disposition` immediate `↩` execution, `StepParameterEditor` + `ParameterRefreshCoalescer` (zero plugin calls on placement edits, two commands sharing a parameter ID, simultaneous pending selectors & repeated-command steps under pool saturation, `LauncherCompositionSession.reset()`/`CancellationFlag` permit recovery), and `@TaskLocal` placement propagation in `apps/ios/SpitiTests/CommandPipelineTests.swift` and `apps/ios/SpitiTests/LauncherTests.swift`

**Checkpoint**: User Story 1 is independently functional and verifiable (MVP).

---

## Phase 4: User Story 2 — `⌘T` and path-oblivious `Open` without special cases (Priority: P2)

**Goal**: Replace `lockedDisposition` with generic `defaultParameterOverrides`, collapse `LauncherView`'s 5 legacy callbacks into a single async `onDispatch`, unify `CommandTarget` (deleting `.path` / `.scopedCommand`), make `workspace.open-uri` path-oblivious for new note drafts, and make `WorkspacePool` the sole Mac `.app` owner of `workspace.open-uri` and `workspace.open-folder` with typed scene-addressed continuations.

**Independent Test**: Press `⌘T` to verify `defaultParameterOverrides = [.disposition: .string("new-tab")]` renders the `"New Tab"` pill via `ParameterTypeRegistry.displayTitle`, `⇧Tab` clears it, `"new-tab"` applies only to commands whose `.disposition` allows it, `workspace.open-uri` opens a valid non-existent local path as a draft, and pinning/renaming/deleting paths rekeys/prunes `.uri` arguments via `WorkspaceURINavigation`.

### Implementation for User Story 2

- [X] T028 [US2] Unify `CommandTarget` to 4 cases (`data-model.md` `CommandTarget`: `.command`, `.parameterizedCommand`, `.launcherPreset`, `.pipeline`), delete `.path`, `.scopedCommand`, `PreviousCodingKeys`, and `lockedDisposition`, add `LauncherPresentationState.defaultParameterOverrides` (`data-model.md` `LauncherPresentationState.defaultParameterOverrides`), and add `LauncherDispatchOutcome` (`data-model.md` `LauncherDispatchOutcome`) in `apps/ios/Spiti/CommandTarget.swift`
- [X] T029 [P] [US2] Delete `LauncherCommandDescriptor.dispositionSupport`, `LauncherCommand.perform`, and display-name URL synthesis fallback in `apps/ios/Spiti/LauncherModel.swift`; render generic `defaultParameterOverrides` pills via `ParameterTypeRegistry.displayTitle` in `apps/ios/Spiti/LauncherSearchHeaderView.swift`
- [X] T030 [US2] Collapse all 5 legacy callbacks (`onOpenNote`, `onCreateNote`, `onOpenURLAction`, `onRunCommand`, `onRunComposedCommand`) in `apps/ios/Spiti/LauncherView.swift` into one async `onDispatch -> LauncherDispatchOutcome` (preserving `LauncherView`'s existing tested `WorkspaceStore` read/ranking seam untouched)
- [X] T031 [P] [US2] Replace `switch-group-<id>` and 3 closure built-ins and replace `acceptsScopedCreationPath` with `allowsFreeformPath` in `apps/ios/Spiti/WorkspaceCommandCatalog.swift`; delete `switch-group-` prefix check and delegate `.uri` relocation/pruning to `WorkspaceURINavigation` in `apps/ios/Spiti/KeymapStore.swift`
- [X] T032 [US2] Implement typed workspace-aware `relocateCommandURIArgument(_:workspaceAddress:relocation:)` and `isMissingWorkspaceURIArgument(_:workspaceAddress:existingPaths:)` in `apps/ios/Spiti/WorkspaceURINavigation.swift`; update `apps/ios/Spiti/WorkspaceURICommand.swift` to delete `width` & disposition rejection, parse URI + placement ONCE at ingress via `ParameterTypeRegistry.mutateBinding`/`resolveSchema` into typed `(WorkspaceURIAddress, PanePlacement)`, and open valid non-existent local paths via `store.prepareNewNoteDraft(atPath:)`
- [X] T033 [US2] Make `apps/ios/Spiti/WorkspacePool.swift` and `apps/ios/Spiti/WorkspacePoolCommands.swift` the sole Mac `.app` owner of `workspace.open-folder` and Mac `workspace.open-uri`: delegate window lifecycle/readiness to `WorkspaceWindowRegistry` (deleting 50 ms polling loops in `ensurePrimaryWindow` & folder open and shrinking `WorkspacePool.swift` below 1,529 LOC), use typed scene-addressed `WorkspaceCommandDispatcher` continuations (deleting raw `CommandRouter.dispatch` re-entry `:315-322` and pool-wide `pendingDetachedOpen` `:527-537`), apply `NewWindowOpenRequest(requestID:)` to foreground `handleRunCommand` bootstrap (`:182-196`), decouple keyed readiness from `reconcileSyncActivity()` and folder reconciliation (dirty-signal only; Dock driven by `0 ↔ >0` window-presence edge), delete `onOpenOwnedURI` & legacy RPC handlers, and remove duplicate `CommandID.openFolder` + pass `NewWindowOpenRequest(requestID:)` in `apps/ios/Spiti/SpitiAppCommandRegistration.swift`
- [X] T034 [P] [US2] Update `apps/ios/Spiti/GroupRegistry.swift` to resolve opaque `SpitiWorkspaceAddress` strictly by immutable workspace identity behind the registry/codec boundary (returning exact unavailable/failed result on missing target without falling back to another workspace)

### Tests for User Story 2

- [X] T035 [P] [US2] Add unit tests covering `⌘T` `defaultParameterOverrides` pill rendering & `⇧Tab` clearing, path-oblivious `workspace.open-uri` draft creation, `WorkspaceURINavigation` typed relocation/pruning, O(1) `ActiveSceneRegistry` / `CommandRouter` (`syncActiveCapabilities`, active scene losing dispatcher, multi-window session `groupID` rekey, reversed concurrent `New Window` & foreground `run` bootstrap), and `WorkspaceWindowRegistry` / `WorkspacePool` (concurrent folder opens, clean window activation starting zero folder scans, decoupled `reconcileSyncActivity`) in `apps/ios/SpitiTests/KeymapStoreTests.swift`, `apps/ios/SpitiTests/WorkspaceURICommandTests.swift`, and `apps/ios/SpitiTests/LauncherTests.swift`

**Checkpoint**: User Stories 1 and 2 are both independently functional and verified.

---

## Phase 5: User Story 3 — Single wire format & zero legacy across Mac, iOS, Rust CLI, and Android (Priority: P3)

**Goal**: Unify `.settings.json` pins, Kanban View `openTarget`, Mac IPC `"run"` RPC, Rust CLI (`spiti open` / `spiti read` / `spiti run`), and Android deep links/pins/commands onto the single canonical generated wire vocabulary and shared `notes-peer` URL codec with zero runtime legacy decoders.

**Independent Test**: `spiti open --split=right --split-size=33%` routes through `"run"` RPC and `--print-url` emits canonical `spiti://<opaque-workspace-host>/<logical-path>?disposition=split-right&split-size=33%` (which `spiti read` resolves even after a group rename, and rejects unknown addresses); iOS & Android `.settings.json` pins and Kanban Views read/write strictly canonical `OpenDisposition` tokens; two distinct local-folder workspaces with identical logical paths round-trip cleanly via `SpitiFolderDeepLink`.

### Implementation for User Story 3

- [X] T036 [P] [US3] Delete `PinnedOpenDisposition` and `SharedPinnedCommandTarget` in `apps/ios/Spiti/PinnedCommand.swift` (uniform `command_id` + `arguments` only)
- [X] T037 [P] [US3] Delete `navigate`, `open-folder`, `open-uri` RPCs, `RawNavigateParams`, `RawOpenFolderParams`, `RawOpenURIParams`, `RawRunParams.disposition`, and raw `workspace_group_id` UUID (using opaque `workspace_address` resolved at `GroupRegistry`) in `apps/ios/Spiti/MacAppCommandServer.swift`
- [X] T038 [P] [US3] Replace raw `workspace_group_id` UUID on `MacUiRunParams` with opaque `workspace_address` and clean stale `navigate` doc comment in `crates/spiti-host/src/mac_ipc.rs`
- [X] T039 [US3] Add `--split-size <SIZE>` validated via generated `notes_peer::placement_vocabulary::SplitPaneSize` and project CLI disposition flags from `OpenDisposition` in `apps/backend/src/bin/spiti_cli.rs`; route `spiti open` through `"run"` RPC with codec-produced canonical `spiti://` URI as sole destination (omitting `workspace_address`) in `apps/backend/src/bin/spiti_commands/open.rs`; emit opaque `workspace_address` in `apps/backend/src/bin/spiti_commands/run.rs`; route `spiti read` (`:1274-1311`) through `notes_peer::workspace_url` in `apps/backend/src/bin/spiti.rs`
- [X] T040 [P] [US3] Delete `PinnedOpenDisposition`, top-level `path`/`disposition`, and opaque unparseable-entry preservation (`:95-99`) in `apps/android/core-domain/src/main/kotlin/io/f7z/spiti/domain/views/PathPinnedCommands.kt` (uniform `command_id` + `arguments` only)
- [X] T041 [P] [US3] Parse and serialize Kanban `openTarget` strictly via generated `OpenDisposition` validated against generated `KanbanOpenTargets.generated.kt` (deleting raw string passthrough `:538,570-571`) in `apps/android/core-domain/src/main/kotlin/io/f7z/spiti/domain/views/ViewDocument.kt`
- [X] T042 [P] [US3] Refactor `apps/android/core-domain/src/main/kotlin/io/f7z/spiti/domain/invites/NotesInviteLinkParser.kt` to pure JVM domain model + `SpitiDeepLinkCodec` interface (deleting `spiti://note?` and display-name host derivation) and pass immutable workspace identity in `CalendarMirrorProjection.kt` and `CalendarModel.kt`
- [X] T043 [US3] Create UniFFI adapter `apps/android/core-peer/src/main/kotlin/io/f7z/spiti/peer/SpitiDeepLinkNativeCodec.kt` implementing `core-domain`'s `SpitiDeepLinkCodec` and wire `workspace.open-uri`, `workspace.switch-group` (deleting `switch-group-$groupId`), and `SpitiDeepLinkNativeCodec` in `apps/android/app/src/main/kotlin/io/f7z/spiti/ui/{commands,shell}/` and `state/`
- [X] T044 [P] [US3] Add one-off offline conversion script migrating existing `.settings.json` pins and persisted Kanban Views (`current_pane` → `current`, `split_right` → `split-right`, `split_below` → `split-down`, `foreground_tab` → `new-tab`, `background_tab` → `background-tab`, `new_window` → `new-window`) in `tools/migrate_placement_tokens.py`

### Tests for User Story 3

- [X] T045 [P] [US3] Add Rust unit tests for `crates/notes-peer/src/workspace_url.rs` (canonical `?disposition=&split-size=`, opaque workspace host, `"local"`, `spiti://folder?path=...&file=...`, two distinct local folders with identical logical paths, cross-registry unavailable route) and `apps/backend` (`spiti open --split=right --split-size=33%` `"run"` RPC & `--print-url`, `spiti open --print-url` → `spiti read` surviving group rename, unknown address failing)
- [X] T046 [P] [US3] Update Android JVM tests (`PathPinnedCommandsTest`, `NotesInviteLinkParserTest`, `ViewDocumentTest`, `WorkspaceLauncherCommandsTest`) to verify canonical `OpenDisposition` pins, Kanban `openTarget` validation, and `SpitiDeepLinkCodec` *(code updated & Android guardrails passed; `android: not-verified` at runtime due to M1 SSH timeout)*

**Checkpoint**: All three user stories are complete across Swift, Rust, and Android with zero legacy shims.

---

## Phase 6: Polish & Cross-Cutting Verification

**Purpose**: Project regeneration, static guardrails, native UI hierarchy assertions, and full cross-platform test suites from `quickstart.md`.

- [X] T047 Regenerate Xcode project via `xcodegen generate --spec apps/ios/project.yml` after adding `PlacementVocabulary.generated.swift`, `PlacementPrimitives.swift`, `ParameterTypeRegistry.swift`, `StepParameterEditor.swift`, `SpitiDeepLink.swift`, `WorkspaceWindowRegistry.swift`, and `KanbanOpenTargets.generated.swift`
- [X] T048 [P] Add `SpitiUIReviewTests` mounted UIKit hierarchy and interaction assertions covering every row of `contracts/native-ui.md` (`LauncherView` `SwiftUI.List` backing `UICollectionView`/`UITableView`, `QuickOpenTextField` `UITextField` & `⌘T` pill, 3-tier options `→` → `Target` → `Split Right` → `Width` → `New Tab`, `KanbanColumnsEditorSheet` native `Picker`, and `PathPinnedCommandsSettingsView` `Form`)
- [X] T049 Run static guardrails (`python3 apps/ios/scripts/check-ios-guardrails.py` and `python3 apps/android/scripts/check-android-guardrails.py`) verifying zero drift, ≤1,000 non-comment LOC on new Swift files, `WorkspacePool.swift` net shrink below 1,529 LOC, `AppleCalendarMirror.swift` net shrink below 1,337 LOC, zero new `@Published` on `WorkspaceStore.swift`, and zero `TimelineView(.animation)`
- [X] T050 Run host Rust tests & formatting (`tools/bazelw test //... && tools/bazelw build --config=fmt-check //...`), Apple `SpitiTests` + `SpitiUIReviewTests` via `tools/xcode-verify`, and Android JVM tests on M1 per `quickstart.md` *(Rust & Apple passed; `android: not-verified` due to M1 SSH timeout)*

---

## Dependencies & Execution Order

### Phase Dependencies

- **Phase 1 (Setup):** No dependencies — generates shared placement and Kanban open-targets vocabulary first.
- **Phase 2 (Foundational):** Depends on Phase 1 — **blocks** Phases 3, 4, and 5.
- **Phase 3 (US1 — MVP), Phase 4 (US2), Phase 5 (US3):** All depend on Phase 2. Recommended order: US1 → US2 → US3 (US3's Rust CLI and Android tasks marked `[P]` can run in parallel with US1/US2 once Phase 2's `workspace_url.rs` and generated vocabularies land).
- **Phase 6 (Polish & Verification):** Depends on Phases 3–5.

### Parallel Opportunities

- **Phase 1:** T001 and T002 run in parallel.
- **Phase 2:** T006, T007, T008, T010, T011, T013 run in parallel once T005/Phase 1 complete.
- **Phase 3 (US1):** T015, T018, T019, T021, T022, T024, T025 can run in parallel after T016/T017/T020.
- **Phase 4 (US2):** T029, T031, T034 can run in parallel after T028.
- **Phase 5 (US3):** T036, T037, T038, T040, T041, T042, T044 run in parallel (Swift, Rust, and Android are cleanly decoupled by the Phase 1 generated schemas and Phase 2 `workspace_url.rs` codec).

---

## Implementation Strategy

### MVP First (User Story 1 Only)
1. Complete Phase 1 (Setup) + Phase 2 (Foundational).
2. Complete Phase 3 (US1) and run T027 (`CommandPipelineTests` + `LauncherTests`).
3. Validate `disposition` and `split-size` work uniformly as ordinary parameters in Omnibar options, pipeline composition, pin settings, and `@TaskLocal` plugin execution.

### Incremental Delivery
1. Phase 1 + Phase 2 → Shared generated placement vocabulary, `SpitiPluginKit` primitives, O(1) readiness, and `notes-peer` deep-link codec ready.
2. Phase 3 (US1) → Uniform placement parameters & `StepParameterEditor` live.
3. Phase 4 (US2) → Generic `⌘T` overrides, unified `CommandTarget`, single `LauncherView.onDispatch`, and Mac `.app` `WorkspacePool` ownership live.
4. Phase 5 (US3) → Cross-platform Rust CLI (`spiti open`/`read`/`run`), `.settings.json` pins, Kanban Views, and Android cutover complete with zero legacy shims.
5. Phase 6 → `xcodegen`, guardrails, Rust Bazel, Apple `xcode-verify`, and M1 Android JVM verification complete.
