# Data Model: Member Mentions Tracking and Filtering

**Feature**: `044-member-mentions-filter`
**Date**: 2026-12-15

## Entities

### 1. `WorkspaceMentionSpan` (Canonical Mention Match)
Produced by `WorkspaceMentions.spans(in:roster:)` for a Markdown body or checklist line.

| Field | Type | Description |
|-------|------|-------------|
| `range` | `NSRange` | UTF-16 range in the source text (covers full `[@Label](household-member:...)` for structured mentions, or `@handle` without trailing punctuation for plain-text mentions). |
| `memberID` | `UUID` | Stable household member identifier. |
| `displayName` | `String` | Display label (`Label` from structured mention, or matched `HouseholdMember.name` / matched text for plain-text handle). |
| `isStructured` | `Bool` | `true` for `[@Label](household-member:<uuid>)`; `false` for plain-text `@handle`. |

**Validation & Exclusion Rules**:
- Excluded inside inline code spans, fenced code blocks, Markdown link destinations, and bare `http(s)://` URLs.
- Plain-text `@handle` must be preceded by start-of-string or a non-word delimiter (excludes emails like `pablo@example.com`).
- Trailing punctuation (`,`, `.`, `:`, `;`, `?`, `!`, `)`, `]`, `}`) is trimmed from plain-text `@handle` ranges.
- Plain-text `@handle` matches case-insensitively against active, non-hidden members in `HouseholdRoster.choices`:
  1. Exact case-insensitive match on `member.name` (trimmed).
  2. Normalized handle match (lowercased, whitespace collapsed to `-` or removed).
  3. Unambiguous first-word match when exactly one active non-hidden member has that first word.
- If a plain-text `@token` matches zero members or is ambiguous across multiple members, it is ignored (not emitted).

---

### 2. `WorkspacePageFilterMetadata` (Updated Separation)
Extracted once per page during `WorkspaceIndex` construction.

| Field | Type | Change |
|-------|------|--------|
| `assignedToMemberID` | `UUID?` | Unchanged — populated **only** from `document.assignedTo` frontmatter. |
| `assignedToFallbackName` | `String?` | Unchanged — fallback display name from `document.assignedTo`. |
| `nonChecklistMentionedMemberIDs` | `Set<UUID>` | **New** — member IDs mentioned in non-checklist, non-code blocks (inherited by checklist items in `Todos` views, mirroring `nonChecklistTagSet`). |
| `allMentionedMemberIDs` | `Set<UUID>` | **Updated** — all member IDs mentioned anywhere in non-code blocks of the page (replaces `bodyMentionedMemberIDs`, now including both structured and plain-text member handles). |
| `mentionedFallbackNames` | `[UUID: String]` | Display fallback names for mentioned member IDs. |

**Invariant**: `assignedToMemberID` and `allMentionedMemberIDs` are **never** merged into a combined set.

---

### 3. `WorkspaceEntrySummary`, `WorkspaceTodoItem`, `WorkspaceCalendarItem` (Updated Fields)

| Model | Old Field | New / Updated Fields |
|-------|-----------|----------------------|
| `WorkspaceEntrySummary` | `effectiveMemberIDs: Set<UUID>` (mixed) | `assignedMemberIDs: Set<UUID>` (from `assignedToMemberID` only), `mentionedMemberIDs: Set<UUID>` (from `allMentionedMemberIDs` only) |
| `WorkspaceTodoItem` | `effectiveMemberIDs: Set<UUID>` (mixed) | `assignedMemberIDs: Set<UUID>` (from page/linked-child `assignedToMemberID` only), `mentionedMemberIDs: [UUID]` (item-level), `effectiveMentionedMemberIDs: Set<UUID>` (`nonChecklistMentionedMemberIDs ∪ item mentionedMemberIDs`) |
| `WorkspaceCalendarItem` | `effectiveMemberIDs: Set<UUID>` (mixed) | `assignedMemberIDs: Set<UUID>` (explicit assignment only), `mentionedMemberIDs: Set<UUID>` (page mentions only) |

---

### 4. `FilterField` & `SavedViewEvaluator.EvalTarget`

- **`FilterField`**:
  - Adds `case mentions` (`rawValue = "mentions"`, display title `"Mentions"`, included in `FilterField.standardFields`).
  - Default operator: `.inList`.
  - Supported operators: `.inList`, `.notInList`, `.equals`, `.notEquals`, `.exists`, `.isEmpty`.
  - Value tokens: `"current_user"` / `"me"` (dynamic to `context.currentMemberID`), or canonical member UUID string (`member.id.uuidString`).
- **`SavedViewEvaluator.EvalTarget`**:
  - Replaces `memberIDs: Set<UUID>` with:
    - `assignedMemberIDs: Set<UUID>` — evaluated by `evaluateAssignedRule`.
    - `mentionedMemberIDs: Set<UUID>` — evaluated by `evaluateMentionsRule`.

---

### 5. `WorkspaceIndex.PageCache` Invalidation
Because plain-text `@handle` resolution depends on the active group's `HouseholdRoster`:
- `WorkspaceIndex.PageCache` stores a lightweight roster handle signature (`[(UUID, String, Bool, Bool)]` — id, name, active, hidden).
- When the roster signature changes (member added, renamed, hidden, or group switched), `PageCache` invalidates cached pages and rebuilds cleanly so plain-text `@mentions` immediately reflect the active roster.

---

### 6. `MarkdownReadInline` (Read-Mode AST)
- Adds `case mention(displayText: String, traits: MarkdownInlineTraits)`.
- Rendered with non-tappable inline pill/tint styling (no URL link attribute, no underline).
