# Phase 0 Research & Design Decisions: Workspace Calendar View

**Feature**: `016-calendar-view`  
**Date**: 2026-12-08  
**Spec**: [spec.md](spec.md)

## 1. Shared Filter Architecture Between Todos and Calendar

- **Decision**: Extract a single shared filtering layer (`WorkspaceFilterModel.swift` + `WorkspaceFilterUI.swift`) used identically by both `TodosView` and `CalendarView`, keeping backwards-compatible `typealias` definitions (`TodoFilterState`, `TodoDueFilter`, `TodoPersonFilter`, `TodoScopeFilter`, `TodoPathPatternFilter`, `TodoPropertyFilter`, `WorkspaceTodoPageOption`) so existing unit tests and call sites keep compiling cleanly.
- **Rationale**:
  - `TodosModel.swift` and `TodosView.swift` currently hold the entire filter model (`TodoFilterState`), facet matching logic (`matchesScope`, `matchesDue`, `matchesPerson`, `matchesPageMetadata`, `TypoQuery`), active removable pill bar (`ActiveFilterChip` + `TagFlowLayout`), and `TodosFilterSheet` (`Tags` multi-select checkboxes, `Due`, `Person`, `Scope` + specific-page picker).
  - Pablo explicitly asked for "the exact same filters (ideally the same code) as todo." Extracting:
    1. `WorkspaceFilterState` + `WorkspaceFilterFacets` + `WorkspaceFilterMatcher` (pure Swift predicates & page metadata extractor),
    2. `WorkspaceFilterQueryParser` (shared parameter parser for `[[todo:...]]` and `[[calendar:...]]` links), and
    3. `WorkspaceFilterButton`, `WorkspaceActiveFilterChips`, `WorkspaceFilterSheet`, and `WorkspaceFilterHelpers` (shared SwiftUI controls parameterized only by `accessibilityIDPrefix`)
    eliminates every line of duplicated filter logic and guarantees that future filter additions automatically benefit both views.
- **Alternatives considered**:
  - *Copy-pasting `TodosFilterSheet` and `TodoFilterState` into `CalendarView`*: Rejected — violates the explicit "ideally the same code" requirement and risks immediate drift between Todos and Calendar filter behavior.
  - *Generic protocol over `WorkspaceTodoSnapshot` and `WorkspaceCalendarSnapshot`*: Unnecessarily abstract; a concrete `WorkspaceFilterFacets` value struct produced by both snapshots is simpler, faster, and easier to test.

## 2. Frontmatter Parsing for `date`, `due`, and `date-range`

- **Decision**: Extend `NoteDocument.swift` to treat `date` and `date-range` as first-class recognized frontmatter properties alongside `due`, supporting both unquoted and quoted YAML values without triggering `hasUnsupportedProperties`.
- **Rationale**:
  - In `NoteDocument.swift`, `typedValuePattern` (`\d{4}-\d\d?-\d\d?(?:[Tt ].*)?`) intentionally returns `row.value = nil` for unquoted YAML dates so YAML scalars aren't mistaken for plain strings. Today, only `due`, `pinned`, and `lock` are exempted from `hasUnsupportedProperties` and read via `extractRawValue(from:)`.
  - Without recognizing `date` and `date-range` in `NoteDocument`, any note containing `date: 2026-12-15` or `date-range: 2026-12-15 to 2026-12-18` would show a false `"Other frontmatter properties are preserved in the file."` warning in `InlinePropertiesPanel`, and `document.customProperties` would skip them entirely.
  - Recognizing `date` (`YYYY-MM-DD`, always whole-day even if a hand-written timestamp suffix is present) and `date-range` (date-only inclusive spans and timed start/end intervals) in `NoteDocument` solves both calendar indexing and native inline editing in `NotePropertiesView` cleanly.
  - **Tolerant `date-range` input syntax**:
    - Separators: ` to `, `..`, ` / ` or `/` (ISO 8601 interval), ` - `, ` – `, or inline YAML array `[start, end]`.
    - Endpoints: `YYYY-MM-DD`, `YYYY-MM-DD HH:MM`, `YYYY-MM-DDTHH:MM`, optional `:SS` seconds, and same-day end-time shorthand (`2026-12-15 09:30 - 11:00` or `2026-12-15 09:30 to 11:00`).
    - Validation: calendar-valid dates (rejects `2026-02-30`), valid 24h times (`00:00`–`23:59`, plus `24:00` end-of-day), and non-inverted endpoints (`end >= start`). Invalid values are safely ignored without mutating the file.
  - **Canonical output syntax** (when edited via `NotePropertiesView`):
    - `date: YYYY-MM-DD`
    - `date-range: YYYY-MM-DD to YYYY-MM-DD` (all-day)
    - `date-range: YYYY-MM-DD HH:MM to YYYY-MM-DD HH:MM` (timed)
