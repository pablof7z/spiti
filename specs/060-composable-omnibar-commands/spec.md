# Feature Specification: Composable Omnibar Primitive (`060-composable-omnibar-commands`)

## User Goal

Enable Spiti+ plugins to expose parameterized commands directly inside the Omnibar (`LauncherView`) with inline argument pills, `Tab`/`Enter` live completion, dynamic note context, and first-class partial application so any filled or partially filled command can be pinned, assigned a hotkey, or reused across notes.

## Scope & Ownership

- **Owns:** `SpitiPluginKit` launcher command/parameter/completion contracts, `CommandTarget` canonical parameterized identity, `LauncherModel` / `LauncherView` inline pill composition & scoped completion, `LauncherPinStore` / `LauncherHistoryStore` / `KeymapStore` persistence for parameterized commands.
- **Does not own:** Plugin-specific prompt templates, agent rosters, or Mosaico transport (owned by `061-mosaico-actions`).

## User Stories & Acceptance Scenarios

### US1 — Inline Parameter Composition with `Tab` / `Enter` Completion
1. User has note `/projects/research/distributed-locks` open (optionally with text selected at a UTF-16 offset) and opens the Omnibar (`⌘P`).
2. The Omnibar snapshots the active note path and `PluginEditorSelection` before focus shifts to the search bar, displaying the active note as a muted leading context badge (`[Distributed Locks]`) visually distinct from bound argument pills.
3. User selects a parameterized plugin command (e.g. `Mosaico: Send {action} to {agent}`) and presses `Enter` or `Tab`.
4. The Omnibar enters composition mode: the `parameterSummary` renders inline with the first unbound slot (`[action]`) focused, and the result `List` switches exclusively to completions returned asynchronously by that plugin's `completeLauncherArgument(...)`.
5. Choosing a completion fills `[Reflect]`, advances focus to `[agent]`, and queries completions for `agent` with `boundArguments: ["action": "reflect"]`.
6. Pressing `Backspace` on an empty slot query clears the active/previous slot and steps backward; pressing `Esc` exits composition cleanly.
7. Once all required slots are bound, pressing `Enter` invokes `perform(invocation:disposition:)` with the snapshotted `logicalPath`, `selection`, and `boundArguments`.

### US2 — Partial Application: Pinning & Hotkeys with Dynamic Context
1. With `[Reflect]` and `[pi-dev]` bound in the Omnibar, the user presses `⌘⇧P` (Pin) or `⌘K` (Record Hotkey).
2. Spiti persists `CommandTarget.command(id: canonicalID, boundArguments: ["action": "reflect", "agent": "pi-dev"])` in `LauncherPinStore` / `KeymapStore` — NOT freezing the active note path.
3. Later, when the user has a different note `/projects/spiti/architecture` open and triggers that pin or hotkey, Spiti snapshots the *new* active note and selection and invokes the command with `action=reflect`, `agent=pi-dev`.
4. Display labels for persisted pins, recents, and keymap entries resolve synchronously via `displayTitle(for:parameterID:value:context:)` with raw-value fallback when a plugin is offline.

### US3 — Single Unified Command Parameter Model
1. Existing path-input plugin commands (`acceptsPathInput` / `LauncherCommandPrompt`) migrate onto `.path` parameters on the same `PluginLauncherCommand` model.
2. `acceptsPathInput`, `PluginLauncherPrompt`, `PluginCommandOutcome`, and `LauncherCommandPrompt` are deleted in the same change.

## Functional & UX Requirements

- **FR-001:** Native SwiftUI/UIKit controls only (`SwiftUI.List`, `QuickOpenTextField`, `Button`, `.borderedProminent` with `.tint(Color.spitiAccent)` where prominent, neutral `.secondarySystemFill` selection fill, `ContentUnavailableView` for empty completion lists).
- **FR-002:** Preserve `d88f1a26` real-keystroke latency guarantees (cached pin/history decoding and cached row icons; no synchronous disk/network work on the main thread during typing).
- **FR-003:** Canonical identity invariant: `CommandTarget.command(id:boundArguments:)` collapses empty `boundArguments` to `.command(id:)` and sorts keys canonically for `Hashable`, `Codable`, and `storageID`.
- **FR-004:** Works cleanly on Mac Catalyst, iPad, and compact iPhone (wrapping or horizontal-scrolling pills gracefully without clipping at standard and accessibility type sizes).
