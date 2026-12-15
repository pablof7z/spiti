# Idea Research: File Mentions Tracking and Filtering

- **Slug**: mentions-filter
- **Created**: 2026-12-14
- **Evidence confidence (overall)**: medium

## Users & Demand

- Direct request from Pablo (project owner) to track mentions in files so any mention (explicitly citing plain text like `"hello, @user1"`) can be used as a filter — [source: user input in `intake.md`] (confidence: high)
- Spiti+ household notes are edited across multiple surfaces: the native iOS/Mac app, CLI/agent workflows (`specs/038-spiti-cli-batches`, `specs/040-spiti-tree-edit`), and plain Markdown editors (e.g. Opensidian). Outside the iOS `@` autocomplete popover, users and agents naturally write plain `@name` / `@user1` rather than UUID-backed Markdown links — [source: codebase & `specs/039-spiti-cli-search/spec.md`, `specs/034-saved-search-views/spec.md`] (confidence: high)
- Household members already use Saved Views (`specs/034-saved-search-views/spec.md`) to slice notes, todos, calendar items, and contacts by facets such as `#tags`, `Assigned`, `Path`, and dates — [source: `specs/034-saved-search-views/spec.md`] (confidence: high)
- Specific frequency of non-roster `@mentions` (e.g. external people, agents, contacts, or plain `@handles` in real household notes) is not measured in this repo — [source: ASSUMPTION] (confidence: low)

## Prior Art

- **Existing structured member mentions (internal)**: `HouseholdRoster.swift` formats member mentions as `[@Name](household-member:<uuid>)`. `NoteMarkdown.swift:60-61` and `WorkspacePageFilterMetadata.extractMentions` (`TodosModel.swift:522-524, 609-618`) extract *only* this UUID-linked syntax. Plain-text `@user1` is completely ignored — [source: `apps/ios/Spiti/TodosModel.swift`, `apps/ios/Spiti/NoteMarkdown.swift`, `apps/ios/Spiti/HouseholdRoster.swift`] (confidence: high)
- **Existing `@` autocomplete (internal)**: Typing `@` in the iOS Segmented editor (`SegmentedAutocompletePopover.swift:89-130`) suggests both **household members** (inserted as `[@Name](household-member:<uuid>)`) and **workspace pages** (inserted as relative Markdown links `[Title](path.md)`). Page links inserted via `@` are not tracked as mentions at all — [source: `apps/ios/Spiti/SegmentedAutocompletePopover.swift`] (confidence: high)
- **Existing filter conflation with `Assigned` (internal)**: `SavedViewModels.swift:245-246` defines `FilterField.standardFields` as `[.type, .status, .assigned, .path, .tags, .due, .date, .createdAt, .updatedAt, .text]` — there is no `mentions` field. Instead, `WorkspacePageFilterMetadata.extract` (`TodosModel.swift:563-566`) merges `bodyMentionedMemberIDs` and `assignedToMemberID` into a single `effectiveMemberIDs` set evaluated by `evaluateAssignedRule` (`SavedViewEvaluator.swift:507-550`). Consequently: (a) plain `@user1` cannot be filtered at all, (b) non-member/arbitrary `@mentions` cannot be filtered, and (c) users cannot distinguish "mentioned in a note" from "assigned to a member" — [source: `apps/ios/Spiti/SavedViewModels.swift`, `apps/ios/Spiti/SavedViewEvaluator.swift`, `apps/ios/Spiti/TodosModel.swift`] (confidence: high)
- **Existing hashtag indexing & filtering (internal)**: `WorkspaceHashtags` (`WorkspaceIndex.swift:61-108`) provides a single canonical parser (enforced by guardrail `single-hashtag-parser` in `AGENTS.md`) that extracts `#tag` spans while excluding code spans, Markdown link URLs, and bare URLs. Extracted tags power `WorkspaceIndex.allTags`, Tier 1 quick chips, Tier 2/3 include/exclude filters, and todo-item inheritance (`effectiveTags`) — [source: `apps/ios/Spiti/WorkspaceIndex.swift`, `AGENTS.md`] (confidence: high)
- **Unified Saved Views + CLI Search schema (internal)**: `specs/039-spiti-cli-search/spec.md` specifies that Spiti CLI search and Saved Views share one query schema and evaluator — [source: `specs/039-spiti-cli-search/spec.md`] (confidence: high)
- **External prior art (Notion, Obsidian, Linear, GitHub)**: Tools generally separate *assignment* (ownership) from *mentions* (references/visibility). Plain-text Markdown tools (Obsidian, Logseq) index `@handle` tokens or `[[Page]]` links uniformly for filtering/backlinks, while avoiding false positives inside email addresses (`a@b.com`), code spans, and URLs — [source: ASSUMPTION / general industry practice] (confidence: medium)

