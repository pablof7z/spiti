# Phase 0 Research: Member Mentions Tracking and Filtering

**Feature**: `044-member-mentions-filter`
**Date**: 2026-12-15

## Decisions & Rationale

### 1. Single Canonical Member-Mention Parser (`WorkspaceMentions`)
- **Decision**: Introduce a single canonical parser `WorkspaceMentions` (in `apps/ios/Spiti/WorkspaceMentions.swift`, compiled into both `Spiti` and `spiti-search-engine`) mirroring `WorkspaceHashtags` (`WorkspaceIndex.swift`). It extracts both:
  1. **Structured member mentions**: `\[@([^\[\]\r\n]+)\]\(household-member:([0-9a-fA-F-]{36})\)` → resolves to `(memberID: UUID, displayName: String, range: NSRange)`.
  2. **Plain-text member `@handle` mentions**: `@<token>` preceded by start-of-string or a non-alphanumeric delimiter (`^|[\s(\[{,:;—–-]`), excluding email addresses (preceded by word/email characters), inline code spans (`` `...` ``), fenced code blocks, Markdown link URLs (`](...)`), bare URLs (`https?://...`), and ranges already covered by structured mentions. Trailing punctuation (`,`, `.`, `:`, `;`, `?`, `!`, `)`, `]`, `}`) is stripped before handle matching.
- **Rationale**: Mirrors the `single-hashtag-parser` architecture already proven in `WorkspaceHashtags` and enforced by `check-ios-guardrails.py`. Sharing one parser across `WorkspaceIndex`, `TodosModel`, `CalendarModel`, `MarkdownProseParser`, `MarkdownProseStyler`, and `spiti-search-engine` guarantees the editor, reader, Search, Saved Views, and CLI never disagree on what counts as a member mention (FR-012).
- **Alternatives considered**:
  - *Separate regexes in `TodosModel`, `NoteMarkdown`, and `MarkdownProseParser`*: Rejected — causes drift between what is styled in the editor/reader and what matches in Saved Views.
  - *Indexing arbitrary non-member `@tokens`*: Rejected per Pablo's locked scope decision ("scope is only member handles").

### 2. Roster Handle Matching Rules for Plain-Text `@handle`
- **Decision**: Match plain-text `@handle` tokens case-insensitively against active, non-hidden members in `HouseholdRoster`:
  - Exact case-insensitive match against `member.name` (when single-word, e.g. `"Pablo"` → `@Pablo`, `@pablo`), or against the member's normalized handle (lowercased, spaces collapsed/stripped, e.g. `"Pablo Fernandez"` → `@pablofernandez` or `@pablo-fernandez`), or against an unambiguous first-name token when no other active member shares that first name.
  - Hidden (`member.hidden == true`) or inactive (`member.active == false`) members are excluded from plain-text handle matching (matching `HouseholdRoster.choices`), while structured `household-member:<uuid>` mentions retain their stable UUID identity.
  - Ambiguous plain-text tokens (e.g. two active members with the same first name when typing only `@Alex`) do not falsely match both unless the full handle disambiguates.
  - When no roster is supplied (e.g. unit tests without roster or unlinked workspace), structured `household-member:<uuid>` mentions still extract cleanly and plain-text handle resolution degrades safely to empty without crashing.
- **Rationale**: Keeps plain-text Markdown natural (`hello, @Pablo`), handles renames gracefully for structured mentions without rewriting files (FR-004), and avoids cross-group or hidden-member leakage.
- **Alternatives considered**:
  - *Adding a new `handle` field to `HouseholdMember` CRDT schema*: Rejected — unnecessary schema migration; deriving normalized handles from `HouseholdMember.name` works immediately for all existing households.

### 3. Strictly Decoupling `Mentions` from `Assigned`
- **Decision**: Separate `assignedMemberIDs` and `mentionedMemberIDs` across `WorkspacePageFilterMetadata`, `WorkspaceEntrySummary`, `WorkspaceTodoItem`, `WorkspaceCalendarItem`, and `SavedViewEvaluator.EvalTarget`:
  - `EvalTarget.assignedMemberIDs`: populated **only** from explicit assignment (`document.assignedTo` on the note or linked child todo note). Body/item `@mentions` MUST NOT be merged into `assignedMemberIDs`.
  - `EvalTarget.mentionedMemberIDs`: populated **only** from `WorkspaceMentions` (structured + plain-text member mentions). Explicit `Assigned to` frontmatter MUST NOT be merged into `mentionedMemberIDs`.
  - **Todo inheritance**: In `TodosModel`, each `WorkspaceTodoItem` computes `effectiveMentionedMemberIDs = pageMetadata.nonChecklistMentionedMemberIDs.union(itemMentionedIDs)`, matching `effectiveTags = metadata.nonChecklistTagSet.union(itemTags)` (FR-008).
