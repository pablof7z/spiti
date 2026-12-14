# Idea Research: Split Panes (Horizontal and Vertical)

- **Slug**: split-panes
- **Created**: 2026-12-14
- **Evidence confidence (overall)**: medium

## Users & Demand

- Direct request from Pablo (project owner and primary daily Mac/iPhone user) for iTerm2-style horizontal and vertical split panes so different workspace items can be opened simultaneously — [source: `.specify/assessments/split-panes/intake.md`] (confidence: high)
- Common multi-item workflows in Spiti+ include referencing one note while editing another, keeping a Saved View (Todos, Calendar, Contacts) open alongside a note, or watching an Agent session edit a note side by side — [ASSUMPTION] (confidence: medium)
- Demand from other household members (primarily compact iPhone users) is unverified and likely much lower on small screens — [ASSUMPTION] (confidence: low)

## Prior Art

- **Spiti+ current navigation architecture** — `WorkspaceRootView` (`apps/ios/Spiti/WorkspaceViews.swift`) and `WorkspaceSplitView` (`apps/ios/Spiti/WorkspaceSplitView.swift`) manage a single `NavigationSplitView` detail column backed by one `sidebarSelection: WorkspaceSidebarSelection?`, one `splitDetailNavPath`, one `sidebarHistory` stack, and one `agentNavPath`. All workspace items (`.home`, `.agent`, `.savedView(id:)`, `.search`, `.note(path:)`, `.newDraft(directory:)`) are already modeled as a single `WorkspaceSidebarSelection` enum — [source: `apps/ios/Spiti/WorkspaceSplitView.swift#L3-L21`, `apps/ios/Spiti/WorkspaceViews.swift#L63-L68`] (confidence: high)
- **Spiti+ editor & store readiness** — `SegmentedNoteEditor` already isolates editing state in a per-view `@State private var session = SegmentedEditorSession()`, and `WorkspaceStore` broadcasts mutations via `revisionTick`. However, `WorkspaceStore.visibleNoteStack` assumes a linear stack where `.last?.path` is the single active note for seen/presence tracking — [source: `apps/ios/Spiti/SegmentedNoteEditor.swift#L63`, `apps/ios/Spiti/WorkspaceStore.swift#L41,L416`] (confidence: high)
- **Spiti+ multi-scene support** — `apps/ios/project.yml` already sets `UIApplicationSupportsMultipleScenes: true` and `SpitiApp.swift` uses a second `WindowGroup("Settings", id: "settings")` on Mac Catalyst, but there is no `New Window` workflow in `SpitiCommands.swift`, and separate OS windows duplicate the sidebar and do not provide iTerm2-style fast in-window tiling — [source: `apps/ios/project.yml#L46-L47`, `apps/ios/Spiti/SpitiApp.swift#L329`, `apps/ios/Spiti/SpitiCommands.swift`] (confidence: high)
- **No prior Spiti+ spec/assessment** — None of the 14 existing assessments in `.specify/assessments/` or specs `001`–`040` in `specs/` cover split panes or side-by-side item viewing — [source: `.specify/assessments/`, `specs/`] (confidence: high)
- **iTerm2 (cited benchmark)** — Uses a recursive binary split tree: `⌘D` splits vertically (side-by-side panes), `⇧⌘D` splits horizontally (stacked panes), `⌘W` closes the focused pane, `⌥⌘Arrow` moves focus between panes, and dividers are draggable. Note that iTerm2's `⌘[`/`⌘]` pane-cycling shortcuts conflict with Spiti+'s existing Back/Forward shortcuts (`⌘[`/`⌘]` in `SpitiCommands.swift`) — [source: `apps/ios/Spiti/SpitiCommands.swift#L99-L109`; iTerm2 UX conventions — ASSUMPTION] (confidence: high)
- **Obsidian / Opensidian** — Provides recursive horizontal/vertical splits within a single workspace window with an active-pane focus model (sidebar/Quick Open targets the active pane; modifier-click or menu opens in a new split) — [ASSUMPTION] (confidence: medium)

## Market & Context

- Today, users comparing two notes, working through a Todos/Calendar view while editing notes, or collaborating with the household Agent must bounce back and forth via sidebar clicks or `⌘[`/`⌘]`, losing visual context and scroll position — [source: `apps/ios/Spiti/WorkspaceSplitView.swift`] (confidence: high)
- On Mac Catalyst (`minWidth: 640, minHeight: 480`) and iPadOS (`horizontalSizeClass == .regular`), large displays have ample horizontal and vertical space that a single centered note column leaves underused — [source: `apps/ios/Spiti/SpitiApp.swift#L298`, `apps/ios/Spiti/WorkspaceViews.swift#L75-L81`] (confidence: high)

## Data & Constraints

