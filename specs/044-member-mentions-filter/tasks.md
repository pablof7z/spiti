# Tasks: Member Mentions Tracking and Filtering

**Feature**: `044-member-mentions-filter`
**Worktree**: `/Users/pablofernandez/Work/household-044-member-mentions-filter`

## Phase 1 — Core Mention Parser & Indexing (US1, US2)

- [ ] T001 Create `apps/ios/Spiti/WorkspaceMentions.swift` with `WorkspaceMentionSpan` and `WorkspaceMentions.spans(in:roster:)` supporting structured `[@Label](household-member:<uuid>)` and plain-text `@handle` matching active non-hidden roster members, excluding emails, URLs, inline code, and fenced code blocks.
- [ ] T002 Update `apps/ios/Spiti/TodosModel.swift` (`WorkspacePageFilterMetadata`, `WorkspaceTodoItem`, `WorkspaceTodoPageGroup`, `WorkspaceTodoExtractor`) to use `WorkspaceMentions`, strictly separate `assignedMemberIDs` from `mentionedMemberIDs`, and compute `effectiveMentionedMemberIDs = nonChecklistMentionedMemberIDs ∪ itemMentionedIDs`.
- [ ] T003 Update `apps/ios/Spiti/CalendarModel.swift` (`WorkspaceCalendarItem`, `WorkspaceCalendarExtractor`) to carry separate `assignedMemberIDs` and `mentionedMemberIDs`.
- [ ] T004 Update `apps/ios/Spiti/WorkspaceIndex.swift` and `apps/ios/Spiti/WorkspaceStore.swift` to pass `roster: HouseholdRoster?` into `WorkspaceIndex.build(...)` / `PageCache.build(...)`, invalidate `PageCache` when roster handle signature changes, store separate `assignedMemberIDs` and `mentionedMemberIDs` on `WorkspaceEntrySummary`, and support `@<member>` lookup in `WorkspaceIndex.search`.

## Phase 2 — Saved Views, Evaluator & Native Filter UI (US1, US2, US4)

- [ ] T005 Update `apps/ios/Spiti/SavedViewModels.swift` to add `FilterField.mentions` (`"mentions"`) to `FilterField` and `FilterField.standardFields`.
- [ ] T006 Update `apps/ios/Spiti/SavedViewEvaluator.swift` to split `EvalTarget.memberIDs` into `assignedMemberIDs` and `mentionedMemberIDs`, evaluate `.assigned` strictly against `assignedMemberIDs`, and add `evaluateMentionsRule` evaluating strictly against `mentionedMemberIDs` (including dynamic `Me`, `in`/`notIn`, `exists`/`isEmpty`).
- [ ] T007 Update `apps/ios/Spiti/SavedViewFilterEditor.swift` to add `FilterBuilderCategory.mentions` (`"Mentions"`, SF Symbol `"at"`), native `mentionsPickerSection` (`List`/`Form` + `Section` + `Toggle(..., isOn:).toggleStyle(.switch)`), and natural-language filter pill summary.
- [ ] T008 Update `apps/ios/Spiti/SearchView.swift` (and any callers of `WorkspaceIndex.search` / `SavedViewEvaluator`) so Tier 1 `@<member>` search works cleanly.

## Phase 3 — Non-Tappable Inline Mention Styling (US3)

- [ ] T009 Update `apps/ios/Spiti/MarkdownProseParser.swift`:
  - Add `MarkdownReadInline.mention(displayText: String, traits: MarkdownInlineTraits)` and emit it for both `household-member:` links and plain-text member `@handles` (accepting optional `roster`).
  - In `MarkdownProseStyler.style(...)`, style both structured `household-member:` mentions (projected to `@Label`) and plain-text member `@handles` with `.foregroundColor` + `.segmentedPillColor` and exclude them from `styledLinks` so they are non-tappable.
- [ ] T010 Update `apps/ios/Spiti/MarkdownReadView.swift` to pass active roster into `MarkdownProseParser` and render `.mention` with styled non-tappable inline pill/tint (no underline, no `.link` URL attribute) on both iOS and Mac Catalyst.
- [ ] T011 Update `apps/ios/Spiti/SegmentedProseTextView.swift` (and callers) to pass active roster into `MarkdownProseStyler` so plain-text `@handle` member mentions render styled and non-tappable in edit mode.

## Phase 4 — CLI Search Parity & Xcode Project Sync (US4)

- [ ] T012 Update `apps/backend/src/control_socket.rs` to include roster `members` (`id`, `name`, `active`, `hidden`) in `ControlRequest::SearchSnapshot`.
- [ ] T013 Update `apps/backend/scripts/build-search-engine.sh` to symlink `WorkspaceMentions.swift` into `build/spiti-search`, and update `apps/backend/search-engine/main.swift` to decode optional `members` and pass `HouseholdRoster` to `WorkspaceIndex.build(...)`.
- [ ] T014 Regenerate `apps/ios/Spiti.xcodeproj` with `xcodegen generate --spec apps/ios/project.yml` and verify `python3 apps/ios/scripts/check-ios-guardrails.py`.

## Phase 5 — Comprehensive Tests & Interrogation

- [ ] T015 Add `apps/ios/SpitiTests/WorkspaceMentionsTests.swift` covering structured + plain `@handle` parsing, punctuation, case insensitivity, emails, URLs, inline/fenced code, non-member handles, hidden/inactive members, and ambiguous first names.
- [ ] T016 Add tests in `apps/ios/SpitiTests/SavedViewsTests.swift` covering `Mentions` filter (`in`/`notIn`/`exists`/`isEmpty`/`Me`), strict decoupling from `Assigned`, `Assigned: Me OR Mentions: Me`, page-to-todo mention inheritance, `PageCache` roster invalidation, and a positive `UIHostingController` runtime UIKit hierarchy test for `SavedViewFilterCriterionView(field: .mentions, ...)`.
- [ ] T017 Add tests in `apps/ios/SpitiTests/SegmentedEditorTests.swift` verifying non-tappable styled member mentions (both structured and plain-text) in edit mode (`MarkdownProseStyler` / `UITextView`) and read mode (`MarkdownReadView` / `MarkdownProseParser`).
- [ ] T018 Add CLI search parity tests in `apps/backend/search-engine/Tests/SavedQueryTests.swift` and `apps/backend/tests/search_cli.py`.
- [ ] T019 Run all test suites (`SpitiTests`, `SavedQueryTests`, `cargo test`, `search_cli.py`, `check-ios-guardrails.py`), run adversarial interrogation, fix any verified findings, and re-verify.
