# Feature Specification: Member Mentions Tracking and Filtering

**Feature Branch**: `044-member-mentions-filter`

**Created**: 2026-12-14

**Status**: Draft

**Input**: User description: "Track household member mentions in Markdown files (both structured mentions from existing @ autocomplete and plain-text @handle mentions like 'hello, @user1') so any member mention in a file can be used as a dedicated Mentions filter in Search, Saved Views, and CLI Search. Scope is household member handles only (no linked pages/contacts). Mentions and Assigned are strictly separate concepts (body/item mentions must not count as assignment, and assignment must not count as a mention). Member mentions stay styled inline and non-tappable."

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Track and Filter Notes by Member Mentions (Priority: P1)

As a household member, I want Spiti+ to recognize every household member mention in a note — whether inserted via the `@` autocomplete picker or typed directly as plain text like `hello, @Pablo` — and let me filter by **Mentions** in Search and Saved Views, so I can quickly find every note referencing a household member without relying on noisy text search.

**Why this priority**: Recognizing both autocomplete-inserted and plain-text member mentions and exposing them as a filter is the core value of this feature. Without it, mentions written outside the picker (or by external Markdown editors and agents) cannot be filtered reliably.

**Independent Test**: Create three household notes: one containing an autocomplete-inserted member mention for Pablo, one containing plain text `hello, @Pablo`, and one containing an email address `pablo@example.com` and code `` `@Pablo` ``. Open Search, filter by **Mentions: Pablo** (or **Mentions: Me** when signed in as Pablo), and verify that both the autocomplete-mention note and the plain-text `@Pablo` note appear while the email/code note is excluded.

**Acceptance Scenarios**:

1. **Given** a household note contains a plain-text member mention such as `hello, @Pablo`, **When** a member filters Search by **Mentions** matching Pablo (or `Me` when viewing as Pablo), **Then** the note appears in the results.
2. **Given** a household note contains a structured member mention inserted through the `@` autocomplete picker, **When** a member filters Search by **Mentions** matching that member, **Then** the note appears in the results alongside notes using plain-text `@handle` mentions for that same member.
3. **Given** a member types `@Pablo` directly in Search, **When** results load, **Then** notes mentioning Pablo are surfaced immediately without exposing advanced query syntax.
4. **Given** a member selects multiple members in the **Mentions** filter (for example, include Pablo and Eleni, or exclude Pablo, or filter for "has any mention" / "no mentions"), **When** the filter evaluates, **Then** multiple included members match if any of them is mentioned (OR), excluded members reject any item mentioning them (NOT), and `Mentions` combines with other active facets using AND.

---

### User Story 2 - Separate Mentions from Assignment (Priority: P1)

As a household member, I want **Mentions** and **Assigned** to be completely separate concepts, so mentioning `@Pablo` in a note or checklist item does not treat the item as assigned to Pablo, and assigning a note or todo to Pablo does not treat it as mentioning him unless he is also mentioned in the text.

**Why this priority**: Conflating mentions with assignment breaks both workflows: users cannot build an "Assigned to me" task list without unrelated notes where they were merely mentioned leaking in, and cannot build a "Mentions me" view without assignment noise.

**Independent Test**: Create Note A assigned to Pablo with no `@Pablo` text in the body, and Note B unassigned with `hello, @Pablo` in the body (and a checklist item `- [ ] Call plumber @Pablo` with no assignee). Filter by **Assigned: Pablo** and verify only Note A appears. Filter by **Mentions: Pablo** and verify only Note B (and its checklist item in a Todos view) appears.

**Acceptance Scenarios**:

1. **Given** a note or checklist item mentions `@Pablo` (either structured or plain text) but is not explicitly assigned to Pablo, **When** a member evaluates an **Assigned: Pablo** filter or Saved View, **Then** that note or checklist item is NOT included.
2. **Given** a note or checklist item is explicitly assigned to Pablo but does not mention `@Pablo` in its text, **When** a member evaluates a **Mentions: Pablo** filter or Saved View, **Then** that note or checklist item is NOT included.
3. **Given** a note or checklist item is both assigned to Pablo and mentions `@Eleni`, **When** a member filters by **Assigned: Pablo** AND **Mentions: Eleni**, **Then** that item matches.

---

### User Story 3 - Consistent Non-Tappable Inline Styling for Member Mentions (Priority: P2)

As a household member editing or reading a note, I want member mentions (both autocomplete-inserted and plain-text member `@handles`) to display with consistent inline styling and remain non-tappable, so they are easy to spot in prose without accidentally triggering navigation or link behavior when tapped.

**Why this priority**: Autocomplete-inserted member mentions already render styled in the editor; ensuring plain-text member handles match visually and that member mentions are never tappable links in either edit or read views eliminates visual and behavioral inconsistency.