- **SwiftUI / Mac Catalyst SDK limitation**: SwiftUI's built-in `HSplitView` and `VSplitView` are native macOS-only and unavailable under Mac Catalyst / iPadOS (iOS 26 SDK). Recursive resizable splits require a custom layout container (using SwiftUI `Layout`/geometry or UIKit container views) with explicit minimum pane sizes and accessible resize affordances — [source: `apps/ios/project.yml#L3-L4,L66`] (confidence: high)
- **Single window toolbar collision**: `WorkspaceDocumentScreen` and `WorkspaceSplitView` currently place breadcrumbs, Back/Forward, collaborator avatars, `Done`, and `[...]` into the window's single `.toolbar`. When 2+ panes are open simultaneously, per-pane controls cannot all live in the shared window titlebar without colliding; panes need either a lightweight per-pane header/bar or an active-pane-only window toolbar — [source: `apps/ios/Spiti/WorkspaceViews.swift#L932-L1010`, `apps/ios/Spiti/WorkspaceSplitView.swift#L775-L837`] (confidence: high)
- **Native UI guardrails**: `apps/ios/scripts/check-ios-guardrails.py` enforces iOS 26.0+ APIs (`no-ios-availability-guard`) and forbids `.ultraThinMaterial`/`.thinMaterial` custom chrome (`no-custom-material-chrome`). Any per-pane header or divider must use native colors, standard dividers, and native controls/menus — [source: `apps/ios/scripts/check-ios-guardrails.py#L58-L69`] (confidence: high)
- **Same-note concurrent editing**: Opening the same `.md` file in two panes requires clean live sync between two `SegmentedEditorSession` instances (without clobbering active typing or breaking undo/cursor position), or explicitly scoping/coalescing edits — [source: `apps/ios/Spiti/SegmentedNoteEditor.swift#L63`, `apps/ios/Spiti/WorkspaceStore.swift#L49`] (confidence: high)
- **Compact screens (iPhone)**: On iPhone (`horizontalSizeClass == .compact`), narrow widths and the on-screen keyboard make arbitrary splits cramped and high-friction — [source: `apps/ios/Spiti/WorkspaceViews.swift#L75-L81`] (confidence: high)

## Evidence Against the Idea

- **Toolbar & chrome redesign risk**: Every detail screen in Spiti+ currently assumes it owns the window's single `NavigationStack` and `.toolbar`. Retrofitting per-pane chrome risks visual clutter or breaking the clean single-pane Mac/iPad experience if not carefully collapsed when only one pane is open — [source: `apps/ios/Spiti/WorkspaceViews.swift#L932-L1010`] (confidence: high)
- **Custom split-tree maintenance**: Because Mac Catalyst lacks `HSplitView`/`VSplitView`, a recursive split container with drag-resizing, keyboard focus traversal, and VoiceOver support is bespoke UI infrastructure to build and maintain — [source: `apps/ios/project.yml#L66`] (confidence: high)
- **State and interaction edge cases**: Active-pane focus tracking, sidebar selection sync, per-pane Back/Forward history, duplicate-note editing, deleted/moved note handling across panes, and keyboard shortcut conflicts (`⌘[`/`⌘]`) multiply state combinations — [source: `apps/ios/Spiti/WorkspaceSplitView.swift#L726-L766`, `apps/ios/Spiti/SpitiCommands.swift#L99-L109`] (confidence: high)
- **Platform asymmetry**: Split panes primarily benefit Mac Catalyst and iPadOS (regular width); compact iPhone users get little or no benefit — [source: `apps/ios/Spiti/WorkspaceViews.swift#L75-L81`] (confidence: high)

## Gaps & Open Questions

- [NEEDS CLARIFICATION: Should split panes ship on Mac Catalyst + iPad (regular width), or Mac Catalyst only for v1?]
- [NEEDS CLARIFICATION: Should any workspace item (notes, Saved Views like Todos/Calendar/Contacts, Search, Agent) be openable in any pane, or notes only?]
- [NEEDS CLARIFICATION: Is true iTerm2-style recursive H/V splitting needed in v1, or would a bounded 2-pane split (H or V) cover 90% of use cases with far less chrome/layout complexity?]
- [NEEDS CLARIFICATION: When a single pane is open (the default), should the UI remain 100% identical to today with zero extra pane chrome?]
- [NEEDS CLARIFICATION: Should split layout state persist across app launches / per group, or start fresh as a single pane?]

## Sources

- Repository files inspected read-only: `apps/ios/Spiti/SpitiApp.swift`, `apps/ios/Spiti/WorkspaceSplitView.swift`, `apps/ios/Spiti/WorkspaceViews.swift`, `apps/ios/Spiti/WorkspaceStore.swift`, `apps/ios/Spiti/SegmentedNoteEditor.swift`, `apps/ios/Spiti/SpitiCommands.swift`, `apps/ios/DESIGN.md`, `apps/ios/project.yml`, `apps/ios/scripts/check-ios-guardrails.py`, `.specify/memory/constitution.md` (local repository, no external web fetches needed)