- **Alternatives considered**:
  - *Multi-line YAML mapping (`date-range:\n  start: ...\n  end: ...`)*: Rejected as primary format because `NoteDocument`'s single-line row parser deliberately marks multi-line YAML frontmatter as `.opaque` (uneditable) to preserve safety. Single-line `date-range: 2026-12-15 09:30 to 2026-12-15 11:00` stays 100% editable in Spiti+ and immediately readable in Obsidian/Opensidian/plain text.
  - *Single combined `date` property replacing `date-range`*: Rejected — Pablo explicitly specified the three distinct frontmatter keys: `date`, `due`, and `date-range`.

## 3. Multiple Date Fields on One Note

- **Decision**: Emit one `WorkspaceCalendarItem` per valid present date field (`date`, `due`, `date-range`) on a page, keyed by deterministic ID `"\(pagePath)#\(kind.rawValue)"`.
- **Rationale**: A project or trip note frequently has both a deadline (`due: 2026-12-10`, e.g., book tickets) and an event span (`date-range: 2026-12-20 to 2026-12-24`). Dropping one would silently hide either the deadline or the trip. Keeping each field distinct also lets the `Due` filter match accurately while each item links straight to the source page.
- **Alternatives considered**:
  - *Precedence rule (`date-range` > `date` > `due`)*: Rejected — silently hides real deadlines on dated events.

## 4. Navigation Placement Across Mac, iPad, and iPhone

- **Decision**:
  - **Mac Catalyst & iPad regular-width sidebar** (`WorkspaceSidebarOutlineView` + `WorkspaceSplitView`): Top section becomes `[.home, .calendar, .todos, .contacts, .search]` directly above `Pinned` and `Notes`. Keyboard shortcuts in `SpitiCommands` become `⌘1` Home, `⌘2` Calendar, `⌘3` Todos, `⌘4` Contacts, `⌘5` Search (preserving `⌘K` and `⇧⌘F` for Search and `⌘[`/`⌘]` for sidebar history).
  - **iPhone compact `TabView`**: Keep the 3-tab bottom bar (`Home`, `Contacts`, trailing `Search` role tab) unchanged; reach **Calendar** via inline `[[calendar:...]]` links (plus `[...]` → **Insert** → **Calendar Link** and starter `/README.md` for new workspaces) and a quick **Calendar** shortcut directly above **Todos** in empty **Search**.
- **Rationale**:
  - Directly honors Pablo's exact placement: *"on the mac we link it under Home ... TODO view we'll also link from here, under Calendar."*
  - Keeps iPhone's compact tab bar uncluttered (HIG 2–5 primary tabs, preserving Spec 015's unified Home + Contacts + Search separation) while guaranteeing 1-tap Calendar reachability on iPhone even for upgraded workspaces whose `/README.md` is untouched.
  - Both `.calendar` and `.todos` become first-class `WorkspaceSidebarSelection` cases participating in `sidebarHistory` (`⌘[` / `⌘]`) and preserving `detailNavPath` drill-down (`Calendar → Source Page → Back to Calendar`).
- **Alternatives considered**:
  - *Adding a 4th Calendar tab on compact iPhone*: Rejected — Pablo specifically scoped the sidebar placement to Mac ("on the mac we link it under Home") and Spec 015 deliberately simplified the compact tab bar.
  - *Gating sidebar Calendar/Todos behind `#if targetEnvironment(macCatalyst)` only*: Rejected — iPad regular width shares `WorkspaceSplitView` / `WorkspaceSidebarOutlineView` identically with Mac Catalyst, and showing Calendar and Todos there avoids platform inconsistency without adding complexity.

## 5. UX Heuristics & Apple HIG Review for Week & Month Views

