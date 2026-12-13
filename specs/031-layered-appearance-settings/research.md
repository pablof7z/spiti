# Research: Layered Appearance Settings

**Feature**: `031-layered-appearance-settings`  
**Date**: 2026-12-13

## 1. Shared Path Settings Storage & Sync Mechanism

- **Decision**: Store each path's shared settings in its own per-directory `.settings.json` Loro CRDT room (`settings/<uuid>`), indexed by a dedicated `SETTINGS_ROOM` (`"settings"`) catalog in `crates/notes-peer` (mirroring `CATALOG_ROOM` + `note/<uuid>` and `ASSETS_ROOM` + `asset/<uuid>`). Introduce a dedicated `SettingsPath` type in `crates/notes-peer/src/workspace_path.rs` that permits only `".settings.json"` (for `"/"`) and `"<valid-dir>/.settings.json"` (for `"/<valid-dir>"`). Project each room directly to `<root>/.settings.json` and `<root>/<dir>/.settings.json` in `folder.rs` (`notes-kind2`).
- **Rationale**:
  - **Future per-path ACL isolation**: When per-path ACLs (e.g., `/pablos-path` with its own `members` list) are introduced later, `/pablos-path/.settings.json` lives inside `/pablos-path` in its own room—so members without access to `/pablos-path` never see, sync, or edit its settings. Putting all paths in one root `.household.json` would have leaked private subtree settings and blocked per-subtree ACL boundaries.
  - **Zero leakage into notes or assets**: `WorkspacePath` and `AssetPath` keep rejecting all dot-prefixed components, so `.settings.json` never appears in the sidebar, Search, Quick Open, Todos, Calendar, Contacts, or unseen-change indicators.
  - **Clean CRDT & disk projection**: Inside each `settings/<uuid>` room, store keys as a **nested `LoroMap`** (`settings` root map → `"appearance"` sub-map → `"font"`, plus top-level keys like `"auto_hide_properties"` and reserved `"members"`) rather than a single LWW JSON string, so concurrent offline edits to disjoint keys merge conflict-free. When two offline peers concurrently create `.settings.json` for the same directory (producing duplicate UUID claims in `SETTINGS_ROOM`), merge all keys from the losing UUID's `LoroMap` into the winning (`min(uuid)`) room before tombstoning the losing entry. Deleting/pruning an empty settings object tombstones the entry and removes the `.settings.json` file on disk.
  - **Safe mixed-version & tombstone sync**: In `group_mobile.rs`, treat `RoomDeclined(AuthFailed)` on `SETTINGS_ROOM` in `catch_up` *after* `PEOPLE_ROOM` and `CATALOG_ROOM` succeed as an un-upgraded peer that does not support `SETTINGS_ROOM` yet (skip `SETTINGS_ROOM` instead of entering `ApprovalRequired`). In `push_rooms`, skip tombstoned `settings/<uuid>` rooms and tolerate `is_approval_required` on tombstoned per-entry rooms so create+auto-prune before flush never stalls the sync loop.
  - **FolderWatcher & case-preserving disk paths**: Preserve on-disk folder casing in `SettingsPath` (e.g., `Trips/.settings.json`) while using case-folded NFC `comparison_key()` for lookup/deduplication to prevent APFS tombstone churn. Update `FolderWatcher.scanFolder()` in `apps/ios/Spiti/NotesFolder.swift` to include `.settings.json` instead of skipping it via `.skipsHiddenFiles`.
  - **Backward compatibility**: Group-wide `auto_hide_properties` can live in `/.settings.json` (with fallback to legacy `PEOPLE_ROOM.auto_hide_properties` when absent). Group identity/enrollment (`people`/`peers`) stays in `PEOPLE_ROOM` until per-path ACLs are designed.
- **Alternatives considered**:
  - *Single `path_settings` map inside `PEOPLE_ROOM` (`.household.json`)*: Rejected because storing all paths in one root document prevents isolating a subtree's settings (like `/pablos-path/.settings.json`) from non-members when per-path ACLs are added.
  - *Relaxing `WorkspacePath` for dotfiles*: Rejected because it would require dotfile exclusion filters across every note UI and index consumer.

## 2. Local Personal Settings Storage

- **Decision**: Store personal app-level settings and per-group personal path overrides in a dedicated local JSON file `local-settings.json` inside `storageDirectory` (alongside `profile.json` and `groups.json`), managed by a new `LocalSettingsStore` using atomic writes and `.completeFileProtection`.
- **Rationale**:
  - Mirrors the exact persistence pattern of `UserProfileStore` and `GroupRegistryStore` in `apps/ios/Spiti/`.
  - Keeps personal settings strictly device-local (never written to `PEOPLE_ROOM` or synced to other members).
  - Keying per-group personal path overrides by `groupID.uuidString` (plus a `"local"` bucket for unlinked Mac local folders) makes cleanup on group unlink trivial.
- **Alternatives considered**:
  - *`UserDefaults`*: Rejected because structured nested path maps and unit-testable temporary directory isolation are cleaner and safer with a file-backed `Codable` store matching `UserProfileStore`.

## 3. Path Normalization & Scope Alignment

- **Decision**: Support two clean targets inside each directory's `.settings.json` so leaf notes never create phantom empty folders on disk while still scoping settings to `name.md` + `name/*`:
  - Directory-level settings (for `README.md` / the directory itself) live at the top level of `<dir>/.settings.json` (e.g., `/trips/.settings.json` applies to everything under `/trips/`).
  - Named-page settings (for a non-`README.md` page like `/trips/athens.md`) live under `"children": { "athens": { ... } }` inside the containing directory's `.settings.json` (`/trips/.settings.json`), applying to both `/trips/athens.md` and any descendants under `/trips/athens/*` (such as `/trips/athens/partenon.md`) without affecting siblings like `/trips/rome.md` and without creating an empty `/trips/athens/` directory.
  - Preserve on-disk directory/page casing while using case-folded NFC `comparison_key()` for lookup and deduplication (matching `WorkspacePath` and `MarkdownRoot` so APFS folder reconciliation never churns UUIDs).
