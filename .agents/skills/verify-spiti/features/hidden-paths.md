# Hidden paths

Household members can mark any non-root note or folder path as hidden under Path/Page `Settings → Advanced → Hide Path` (persisted via `hidden: true` in `.settings.json` for everyone in the group or `local-settings.json` for "Only for Me"). Hidden paths and all of their subpaths are omitted from the sidebar `Notes` tree, Quick Open, Search, Views, autocomplete, link/card pickers, directory cards, and unread indicators until **Show Hidden Paths** is toggled on (via `⇧⌘.`, Command Palette, Quick Open's eye toggle, Search options, or Group `Settings → Advanced → Hidden Paths`). Pinned views and explicit links/direct navigation continue working when `/views` is hidden.

## Sub-features

- `layered-hidden-resolution` — `SettingsNode.isHidden` (`"hidden": true/false`) in `LayeredSettingsResolver` with ancestor inheritance, root `"/"` protection, shared vs personal precedence, named-page `children[stem]` companion-subtree inheritance, and auto-pruning.
- `default-listing-exclusions` — hidden paths omitted by default from Sidebar `Notes` tree, Quick Open (without offering false duplicate creation on exact hidden paths), Search, Views (unless a view explicitly filters the hidden path), autocomplete, link/card pickers, directory cards, contacts, tags, and unread dots; pinned Views in `Pinned` remain visible and operational.
- `show-hidden-paths-toggle` — instant live toggling via `WorkspaceStore.showHiddenPaths` (`⇧⌘.`, macOS menu **View → Show/Hide Hidden Paths**, Command Palette, Search options menu, and Group Settings → Advanced → Hidden Paths), plus Quick Open's local `@State` eye button (`quick-open-toggle-hidden`, shown when `hasAnyHiddenPaths || showHiddenPaths`).
- `path-advanced-and-group-settings-ui` — `PathAdvancedContentView` (`Hide Path` native switch + inheritance subtitle + `Change only for me`) inside the unified `PathSettingsSheet` (across notes, views, folders, and plugin paths), plus `GroupHiddenPathsSettingsView` inside `GroupAdvancedView`.

## How to get to it (user POV)

- Right-click or long-press any folder or note in the sidebar (e.g. `views`) → `Settings` → `Advanced` → toggle `Hide Path`.
- Open any non-root note → tap `...` → `Settings` (`Page Settings`) → `Advanced` → toggle `Hide Path`.
- Toggle **Show Hidden Paths** via `⇧⌘.`, macOS menu **View → Show/Hide Hidden Paths**, Command Palette (`⌘P` → `Show Hidden Paths`), the local eye icon inside Quick Open (`⌘O`, visible when hidden paths exist), Search `...` menu, or `Settings → <Group> → Advanced → Hidden Paths`.

## Driving it with verify-spiti.sh

Preconditions: `.agents/skills/verify-spiti/scripts/verify-spiti.sh doctor` passes.

- **Hidden paths unit, store, listing exclusions, and UIKit hierarchy suite**: `.agents/skills/verify-spiti/scripts/verify-spiti.sh drive hidden-paths --platform ios --config Debug` → `HiddenPathsTests` and `LayeredSettingsTests` pass inheritance, root protection, pinned-view preservation, Quick Open / Search / Sidebar exclusions, and native `UISwitch` hierarchy assertions.
- **Mac Catalyst verification**: `.agents/skills/verify-spiti/scripts/verify-spiti.sh drive hidden-paths --platform mac --config Debug` → confirms Mac Catalyst build, sidebar path filtering, and hotkey wiring pass with 0 failures.

## Gotchas

- Group root `"/"` can never be hidden even if `"hidden": true` is manually edited into root `.settings.json`.
- Pinned views under `/views` stay visible in the sidebar `Pinned` section and continue evaluating normally when `/views` is hidden.
- `directoryCards` always omits hidden paths so opening Home `/` while `Show Hidden Paths` is toggled on never auto-appends links to hidden folders into `README.md`.
