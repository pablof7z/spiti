# Feature Specification: Uniform Omnibar Primitives & Legacy Cleanup (`066-omnibar-uniform-primitives`)

## User Goal

Eliminate `OpenDisposition` and `SplitPaneSize` as special cases across Spiti+ (iOS, Mac Catalyst, Rust CLI, and Android) by modeling them as ordinary reusable typed command parameters in `SpitiPluginKit`, and remove every legacy seam, duplicate enum, compatibility decoder, side-channel disposition field, and redundant RPC verb with zero compatibility shims left behind.

## Scope & Ownership

- **Owns:**
  - `SpitiPluginKit` canonical placement & parameter schema primitives (`OpenDisposition`, `SplitPaneSize`, `PanePlacement`, `OpenTargetCapabilities`, `CommandParameter`, `CommandParameterID`, `ParameterTypeRegistry`).
  - Uniform 2-layer parameter resolution (`ParameterTypeRegistry.resolveParameters`), scoped dynamic-parameter pruning, and unified `StepParameterEditor` shared by options and pipeline composition.
  - Deletion of all side-channel disposition fields, duplicate disposition enums (`PluginOpenDisposition`, `PinnedOpenDisposition`, `KanbanNoteOpenTarget`, `NavigationModifierAction`, `DispositionSupport`, `PluginDispositionSupport`), `LauncherDispositionOptionTree`, `lockedDisposition`, `composesInLauncher`, `acceptsScopedCreationPath`, and `OpenURIArguments.width`.
  - Clean `LauncherView` dispatch boundary (single async `onDispatch` returning `LauncherDispatchOutcome`, deleting all 5 legacy callbacks and `LauncherCommand.perform` closures while keeping the existing tested `WorkspaceStore` read seam untouched).
  - Single-owner `workspace.open-folder` and Mac Catalyst `workspace.open-uri` in `WorkspacePool` (deleting `onOpenOwnedURI` on Mac Catalyst and duplicate `SpitiAppCommandRegistration.swift` registration).
  - Unified `CommandTarget` (deleting `.path`, `.scopedCommand`, `SharedPinnedCommandTarget`, `PreviousCodingKeys`, `switch-group-*`, and `dispatchCommandTargetSync` split) and explicit registration of the 7 path actions + `CommandID.goHome` + `workspace.switch-group`.
  - Cross-platform wire unification across Swift, Rust (`crates/notes-peer`, `apps/backend`), and Android (`core-domain`, `app`): canonical kebab-case `OpenDisposition`, canonical `"disposition"` / `"split-size"` keys, single `"run"` RPC (deleting `navigate`/`open-folder`/`open-uri` RPCs), `--split-size` on `spiti open`, canonical `spiti://<opaque-workspace-host>/<logical-path>` & `spiti://folder?...` deep links (deleting legacy `spiti://note?` and `.md` normalization on iOS & Android), and uniform `command_id` + `arguments` pins in `.settings.json` on iOS & Android.
- **Relocation & pruning of `.uri` / `.path` arguments:** Owned by `WorkspaceURINavigation` (which distinguishes local logical paths, group-qualified `spiti://` links, and external URIs) via typed workspace-aware `relocateCommandURIArgument` and `isMissingWorkspaceURIArgument`—never bare-path parsing in `KeymapStore` or `CommandTarget`.
- **Single authoritative placement schema + stable `spiti://` codec:**
  1. `schema/placement_vocabulary.json` + `tools/gen_placement_vocabulary.py` (drift-checked by `check-ios-guardrails.py` and `check-android-guardrails.py`) is the single source of truth generating `OpenDisposition`, `CommandParameterID` (`"disposition"`, `"split-size"`), and `SplitPaneSize` for `SpitiPluginKit` (Swift), `crates/notes-peer` (Rust, imported by `spiti_cli.rs` & `open.rs`), and `apps/android/core-domain` (Kotlin)—zero hand-synced parallel enums or string constants.
  2. `crates/notes-peer/src/workspace_url.rs` (exported via UniFFI to Swift `apps/ios/Spiti/SpitiDeepLink.swift` and Android `apps/android/core-peer/SpitiDeepLinkNativeCodec.kt` behind a pure `core-domain` interface) owns the canonical `spiti://` URL codec using a **codec-owned, roster-independent opaque workspace host address** derived from the group's immutable identity (with `"local"` reserved strictly for the unnamed local workspace). Resolution matches strictly by that immutable workspace identity—never by mutable display-name slug—so renames, collisions, and differing joined rosters never silently open the wrong workspace. `crates/spiti-host/src/config.rs` keeps its own filesystem symlink naming completely independent of URL host addresses.