## Market & Context

- **Current workaround**: Users can type `@user1` into the free-text search box (`text` filter), which does a substring match across note bodies (`SavedViewEvaluator.swift` / `WorkspaceIndex.swift:511-514`).
- **Why free-text search falls short**: Free-text search cannot list available mentions as filterable chips/facets, cannot compose multi-value include/exclude (`in` / `not in` / `exists` / `is empty`) rules cleanly in Saved Views, cannot unify plain `@user1` with structured `[@user1](household-member:<uuid>)` mentions, and suffers from false positives (e.g. matching email addresses or code blocks) — [source: `apps/ios/Spiti/WorkspaceIndex.swift`, `apps/ios/Spiti/SavedViewEvaluator.swift`] (confidence: high)

## Data & Constraints

- **Markdown source-of-truth constraint**: Constitution Principle III requires Markdown files to remain human-readable and editable by household members. Requiring opaque UUID link syntax for every mention breaks natural plain-text authoring — [source: `.specify/memory/constitution.md`] (confidence: high)
- **Single-parser guardrail precedent**: `AGENTS.md` enforces single-parser boundaries (e.g., `single-hashtag-parser`) so indexing, editor styling, and search evaluation never disagree on what counts as a token — [source: `AGENTS.md`] (confidence: high)
- **Parsing ambiguity / false positives**: `@` appears in email addresses (`alice@example.com`), code blocks/spans, URLs (`https://x.com/@handle`, `mailto:`), and punctuation-wrapped prose (`"hello, @user1"`, `(@user1)`). Any plain `@` extractor must exclude emails, code, and URLs — [source: `apps/ios/Spiti/WorkspaceIndex.swift` (same exclusion pattern used by `WorkspaceHashtags`)] (confidence: high)
- **Multi-surface parity**: Changes to the `FilterField` query schema affect both iOS/Mac Saved Views (`SavedViewModels.swift`, `SavedViewEvaluator.swift`, `SavedViewFilterEditor.swift`) and Spiti CLI Search (`specs/039-spiti-cli-search/spec.md`), plus Android parity when applicable — [source: `specs/039-spiti-cli-search/spec.md`, `AGENTS.md`] (confidence: high)

## Evidence Against the Idea

- **Free-text search already finds literal `@user1`**: For rare, ad-hoc lookups of a single handle, typing `@user1` into Search already returns notes containing that substring without adding a new index field or UI facet — [source: `apps/ios/Spiti/WorkspaceIndex.swift:511-514`] (confidence: high)
- **Filter UI complexity**: `specs/034-saved-search-views/spec.md` explicitly prioritizes keeping Search simple for non-technical household members (Tier 1 casual lookup, Tier 2 structured facets). Adding another top-level facet (`Mentions`) alongside `Assigned` and `Tags` risks confusing casual users about the difference between `Assigned` and `Mentions` — [source: `specs/034-saved-search-views/spec.md`] (confidence: high)
- **Scope creep into identity resolution / notifications / backlinks**: "Any type of mention" could easily balloon into a full graph/backlinks engine, contact-linking resolver, `@mention` notification system, or handle-to-UUID aliasing table if not sharply bounded — [source: codebase inspection of `SegmentedAutocompletePopover.swift` and `HouseholdRoster.swift`] (confidence: medium)

## Gaps & Open Questions

- [NEEDS CLARIFICATION: Which mention forms should be unified under "mentions" — plain `@handle` + structured `[@Name](household-member:<uuid>)` only, or also `@`-inserted page/contact links (`[Title](path.md)`) and frontmatter person fields?]
- [NEEDS CLARIFICATION: Should `Mentions` be a separate filter field from `Assigned`, or should plain `@name` mentions matching a roster member also satisfy `Assigned` (or vice versa)?]
- [NEEDS CLARIFICATION: Should plain `@user1` tokens also get inline visual styling/tap-to-filter in the note reader/editor (like `#hashtags`), or is indexing + filtering sufficient for v1?]

## Sources

- Local repository files (read-only): `apps/ios/Spiti/TodosModel.swift`, `apps/ios/Spiti/WorkspaceIndex.swift`, `apps/ios/Spiti/SavedViewModels.swift`, `apps/ios/Spiti/SavedViewEvaluator.swift`, `apps/ios/Spiti/NoteMarkdown.swift`, `apps/ios/Spiti/SegmentedAutocompletePopover.swift`, `apps/ios/Spiti/HouseholdRoster.swift`, `specs/034-saved-search-views/spec.md`, `specs/039-spiti-cli-search/spec.md`, `.specify/memory/constitution.md`, `AGENTS.md` (policy: local repo)
