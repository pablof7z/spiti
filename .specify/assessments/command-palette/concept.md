# Concept: Command Palette

- **Slug**: command-palette
- **Created**: 2026-12-15
- **Recommended option**: Option A — Dedicated Native Command Palette Sheet (`⌘P`)

## Options

### Option A — Dedicated Native Command Palette Sheet (`⌘P`)
- **Sketch**: Add a dedicated Command Palette sheet triggered by `⌘P` (registered in `HotkeysStore` and `SpitiCommands`, and reachable from the iOS `…` menu / toolbar), built on the proven `QuickOpenView` sheet architecture (`QuickOpenTextField`, `QuickOpenFuzzyMatcher`, keyboard navigation `↑`/`↓`/`⌃P`/`⌃N`/`↵`/`Esc`, Dynamic Type, VoiceOver). Commands are assembled dynamically from the active workspace context (note actions, clipboard path/link actions, navigation, saved views, group switching, and Mac pane/tab actions), show their live shortcut badges, remember recently used commands, and display a brief unobtrusive confirmation toast for clipboard actions.
- **Appetite**: small (1–2 days)
- **Trade-offs**: Clean separation from Quick Open (`⌘O`) and Search (`⌘K`), matches Obsidian's exact muscle memory (`⌘P`), reuses existing fuzzy matcher and keyboard input primitives, zero risk to editor hot paths.
- **Rabbit holes**: Over-engineering a plugin command DSL or trying to wire every obscure Settings toggle into v1.

### Option B — Unified Quick Open + Command Mode (`>` prefix inside `⌘O`)
- **Sketch**: Keep a single `QuickOpenView` sheet and switch into command mode when the query starts with `>` (with `⌘P` opening Quick Open prefilled with `>`).
- **Appetite**: small (1–2 days)
- **Trade-offs**: Reuses one sheet container, but tangles file-opening state (pinning, pane target footer, draft creation, file history) with command execution semantics, and complicates `QuickOpenView` where `⌘P` is currently bound to `.quickOpenTogglePin`.
- **Rabbit holes**: Subtle key-command conflicts between Quick Open's `Tab`/`⇧↵`/`⌘P` behaviors and command execution.

## Recommendation

Choose **Option A — Dedicated Native Command Palette Sheet (`⌘P`)**. It keeps `QuickOpenView` clean and focused on notes, gives `⌘P` crisp Obsidian-grade ergonomics, integrates natively with `HotkeysStore` and `MacWorkspaceCommandRouter`, and fits within a small appetite.

## Out of Scope (for the recommended option)

- File/note search inside Command Palette (remains in `⌘O` Quick Open).
- User-scripted or plugin-registered commands.
- Multi-step interactive parameter prompts inside the palette (commands execute immediately or open existing native sheets like Page Settings / Quick Open).

## Assumptions to Validate

- `⌘P` does not conflict with any global Mac/iPad shortcut in `HotkeysStore.defaultBinding` (verified: globally unbound).
- Active note resolution works consistently across Mac Catalyst split panes, iPad split detail, and iPhone compact navigation.