**Independent Test**: Open a note containing both an autocomplete-inserted `@Pablo` mention and a plain-text `hello, @Pablo` mention, plus a linked workspace page `@Questions Import`. In both edit mode and read mode, confirm both `@Pablo` mentions appear with consistent non-tappable member-mention styling and tapping them does not navigate away or open a filter, while the page link remains a tappable navigation link.

**Acceptance Scenarios**:

1. **Given** a note contains a member mention (structured or plain-text `@handle` matching a household member), **When** viewed in edit mode or read mode, **Then** the mention is rendered with consistent member-mention inline styling (not as an underlined tappable link).
2. **Given** a member taps on a styled member mention in read mode or edit mode, **When** the tap occurs, **Then** no navigation, link-opening, or filter-opening action is triggered (tapping in edit mode simply places the cursor normally).
3. **Given** a note contains a linked workspace page inserted via `@` autocomplete, **When** viewed alongside a member mention, **Then** the page link remains a normal navigable link and is not treated as a member mention.

---

### User Story 4 - Saved Views, Todo Inheritance, and CLI Search Parity (Priority: P2)

As a household member or automated agent, I want **Mentions** filtering to work consistently across personal and group-shared Saved Views, Advanced `All`/`Any` rules, Todos/Calendar/Notes views, and Spiti CLI Search, so saved views and automation always agree on matching items.

**Why this priority**: Saved Views and CLI Search share one query model. Full parity ensures a shared "Mentions Me" view works for every household member on every device and can be queried identically by household agents.

**Independent Test**: Save a group-shared view filtering **Mentions: Me** with sidebar count and unread indicator enabled. Verify two different household members each see only items mentioning themselves, with live count and unread updates when a collaborator adds `@<member>` to a note. Run the equivalent `mentions` query via Spiti CLI Search with explicit member selection and confirm identical matching paths and todo items.

**Acceptance Scenarios**:

1. **Given** a household-shared Saved View filters by **Mentions: Me**, **When** two different household members open that view, **Then** `Me` dynamically resolves to each viewing member's identity in the active household group.
2. **Given** a note contains a page-level member mention `@Pablo` in body prose and two open checklist items (one mentioning `@Eleni` and one with no mention), **When** a Todos view filters by **Mentions: Pablo**, **Then** checklist items inherit page-level mentions just as they inherit page-level `#tags`, while item-level mentions (`@Eleni`) apply only to the checklist item where they appear.
3. **Given** a power user opens Advanced Rules (`All`/`Any`), **When** they add a **Mentions** condition inside a nested group (for example, `Assigned: Me OR Mentions: Me`), **Then** the view evaluates accurately across Notes, Todos, and Calendar presentations.
4. **Given** an agent runs a Spiti CLI Search query containing a `mentions` rule (including `Me` with an explicit or default member), **When** the query executes against the selected household group, **Then** it returns the exact same matching notes and items as the in-app Saved View evaluator without modifying any note files.

---

### Edge Cases

- **Emails, URLs, and code**: Email addresses (`pablo@example.com`), URLs containing `@` (`https://example.com/@pablo`), inline code spans (`` `@Pablo` ``), and fenced code blocks MUST NOT be recognized as member mentions or styled as mentions.
- **Adjacent punctuation**: Mentions next to standard punctuation (`hello, @Pablo`, `(@Pablo)`, `@Pablo:`, `@Pablo?`, `@Pablo.`) MUST be recognized cleanly without absorbing trailing punctuation into the handle.
- **Case insensitivity**: Plain-text mentions such as `@pablo`, `@Pablo`, and `@PABLO` MUST resolve to the same household member.
- **Non-member `@tokens` and page links**: Plain `@tokens` that do not match any member of the active household group (such as `@unknown` or `@contractor`), as well as Markdown links to workspace pages or contacts, MUST NOT be indexed as member mentions and MUST NOT appear in the member Mentions filter.
- **Member rename**: Structured member mentions tied to a member's stable identity continue matching that member after a display-name rename. Plain-text `@handle` mentions match against the active group's current member handles/names without automatically rewriting existing Markdown files.
- **Switching household groups**: Switching to a different household group re-evaluates member mentions and dynamic `Me` strictly against the active group's roster, preventing cross-group leakage.
- **Read-only / locked notes and offline mode**: Mention indexing, styling, and filtering work fully offline and preserve read-only/locked note protections when opening matched notes from a view.
- **Pre-existing Saved Views using `Assigned`**: Existing views filtering by `Assigned` remain valid after decoupling, and immediately reflect explicit assignment only rather than body mentions.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: The system MUST track household member mentions appearing in workspace Markdown notes across both structured member mentions (inserted by the existing `@` autocomplete picker) and plain-text `@handle` mentions matching a member of the active household group.
- **FR-002**: Mention recognition MUST exclude email addresses, URLs, inline code spans, and fenced code blocks, and MUST ignore adjacent surrounding punctuation (such as commas, periods, colons, parentheses, and question/exclamation marks).
- **FR-003**: Mention recognition MUST be scoped exclusively to household member handles in the active group; non-member `@tokens` and linked workspace pages or contacts MUST NOT be tracked as member mentions.
- **FR-004**: Plain-text member handle matching MUST be case-insensitive and MUST preserve human-readable Markdown files as the source of truth without silently rewriting plain-text `@handle` content into opaque link syntax.
- **FR-005**: **Mentions** and **Assigned** MUST be tracked and evaluated as strictly separate concepts:
  - Body or checklist-item `@mentions` MUST match the **Mentions** filter only and MUST NOT satisfy the **Assigned** filter.
  - Explicit assignment (`Assigned to`) MUST satisfy the **Assigned** filter only and MUST NOT satisfy the **Mentions** filter.