- **Does not own:**
  - Extracting `LauncherModel`'s `WorkspacePath` tree-distance ranker into a generic multi-app entity-provider protocol.
  - Packaging `LauncherView` into a standalone external Swift package.
  - Rewriting `WorkspaceStore.pathCatalog` / `LogicalPathCatalog` incremental resolution or `LauncherView`'s catalog observation/ranking (tracked separately as a dedicated performance pass).
  - Rewriting Mosaico's settings storage/revisioning, `RelaySession` producer lifecycle, incremental `SessionRoster` / session-properties feed, or `wait_plugin_stream_change` token upgrade (carved out into `specs/067-mosaico-incremental-feeds/`).

## User Stories & Acceptance Scenarios

### US1 — `disposition` and `split-size` behave identically to any other command parameter
1. User highlights any placement-capable command (`New Note`, `Open`, `Go to Home`, `Switch Group`, `New Terminal`) in the Omnibar and presses `↩`:
   - Commands whose remaining parameters are all optional execute immediately on `↩` (never hijacked into composition mode).
   - Commands with an unbound required parameter (or explicit `.ask` slot) enter interactive prompting on `↩`.
2. User highlights a placement-capable command and presses `→`:
   - The options surface shows `Execute`, each declared parameter (including `Target` for `disposition`), and `Save as Command` using the single generic 3-tier tree (`.root`, `.parameter(id)`, `.saveTitle`).
   - Selecting `Target` → `Split Right` automatically reveals the dynamic `Width` (`split-size`) parameter (or `Height` for `Split Down`/`Split Up`).
   - Changing `Target` from `Split Right` to `New Tab` prunes the bound `split-size` value without clobbering sibling plugin dynamic parameters (e.g., `mosaico.send`'s `message`).
3. Saving that configured command as a preset persists `disposition` and `split-size` inside `arguments` using canonical kebab-case strings; pinning or hotkeying that saved command honors both `disposition` and `split-size`, including for plugin commands like `New Terminal` via `@TaskLocal` placement propagation without plugins reading `split-size`.

### US2 — `⌘T` and path-oblivious `Open` without special cases
1. Pressing `⌘T` opens the Omnibar with `defaultParameterOverrides = [.disposition: .string("new-tab")]`, rendering the `New Tab` pill in Row 1 via `ParameterTypeRegistry.displayTitle(for:value:)`.
2. Full `LauncherRanker` browsing (recents, pins, notes, folders, `Tab` folder scoping, prospective note drafts, URLs, and commands like `New Terminal`) works identically, applying `"new-tab"` only to commands whose `.disposition` parameter allows it.
3. Invoking `workspace.open-uri` with a valid non-existent local workspace path opens a new note draft (`store.prepareNewNoteDraft(atPath:)`).

### US3 — Single wire format & zero legacy across Mac, iOS, Rust CLI, and Android
1. Running `spiti open --split=right --split-size=33% <path-or-folder>` routes through the single `"run"` RPC (`workspace.open-uri` or `workspace.open-folder`) and `--print-url` emits canonical `spiti://<opaque-workspace-host>/<logical-path>?disposition=split-right&split-size=33%` or `spiti://folder?path=...&disposition=split-right&split-size=33%`.
2. Calendar EventKit mirrors and Android deep links emit and parse only canonical `spiti://<opaque-workspace-host>/<logical-path>` (using `"local"` for unnamed/local workspaces), with zero `spiti://note?` or `.md` legacy paths.
3. `.settings.json` `pinned_commands` on both iOS and Android store every pin uniformly as `command_id` + `arguments` (with `"disposition"` and `"split-size"` inside `arguments`), supporting both command pins and path pins (`workspace.open-uri`) identically across devices.

## Functional & Non-Functional Requirements

- **FR-001 (Native UI Compliance):** All Omnibar surfaces continue using strictly real native SwiftUI/UIKit controls (`SwiftUI.List`, `QuickOpenTextField`, `Button`, `ContentUnavailableView`, neutral `.secondarySystemFill` selection, no hand-rolled mimics).
- **FR-002 (Keystroke Latency & Memory):** Preserve real-keystroke latency guarantees (zero synchronous disk/network I/O on the main thread during typing, zero new `@Published` properties on `WorkspaceStore.swift`, zero `TimelineView(.animation)` polling).
- **FR-003 (Zero Legacy Shims):** Delete every superseded enum, decoder key, RPC verb, alias table, and legacy callback in the same wave.
- **FR-004 (File Size & Guardrails):** All newly extracted Swift files stay ≤ 1,000 non-comment lines; `check-ios-guardrails.py` and `check-android-guardrails.py` pass cleanly.
