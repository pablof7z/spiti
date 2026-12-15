# Idea Research: Fizzy-Style Kanban View

- **Slug**: kanban-view
- **Created**: 2026-12-14
- **Evidence confidence (overall)**: medium

## Users & Demand

- **Direct owner request**: Pablo explicitly requested a Kanban view as "one of the possible views, in the style of that app that the basecamp dudes released" (37signals' **Fizzy**), immediately after Spiti+ shipped unified Saved Views (`034-saved-search-views`). — [source: `.specify/assessments/kanban-view/intake.md`] (confidence: high)
- **Household project tracking use case**: Spiti+ already tracks multi-step household projects (e.g., `/projects/move-to-platy-gialos` referenced in `specs/034-saved-search-views/spec.md`) using folders of Markdown notes with frontmatter (`due`, `assigned`, custom properties) and `#tags`, plus checklists. Today those items can only be viewed as a flat list, a 2D card grid (`NotesCardGridView`), a todo hierarchy, or a calendar — none of which show workflow stages side by side. — [source: `specs/034-saved-search-views/spec.md`, `apps/ios/Spiti/NotesCardGridView.swift`] (confidence: high)
- **Non-technical household members**: Spiti+ serves both power users (primarily on Mac) and non-technical household members (primarily on iPhone) who need views that work out of the box without raw query syntax or heavy project-management jargon. — [source: `specs/034-saved-search-views/spec.md`] (confidence: high)
- **Unobserved demand beyond owner**: Whether other household members actively want a board view (or prefer simple lists/checklists) is not yet measured. — [ASSUMPTION] (confidence: low)

## Prior Art

- **37signals' Fizzy (`fizzy.do` / `basecamp/fizzy`)** — Lightweight, opinionated Kanban board released by 37signals (makers of Basecamp and HEY) as an anti-Jira alternative. Key distinguishing traits:
  1. **Opinionated triage columns**: Boards start with **Not Now** (postponed/parked), **Maybe?** (triage / unplaced items), optional **custom active columns**, and **Done** (completed items).
  2. **Folded/collapsed peripheral columns**: To prevent horizontal sprawl and visual overload, peripheral or inactive columns collapse into slim vertical strips (title + count badge) while active columns stay expanded; clicking/tapping expands any folded column.
  3. **Vibrant color-coded columns & lightweight card stamps**: Cards stay minimal (title, tags, assignee/creator stamp, subtle stage color), avoiding enterprise fields.
  4. **Entropy / Auto-close & "Bubble Up"**: Stale cards automatically close or move to `Not Now` after inactivity, or bubble back up for attention so boards do not turn into infinite backlogs. — [source: web search on 37signals Fizzy / `fizzy.do` / `basecamp/fizzy`] (confidence: high)
- **Spiti+ Saved Views (`034-saved-search-views`)** — Spiti+ already has a unified `Views` sidebar section backed by `SavedView` (synced per-view in `.settings.json` for household views, `personal-views.json` for personal views). `SavedViewPresentation` currently supports `notes`, `todos`, `calendar`, and `contacts`, with per-presentation layouts (`NotesViewLayout`: `list` | `cards`; `TodoViewLayout`: `nested` | `grouped` | `list`; `CalendarViewLayout`: `month` | `week` | `agenda`). — [source: `apps/ios/Spiti/SavedViewModels.swift`, `apps/ios/Spiti/SavedViewDetailView.swift`] (confidence: high)
- **Spiti+ Note Cards & Frontmatter Indexing** — `NotesCardGridView.swift` already renders note cards (icon, title, short description/preview, due badge, colored `#tags`). `WorkspaceEntrySummary` already indexes arbitrary YAML `frontmatterProperties: [String: String]`, `tags`, `dueDate`, `createdAt`, `updatedAt`, and `effectiveMemberIDs`, and `FilterField` already supports `.property(String)` (`property:<key>`). — [source: `apps/ios/Spiti/WorkspaceIndex.swift`, `apps/ios/Spiti/NotesCardGridView.swift`, `apps/ios/Spiti/SavedViewModels.swift`] (confidence: high)
- **Obsidian Kanban / Apple Reminders Columns** — Markdown-backed tools typically map Kanban columns either to a note frontmatter property (e.g., `status: doing` — clean for note-per-card workflows, preserves one-file-per-item sync) or to `## Heading` sections inside a single Markdown file (clean for single-file boards, but incompatible with Saved Views spanning multiple notes). — [ASSUMPTION based on standard Markdown PKM patterns] (confidence: medium)

## Market & Context

- **Current workaround in Spiti+**: Users simulate workflow stages today via `#tags` (e.g., `#todo`, `#waiting`, `#done`), subfolders, or `Notes` → `Cards` layout without grouping. Moving an item between stages requires opening the note, entering edit mode, and manually editing tags or frontmatter. — [source: `apps/ios/DESIGN.md`, `apps/ios/Spiti/SavedViewDetailView.swift`] (confidence: high)
- **Cost of doing nothing**: Household projects with multiple parallel workstreams (renovations, moving, travel planning, vendor quotes) remain harder to scan by stage ("what's parked vs. what we're actively deciding vs. what's done"), and Saved Views miss a visual stage-management mode that naturally complements List, Cards, Todos, and Calendar. — [ASSUMPTION] (confidence: medium)

## Data & Constraints

- **Plain-Markdown source of truth (Constitution Principle III)**: Any column state persisted on notes MUST remain human-readable and directly editable in YAML frontmatter (or plain Markdown) without proprietary binary metadata. — [source: `.specify/memory/constitution.md`] (confidence: high)
- **Household Control & Reversible Changes (Constitution Principles I & IV)**: Automated background mutations (like Fizzy's auto-close / auto-postpone) must be explicitly opt-in and reversible, never silently mutating household notes without user consent. — [source: `.specify/memory/constitution.md`] (confidence: high)
- **Multi-form-factor native UI (`apps/ios/DESIGN.md` & `AGENTS.md`)**: Spiti+ targets iOS 26.0+ (iPhone, iPad, Mac Catalyst) using native SwiftUI/UIKit controls and Liquid Glass chrome. Horizontal multi-column boards work naturally on Mac Catalyst and iPad, but compact iPhone screens require a deliberate mobile adaptation (e.g., Fizzy-style collapsed column strips / single expanded column / quick "Move to…" menu) so cards stay legible at Dynamic Type and Accessibility sizes. — [source: `apps/ios/DESIGN.md`, `AGENTS.md`] (confidence: high)
- **Read-only default & locked notes**: Existing unlocked notes open in `.reading` mode, though checklist items are directly toggleable; locked notes (`lock: true`) block all mutations. Moving a card on a Kanban board must respect note locks and produce a clean, CRDT-safe frontmatter update. — [source: `apps/ios/DESIGN.md`] (confidence: high)
- **Multi-client parity**: Household views in `.settings.json` sync across devices; adding a new view layout/presentation must decode gracefully (forward-compatible) on older or sibling clients. — [source: `apps/ios/Spiti/SavedViewModels.swift`] (confidence: high)

## Evidence Against the Idea

- **Notes vs. Todos mental-model split**: Spiti+ already has two distinct task representations — *notes* (one file per item/project with frontmatter) and *checkboxes* (inline todos inside notes). A Kanban view over notes won't automatically manage inline checklist items, while a Kanban view over inline checkboxes has no clean per-checkbox column property in standard Markdown. Building both at once risks confusion and scope bloat. — [source: `specs/034-saved-search-views/spec.md`, `apps/ios/Spiti/WorkspaceIndex.swift`] (confidence: high)
- **Mobile Kanban ergonomics**: Traditional multi-column drag-and-drop Kanban boards are notoriously cramped and frustrating on iPhone portrait screens (horizontal scroll vs. vertical scroll vs. drag gesture conflicts). Without a thoughtful mobile-first adaptation of Fizzy's folded columns, the feature could feel Mac-only. — [source: web search on Fizzy mobile Kanban UX, `apps/ios/DESIGN.md`] (confidence: high)
- **Risk of over-importing Fizzy's SaaS mechanics**: Fizzy's signature "auto-close stale cards" and "bubble up" features rely on server-side cron/timers and team-inbox semantics. Importing those into a local-first peer-synced household Markdown app adds background-write complexity and violates user expectations if notes silently change. — [source: `.specify/memory/constitution.md`, web search on Fizzy] (confidence: high)
- **UI & maintenance surface**: Adding a custom board layout + column config + drag-and-drop + mobile fallback adds meaningful SwiftUI surface area alongside List, Cards, Todos (3 layouts), Calendar (3 layouts), and Contacts. — [source: `apps/ios/Spiti/SavedViewModels.swift`] (confidence: medium)

## Gaps & Open Questions

- [NEEDS CLARIFICATION: Confirm the reference app is 37signals' Fizzy (not Basecamp's Card Table) and which Fizzy traits are must-haves vs. nice-to-haves (folded peripheral columns, Not Now / Maybe? / custom / Done defaults, color-coded columns, vs. auto-postpone/bubble-up).]
- [NEEDS CLARIFICATION: Should Kanban be a layout option under `Notes` (alongside `List` and `Cards`, grouping matching notes into columns) or a new top-level `SavedViewPresentation` (alongside `Notes`, `Todos`, `Calendar`, `Contacts`)?]
- [NEEDS CLARIFICATION: What backs column membership on a note — a dedicated frontmatter property (e.g., `status:` by default, configurable to any frontmatter property like `stage` or `priority`), `#tags`, or both?]
- [NEEDS CLARIFICATION: Should cards be notes only (one Markdown note = one card), or also support individual todos/checkboxes?]

## Sources

- Local repository: `.specify/assessments/kanban-view/intake.md`, `.specify/memory/constitution.md`, `specs/034-saved-search-views/spec.md`, `apps/ios/DESIGN.md`, `apps/ios/Spiti/SavedViewModels.swift`, `apps/ios/Spiti/SavedViewDetailView.swift`, `apps/ios/Spiti/NotesCardGridView.swift`, `apps/ios/Spiti/WorkspaceIndex.swift`
- Web search summaries (no direct unrecognized-host page fetches performed): 37signals Fizzy (`fizzy.do` / `basecamp/fizzy`) column workflow, folded columns, Not Now / Maybe? / Done triage, auto-close, and mobile Kanban UI patterns.
