# Feature Specification: Unified Omnibar Primitives, Flat Target Picker & Partial-Open Presets (`065-omnibar-primitives`)

## User Goal

Unify Spiti+'s Omnibar (`⌘P`) around a single 4-row stacked layout, orthogonal `Tab` vs `→`/`←` navigation, a flat filterable `Target` picker driven by `OpenDisposition`, and first-class partial-application presets (starting with `⌘T` opening directly into `Open [path] in New Tab`) while keeping multi-step workflow authoring in `CommandPipelineEditorSheet` and keeping `workspace.open-uri` as the single navigation placement owner.

## Settled Product Decisions (Dec 25)

1. **`⌘T` default behavior:** Pressing `⌘T` opens the Omnibar for `Open [path] in New Tab` with `path` unset, showing the normal fuzzy list of workspace paths (and `Tab` scoping inside it) so selecting any path + `↩` opens it in a new tab.
2. **Flat `Target` picker:** Selecting `Target` inside command/path options renders all supported `OpenDisposition` values in one flat, filterable list (`Current Pane`, `New Tab`, `Background Tab`, `Split Right`, `Split Left`, `Split Below`, `Split Above`, `New Window`, `Browser`) — removing the 3rd `Split Current Pane` sub-tier.
3. **Unified 4-row Omnibar header & no inline `|` pipe authoring:** Context (folder/path scope, command options breadcrumb, composition header, or locked-disposition preset) always renders in Row 1 stacked above the full-width `QuickOpenTextField` in Row 2. Inline `|` and `+ |` pipe authoring are removed from the Omnibar; multi-step workflow authoring stays in `CommandPipelineEditorSheet`.
4. **Single navigation placement owner (`workspace.open-uri`):** Plugins (such as Mosaico) stay navigation-agnostic and return a URI/location rather than managing their own split/tab/width/pane-reuse logic. `workspace.open-uri` remains the single owner of navigation placement, and pipeline auto-binding (`matchingAutoBindings`) connects `mayBeMissing: true` typed outputs (`.uri`, `.pane`) so `mosaico.send` → `workspace.open-uri` auto-binds cleanly.

## Functional Requirements

- **FR-001 (Orthogonal `Tab` vs `→` / `←` / `⇧Tab`):**
  - `Tab` completes a highlighted folder into subtree scope (`mode == .subtree`) or drills into command options/composition from any caret position.
  - `→` drills straight into **actions** (`mode == .actions`) on a highlighted path (or into command/open options on a highlighted command/prospective item, or into parameter choices inside options) ONLY when the caret is collapsed at the end of the text, on a fresh non-repeat press, with `markedTextRange == nil`, and never inside multi-line `.text` inputs.
  - `←` steps back 1 tier ONLY when `query.isEmpty` (never firing at index 0 while editing non-empty text).
  - `⇧Tab` always steps back 1 tier regardless of caret position or query text.
  - `Esc` always dismisses the Omnibar in 1 keypress (or cancels active hotkey recording first).
- **FR-002 (Flat `Target` Picker & Post-Picker Execution Focus):**
  - `LauncherDispositionOptionTree.targetRows` emits every supported `OpenDisposition` directly in one flat list (deleting `.splitDirection` tier and `.splitDirectionBranch`).
  - Picking any disposition or parameter value returns to options `.root` with `Execute` (`option.execute`) selected so pressing `↩` runs immediately.
  - Pressing `⌘↩` (or any disposition-submit chord) inside a value picker applies the highlighted value and executes immediately.
- **FR-003 (Unified 4-Row Stacked Header):**
  - `LauncherScopeBar`, `LauncherCommandOptionsHeaderView`, and `LauncherPipelineHeaderView` all render in Row 1 (above `QuickOpenTextField`), keeping `QuickOpenTextField` full width in every mode.
  - The `[Recent ⌄]` view-switcher hides whenever Row 1 is active (`activeScope != nil || commandOptions != nil || composition != nil || lockedDisposition != nil`).
  - Inline `|` interception (`onPipe`) and the `+ |` button are removed from `LauncherView` and `LauncherPipelineHeaderView`.
- **FR-004 (`⌘T` Partial-Open Preset `Open [path] in New Tab`):**
  - `CommandID.newTab` (`⌘T`) opens the Omnibar in locked-disposition path-picking mode (`lockedDisposition = .newTab`), showing `Open in New Tab` in Row 1 and the normal searchable path list in Row 3.
  - Pressing `↩` on any path (or prospective path) opens it in `.newTab` via the standard `OpenDisposition` path; holding a live modifier key (`⌘↩`, `⇧↩`, etc.) overrides the disposition as usual.
  - Pressing `Tab` on a folder inside `⌘T` scopes into that folder while keeping `Open in New Tab` active in Row 1.
- **FR-005 (Pipeline Auto-Binding & Step-Back Reliability):**
  - `ExecutableCommandDescriptor.matchingAutoBindings` auto-binds matching typed semantic outputs (`.uri`, `.pane`, `.path`, etc.) even when `mayBeMissing == true` so real commands (`mosaico.send` → `workspace.open-uri`) bind automatically in `CommandPipelineEditorSheet`.
  - `popScopeLevel` inside multi-step composition steps back to the previous step when `activeStepIndex > 0 && activeParameterIndex == 0` instead of clearing the entire composition.

## Non-Goals

- No scripting DSL (`||`, `{{templates}}`, `find_attribute` piping) in the Omnibar.
- No meta-action clutter rows (`Save as Command...`, `Bind Shortcut...`) in the Omnibar list (keep `⌥P` and `⇧⌘K`).
- No Android changes (`android: not-verified`).

## Acceptance Scenarios

1. Press `⌘T`: Omnibar opens with `Open in New Tab` in Row 1, full-width input in Row 2, and searchable workspace paths in Row 3. Select a note + `↩` → opens in a new tab.
2. Type `Spiti+` + `Tab` → Row 1 shows `Spiti+` subtree scope; type `work` + `→` (caret at end) → Row 1 shows `Spiti+ › work` in Actions mode.
3. Highlight a command with disposition support (e.g. `New Note` or `Go to Home`), press `→` → Row 1 shows the options breadcrumb above the full-width input (view switcher hidden). Press `→` on `Target` → flat list shows `Current Pane`, `New Tab`, `Background Tab`, `Split Right`, `Split Left`, `Split Below`, `Split Above`, `New Window` directly with no nested `Split Current Pane` sub-tier. Select `Split Right` + `↩` → returns to options root with `Execute` highlighted.
4. Type `"hello"`, press `←` to reach index 0, press `←` again → stays on the current tier (never pops scope/options while text is non-empty). Press `⇧Tab` → steps back 1 tier cleanly.
5. `ExecutableCommandDescriptor.matchingAutoBindings` binds `mosaico.send`'s `uri` output (`mayBeMissing: true`) to `workspace.open-uri`'s `uri` input automatically.