- **Decision**: Build native SwiftUI adaptive **Week** and **Month** views modeled directly on Apple Calendar (macOS Calendar on regular width; iOS Calendar on compact width and Accessibility Dynamic Type sizes), with zero third-party calendar libraries and 100% iOS 17.5+ / Mac Catalyst 14.5+ API compatibility.
- **UX Heuristics checks applied**:
  - *Krug's "Don't Make Me Think" & Trunk Test*: Clear `"Calendar"` navigation title, native segmented `Week | Month` picker, explicit period header (`December 2026` / `Dec 7 – 13, 2026`) with `<` / `>` chevrons and `Today` button, and distinct visual icons + text labels for `Due` (`flag.fill` / `"Due"`), whole-day `date` (`calendar`), and timed `date-range` (`clock` / `"09:30 – 11:00"`).
  - *Nielsen #1 (Visibility of System Status)*: Summary footer shows active item count in the current period and total matching items; if the current week/month has zero items while other periods have matching items, a one-tap `"Jump to [Next/Nearest Date]"` button prevents users from thinking items vanished.
  - *Nielsen #4 (Consistency & Standards)*: Exact same `.searchable`, toolbar `Filter` button, `WorkspaceFilterSheet`, `ActiveFilterChip` pills, and `Reset Filters` empty state as `TodosView`. Respects `Calendar.current.firstWeekday` and locale 12h/24h time formatting.
  - *Nielsen #7 (Flexibility & Efficiency)*: Persisted `Week`/`Month` mode in `UserDefaults` (isolated by `SPITI_UI_REVIEW_ID`), `Today` quick jump, and `⌘1`–`⌘5` / `⌘[` / `⌘]` navigation on Mac/iPad.
- **iOS HIG checks applied**:
  - *Adaptive layout*:
    - **Month (Regular width, standard type)**: 7-column full month grid with up to 3 interactive event pills per day cell (multi-day spans styled across every covered day) + `"+N more"` day-overflow popover/sheet so nothing is ever clipped or unreachable.
    - **Month (Compact iPhone OR Accessibility Dynamic Type)**: Compact 7-column month grid (≥ 44pt day hit targets with today/selected rings and semantic dots) paired with a scrollable **Selected Day Agenda** list underneath showing full multi-line titles, icons, kind/time labels, folder, and `#tags`.
    - **Week (Regular width, standard type)**: 7-column weekday header + pinned **All-Day & Due** band (spanning multi-day ranges across columns) + scrollable 24-hour timeline grid (auto-scrolled to 08:00 or earliest timed event, current-time indicator line, side-by-side layout for overlapping timed events).
    - **Week (Compact iPhone OR Accessibility Dynamic Type)**: 7-day interactive week strip (≥ 44pt day targets with dots) paired with a scrollable full-week chronological list grouped by day (all-day/due first, then timed items with crisp time badges) so the entire week is scannable without squeezing 7 narrow columns onto 375pt.
  - *Color, Contrast & Accessibility*: Semantic `Color(.systemBackground)`, `Color(.secondarySystemGroupedBackground)`, `Color.spitiAccent`, `HighContrastTint.overdueText`, `HighContrastTint.todayText`, `HighContrastTint.linkText`, `HighContrastTint.secondaryText`. Never convey `Due`, `Overdue`, or `Today` by color alone—always pair with SF Symbol + label. Every interactive target ≥ 44×44pt, full VoiceOver labels/values/hints, and `reduceMotion` honored on transitions.
  - *iOS 17 Deployment Target Verification*: Uses only iOS 17.0+ SwiftUI primitives (`Picker(.segmented)`, `ScrollViewReader`, `LazyVGrid`, `Grid`, `ContentUnavailableView`, `.searchable`, `DatePicker`, `.sheet`, `.popover`) — zero iOS 18-only APIs required.
- **Alternatives considered**:
  - *Using `UICalendarView` (UIKit) for Month*: `UICalendarView` only supports small dot/custom view decorations beneath day numbers and cannot render macOS-style multi-day event pills across columns or unify cleanly with SwiftUI Week view and Dynamic Type AXXXL reflow. A clean pure-SwiftUI `LazyVGrid` Month grid + Week layout gives full control over multi-day spans, pills, accessibility labels, and Light/Dark/AXXXL rendering on both iOS and Mac Catalyst.
  - *Adding Day and Year views right now*: Out of scope — Pablo explicitly specified `Week, Month`. Keeping the segmented switcher focused on two clear options avoids unnecessary complexity while keeping `CalendarViewMode` cleanly extensible later.