- **Rationale**:
  - Matches Spiti+'s outliner tree where every note `foo.md` owns the companion folder `foo/` for its children (`WorkspacePath.companionDirectory(for:)`).
  - Guarantees that setting appearance on a page in the sidebar or via the note's `[...]` menu affects both that page and all descendants beneath it.
- **Alternatives considered**:
  - *Strict parent-directory-only paths*: Would make setting appearance on a parent page `project.md` accidentally affect sibling pages in the parent directory instead of `project.md` and its children.

## 4. Precedence & `default` Semantics

- **Decision**:
  - Resolve from deepest path to shallowest path (`ancestors` from leaf scope up to `"/"`).
  - At every non-root path (`depth >= 1`): **personal override** beats **shared setting**.
  - At root (`"/"`, `depth == 0`): **personal override on group `/`** → **app-level personal setting (when non-`default`)** → **shared setting on group `/`** → **system default**.
  - `default` at app-level means "unset / no explicit preference" (so group shared `/` applies). `default` at path-level means "explicitly use system default font" (overriding an ancestor such as group `/` = `mono`).
- **Rationale**: Directly encodes the user-confirmed precedence model where deeper paths always win, personal beats shared at the same depth, and app-level personal is equivalent to depth-0 personal.
- **Alternatives considered**:
  - *`default` meaning "fall back to user's app-level font"*: Rejected because it would prevent a user with app-level `serif` from resetting a specific subfolder to the system default font without introducing a separate `"system"` keyword.

## 5. Auto-Pruning Semantics

- **Decision**:
  - **App-level write**: Setting `font = .default` deletes `appearance.font` from app settings.
  - **Personal path write at `(groupID, path)`**: Compute the effective font at `(groupID, path)` *excluding* the personal override at `(groupID, path)`. If `newValue == inheritedEffective`, delete the personal key at `(groupID, path)` (and prune empty `appearance` / path / group dictionaries).
  - **Shared path write at `(groupID, path)`**: Compute the *shared-only* effective font at `(groupID, path)` *excluding* the shared entry at `(groupID, path)` (walking shared ancestors up to `"/"`, falling back to `.default`). If `newValue == sharedInherited`, delete the shared key at `(groupID, path)` (and delete the path entry from `PEOPLE_ROOM.path_settings` if empty).
- **Rationale**: Ensures shared pruning is deterministic for all group members regardless of the editing user's private local overrides, while personal pruning never stores a local override that duplicates what the user already sees.

## 6. Cross-Platform Font Resolution & Dynamic Type (iOS 26 / Mac Catalyst)

- **Decision**: Build a pure helper `AppearanceTypography` that converts a `FontSetting` (`default`, `serif`, `mono`, or `.custom(familyName)`) + `UIFont.TextStyle` / weight / italic traits into both `UIFont` (for `MarkdownReadView`, `MarkdownProseParser`/`MarkdownProseStyler`, `SegmentedProseTextView`, `SegmentedChecklistSection`) and SwiftUI `Font` (for `SegmentedNoteEditor` title).
  - Apply bold and italic traits **sequentially** in `AppearanceTypography` (replacing `MarkdownReadView.fontWithTraits`'s combined `[.traitBold, .traitItalic]` lookup) so fonts without an italic face like `PT Mono` preserve `PTMono-Bold` on `***bold italic***` instead of reverting to regular.
  - Pass `FontSetting` into `MarkdownProseStyler.style(markdown:accentColor:fontSetting:)` (`MarkdownProseParser.swift`) and trigger `SegmentedProseTextView.updateUIView` restyling whenever `fontSetting` changes while a note is open.
  - Enumerate installed font families via `UIFont.familyNames.sorted()` (which exposes `PT Mono` and other installed macOS fonts under Mac Catalyst as well as iOS system fonts).
  - Apply `UIFontMetrics(forTextStyle:).scaledFont(for:)` to custom fonts so Dynamic Type and Accessibility sizes scale identically to system fonts.
  - If a synced `.custom(name)` font is not installed on the current device (e.g., a Mac font synced to iPhone), fall back gracefully at render time (to system monospaced if the name contains `"mono"`/`"code"`, else system default) without modifying the stored setting.
  - Keep inline code spans and fenced code blocks monospaced regardless of prose font.
- **Rationale**: Preserves Accessibility Dynamic Type compliance (`apps/ios/DESIGN.md`) and cross-device sync resilience with zero new dependencies.

## 7. Settings & Path Appearance UI (iOS HIG & Guardrails)

- **Decision**:
  - Add an **Appearance** row in `SettingsView` (directly under Profile, with a `textformat` badge and current app-level font value) drilling into `AppearanceSettingsView`, plus a **Path Appearance** sheet (`PathAppearanceSheet`) reachable from:
    1. Sidebar context menu (`Appearance…`) on any note/folder
    2. Note toolbar `[...]` menu (`Appearance…`)
    3. Active Group detail (`Settings > Groups > [Active Group] > Appearance`) for group root `/`
  - Use strictly native SwiftUI `.insetGrouped` `List`, segmented `Picker` (`Everyone in Group` / `Only for Me`), `.searchable` font picker, and standard `NavigationStack` / `.sheet` chrome — zero custom material chrome and zero `#available(iOS ...)` guards.
- **Rationale**: Matches `SettingsView.swift` and `apps/ios/DESIGN.md` conventions and passes all `check-ios-guardrails.py` checks.
