# Research: Unified Omnibar Primitives (`065-omnibar-primitives`)

## Decision 1: Flat `Target` Picker vs. Nested Split Sub-Tier
- **Decision:** Render all supported `OpenDisposition` values in one flat, filterable list inside `.target`, removing `.splitDirection` and `.splitDirectionBranch` from `LauncherDrillDownModel.swift`.
- **Rationale:** There are at most 8–9 dispositions total. Nesting splits behind a 3rd tier hides `Split Right` from 1-step type-to-filter and adds 2 extra keystrokes. Driving the flat list directly from `supported: Set<OpenDisposition>` keeps every platform subset accurate without hardcoded counts.
- **Alternatives considered:** Keeping a 2-level `Split Current Pane → Left/Right/Above/Below` tree (rejected by Pablo on Dec 25).

## Decision 2: Strict Caret-Boundary Gating for `→` / `←` + Caret-Independent `⇧Tab`
- **Decision:** `LauncherCaretBoundary.canDrillOut` returns `true` ONLY when `textLength == 0`. `canDrillIn` returns `true` ONLY when `textLength == 0 || (selectionStart == selectionEnd && selectionEnd == textLength)`. Add `⇧Tab` (`onShiftTab`) in `QuickOpenTextField` as a caret-independent step-back chord. Split `Tab` (folder subtree completion) from `→` (direct actions on a path, or options on a command/prospective open).
- **Rationale:** On `8b5f781e`, `canDrillOut` fired at index 0 even on non-empty text, causing users fixing a typo at the start of a word to accidentally pop their scope or options tier.
- **Alternatives considered:** Binding `←`/`→` unconditionally (breaks text editing); removing `→`/`←` entirely (contradicts settled spatial drill-down preference).

## Decision 3: Unified 4-Row Stacked Header & Removing Inline `|` Pipe Authoring
- **Decision:** Move `LauncherCommandOptionsHeaderView` and `LauncherPipelineHeaderView` into Row 1 above `QuickOpenTextField`, hide `launcher-view-switcher` whenever Row 1 is active, and remove `onPipe` / `+ |` from the Omnibar while keeping `CommandPipelineEditorSheet` for multi-step authoring.
- **Rationale:** Putting pills inline beside `QuickOpenTextField` recreates horizontal axis contention and clips long compositions at 460pt. Multi-step authoring belongs in the native grouped `Form` (`CommandPipelineEditorSheet`).
- **Alternatives considered:** Keeping inline `|` piping in a horizontal scroll strip beside the input (rejected by Pablo on Dec 25).

## Decision 4: `⌘T` Default as Partial-Open Preset (`Open [path] in New Tab`)
- **Decision:** Wire `CommandID.newTab` (`⌘T`) to open the Omnibar in locked-disposition path-picking mode (`lockedDisposition = .newTab`, `tab = .paths`), displaying `Open in New Tab` in Row 1 above the full-width input and normal fuzzy path list.
- **Rationale:** Uses the exact same `OpenDisposition` + `LauncherPresentationState` machinery as every other open command, keeping `workspace.open` / `OpenDisposition` as the single navigation owner.
- **Alternatives considered:** Keeping `⌘T` as instant blank/home tab (rejected by Pablo on Dec 25; he wants `⌘T` to prompt for `[path]` in a new tab).

## Decision 5: Fixing Pre-Existing Pipeline Auto-Binding & Multi-Step Backspace
- **Decision:** Allow `ExecutableCommandDescriptor.matchingAutoBindings` to auto-bind matching typed semantic outputs (`.uri`, `.pane`, `.path`) even when `mayBeMissing == true`, and fix `popScopeLevel` so empty-query Backspace at Step 2 (`activeStepIndex > 0, activeParameterIndex == 0`) steps back to Step 1 instead of clearing the composition.
- **Rationale:** Every real value-returning command in the repo (`workspace.open-uri`, `plugin.mosaico.send-action`, `app.add-device`) sets `mayBeMissing: true`, so `matchingAutoBindings` matched 0 real commands.