- **FR-006**: Search and Saved Views MUST expose a **Mentions** filter facet supporting:
  - Dynamic `Me` (resolving to the current viewing member in the active household group)
  - Any individual household member in the active group
  - Operators: include any (`in` / `is`), exclude any (`not in` / `is not`), has any mention (`exists`), and has no mentions (`is empty`)
  - Composition inside Tier 2 structured filters and Tier 3 recursive `All`/`Any` Advanced Rules (including combining `Assigned` and `Mentions` in the same query, such as `Assigned: Me OR Mentions: Me`).
- **FR-007**: Casual Search (Tier 1) MUST support typing `@<member>` to find notes mentioning that member without exposing advanced query syntax or cluttering the default Search screen.
- **FR-008**: In Todos views, mention filtering MUST evaluate at the checklist-item level while inheriting page-level (non-checklist) member mentions from the containing note, matching the inheritance model already used for `#tags`.
- **FR-009**: Member mentions (both structured and plain-text member `@handles`) MUST render with consistent inline mention styling in both edit mode and read mode and MUST NOT be tappable (no link navigation or tap-to-filter action). Existing `@` member autocomplete behavior MUST be preserved.
- **FR-010**: Saved Views using **Mentions** filters MUST support personal and household-shared scopes, live sidebar matching-item counters, unread indicators, and full offline evaluation.
- **FR-011**: Spiti CLI Search MUST support the exact same `mentions` filter field and semantics (including `Me` resolution and group isolation) so CLI queries and in-app Saved Views return identical results.
- **FR-012**: Mention recognition, inline styling, and filter evaluation MUST share one consistent definition of what constitutes a valid member mention so the editor, reader, Search, Saved Views, and CLI never disagree on whether a token is a mention.

### Key Entities *(include if feature involves data)*

- **Member Mention**: A reference to a household member within a note's body or checklist item, originating from either a structured member mention (carrying a stable member identifier and display label) or a plain-text `@handle` matching a member of the active household group.
- **Mentions Filter Rule**: A filter predicate targeting the `mentions` field of a note or todo item, specifying an operator (`is`, `is not`, `in`, `not in`, `exists`, `is empty`) and one or more target member values (including dynamic `Me`).

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: 100% of valid structured and plain-text household member mentions (including punctuation-adjacent forms like `hello, @Pablo`) are recognized and matched by **Mentions** filters, with 0 false positives from emails, URLs, inline code, fenced code blocks, or non-member `@tokens`.
- **SC-002**: 100% separation between **Mentions** and **Assigned**: zero notes or todos with only a `@mention` appear under an **Assigned** filter, and zero notes or todos with only an assignment appear under a **Mentions** filter.
- **SC-003**: A household member can filter by **Mentions: Me** (or any member) and save it as a personal or group-shared Saved View in under 20 seconds, with live sidebar counts and unread indicators updating automatically after collaborator edits.
- **SC-004**: 100% result parity between in-app Saved Views and Spiti CLI Search for identical `mentions` queries (including `Me` resolution, `All`/`Any` combinations with `Assigned`, and Todos inheritance).
- **SC-005**: In both edit mode and read mode, structured and plain-text member mentions render with consistent styled inline appearance and trigger zero navigation or filter actions when tapped, across Light and Dark appearances and Accessibility Dynamic Type sizes.

## Assumptions

- Household members are identified by the active household group's member roster (display name / handle and stable member identifier); no new user-account or external handle directory is needed.
- Matching plain-text `@handle` mentions against member display names uses case-insensitive matching against the member's name/handle token(s) in the active group; if a member has a multi-word display name, single-token matching (e.g., first name or spaceless handle) or exact unambiguous handle matching will be finalized cleanly during planning without breaking plain-text Markdown readability.
- Because `Mentions` and `Assigned` are intentionally decoupled, any existing user who previously relied on mentioning `@member` in a todo line to have it show up under `Assigned` will now use a `Mentions` filter (or an `Assigned: Me OR Mentions: Me` Saved View) instead, while explicit assignment continues to drive `Assigned`.
- Existing `#hashtag` behavior, page-link `@` autocomplete, and locked/read-only note rules remain unchanged.