- **Rationale**: Directly implements FR-005 and Pablo's explicit rule ("mentions is not assignment. Different things."). Eliminates the current bug where `WorkspacePageFilterMetadata.extract` merges `bodyMentionedMemberIDs` into `effectiveMemberIDs` evaluated by `evaluateAssignedRule`.
- **Alternatives considered**:
  - *Keeping a combined `memberIDs` field*: Rejected — makes it impossible to filter `Assigned: Me` without body mentions leaking in.

### 4. Query Schema, Saved Views, Search Tier 1, and CLI Search Parity
- **Decision**:
  - Add `case mentions` (`rawValue: "mentions"`) to `FilterField` in `SavedViewModels.swift` (included in `FilterField.standardFields` alongside `.assigned` and `.tags`, supporting operators `.inList`, `.notInList`, `.equals`, `.notEquals`, `.exists`, `.isEmpty`, and dynamic `SavedViewAssigneeToken.currentUser` / `"me"`).
  - Add `evaluateMentionsRule` in `SavedViewEvaluator.swift` evaluating against `target.mentionedMemberIDs` (no `"unassigned"` token — empty mentions are expressed via `.isEmpty` / "No mentions").
  - **Search Tier 1 (`@<member>`)**: In `WorkspaceIndex.search` and `SearchView`, recognize leading `@<query>` (parallel to `#<query>`) to match entries whose `mentionedMemberIDs` contain any active member matching `<query>`, without exposing boolean/rule chrome (FR-007).
  - **CLI Search Parity (`spiti-search-engine` + `control_socket.rs`)**: Extend `ControlRequest::SearchSnapshot` in `apps/backend/src/control_socket.rs` to include `"members": [{ "id": ..., "name": ..., "active": ..., "hidden": ... }]` from `entry.peer.roster()`, and update `apps/backend/search-engine/main.swift` to decode optional `members` and construct a `HouseholdRoster` passed to `WorkspaceIndex.build(..., roster:)` and `SavedViewEvaluator.Context(...)`.
- **Rationale**: Guarantees 100% parity between in-app Saved Views and `spiti search` CLI queries (FR-011, SC-004), including plain-text `@Pablo` mentions in CLI snapshots.
- **Alternatives considered**:
  - *Only supporting structured UUID mentions in CLI Search*: Rejected — violates FR-011 and SC-004 when notes contain plain `hello, @Pablo`.

### 5. Native UI Surface & Non-Tappable Inline Mention Styling
- **Decision**:
  - **Filter Builder (`SavedViewFilterEditor.swift`)**: Add `case mentions` to `FilterBuilderCategory` (`title: "Mentions"`, `systemImage: "at"`). Reuse the exact existing native SwiftUI `Form` / `List` + `Section` + `Toggle(..., isOn:).toggleStyle(.switch)` controls inside the existing `.popover` (iPad/Mac) / `.sheet` (iPhone) criterion editor, showing `Current user` (`person.fill`), `Any mention` / `No mentions` presence switches, and each active roster member (`Toggle` with `ContactAvatarBadge`). Zero custom list mimics or custom material chrome.
  - **Edit Mode (`MarkdownProseParser.swift` → `MarkdownProseStyler`, `SegmentedProseTextView.swift`)**:
    - For structured `household-member:` links: project to `@Label`, apply existing `.foregroundColor` + `.segmentedPillColor` pill attributes, and **do not** register in `links` (so tapping places the cursor normally rather than opening a link editor or navigating).
    - For plain-text member mentions (via `WorkspaceMentions.spans(in:roster:)` excluding code/links/HTML): apply the exact same `.foregroundColor` + `.segmentedPillColor` pill attributes (mirroring `WorkspaceHashtags.spans`).
    - Keep `SegmentedAutocompletePopover` unchanged — `@` autocomplete continues inserting structured member mentions and page links as today.
  - **Read Mode (`MarkdownProseParser.swift` → `MarkdownReadInline`, `MarkdownReadView.swift`)**:
    - Add `case mention(displayText: String, traits: MarkdownInlineTraits)` to `MarkdownReadInline`.
    - Convert both `household-member:` links and plain-text member `@handles` into `.mention(...)` inlines.
    - Render `.mention` in both `buildAttributedString` (iOS `SwiftUI.Text`) and `buildNSAttributedString` (Mac Catalyst `MacSelectableLinkTextView` / `UITextView`) with styled accent color + subtle tinted background pill (no `.underlineStyle`, no `.link` URL attribute), so tapping never triggers link navigation (FR-009, SC-005).
- **Rationale**: Directly matches Pablo's screenshots and requirement #3 ("styled. not tappable -- but it's already styled and already has the autocomplete"), fixing the read-mode bug where `@Pablo` previously rendered as an underlined tappable link.
- **Alternatives considered**:
  - *Leaving structured mentions in `styledLinks` and ignoring taps*: Rejected — still causes link-cursor hover, underline styling in read mode, and accidental link-editor popovers in edit mode.
