# Concept: File Mentions Tracking and Filtering

- **Slug**: mentions-filter
- **Created**: 2026-12-14
- **Recommended option**: Option A — Unified `@mention` Indexing & Dedicated `Mentions` Filter

## Options

### Option A — Unified `@mention` Indexing & Dedicated `Mentions` Filter

- **Sketch**: Treat `@mentions` in Markdown as a first-class indexed facet alongside `#hashtags`. A single canonical mention extractor parses both existing structured member mentions (`[@Name](household-member:<uuid>)`) and plain-text `@handle` tokens (like `hello, @user1`, excluding emails, code spans/blocks, and URLs), normalizing them into a workspace mention index. Search, Saved Views (Tier 2/3), and Spiti CLI Search gain a `Mentions` filter field supporting include/exclude/exists/empty, multi-select OR, and dynamic `Me` resolution (matching the current member's ID or handle), while keeping `Assigned` intact for task ownership. Typing `@user1` in Search Tier 1 works cleanly as a quick mention lookup (just like `#tag`).
- **Appetite**: small (days)
- **Trade-offs**:
  - *Wins*: Directly solves `"hello, @user1"` and unifies plain-text and structured member mentions under one simple, predictable model that mirrors the proven `#hashtag` pattern. Keeps `Assigned` separate from `Mentions`, works cleanly for external Markdown editors and CLI/agents, and avoids bloating the filter UI or index with link-graph complexity.
  - *Sacrifices*: Does not treat regular Markdown page links (`[Title](path.md)`) inserted via `@` autocomplete as filterable "mentions" (those remain links, not `@mentions`). Does not automatically resolve arbitrary `@handles` to Contact notes unless they match a household member.
- **Rabbit holes**:
  - Edge cases in `@` tokenization (punctuation boundaries, Unicode handles, hyphen/dot/underscore rules, email addresses, URLs containing `@`).
  - Ambiguity between `Mentions` and `Assigned` if plain `@pablo` is expected by some users to also assign a todo.
  - Scope creep into inline editor styling/chips for plain `@handle` tokens before filtering itself is validated.

### Option B — Typed All-Entity Mentions (Handles + Members + Linked Pages/Contacts)

- **Sketch**: Build a unified typed mention index covering every kind of reference a file can make: plain `@handle` tokens, structured household-member mentions, *and* workspace page/contact links (including those inserted via the `@` autocomplete popover). The `Mentions` filter lets users pick from people (members, contacts, raw `@handles`) or pages, effectively turning `Mentions` into both a people-mention filter and a backlink filter across the workspace.
- **Appetite**: medium (weeks)
- **Trade-offs**:
  - *Wins*: Truly covers "any type of mention" including `@`-inserted page and contact links, unlocking workflows like "all notes mentioning Contact X" or "all notes referencing Project Y" from one filter.
  - *Sacrifices*: Significantly larger UX and schema surface (mixed entity picker for members + contacts + pages + raw handles, path-rename invalidation for linked-page mentions, harder to keep Tier 2 Filter simple for non-technical household members, and higher parity cost across iOS, Mac, CLI, and Android).
- **Rabbit holes**:
  - Keeping page-link mentions in sync when notes are renamed or moved across folders.
  - Designing a non-intimidating picker UI that mixes freeform `@handles`, household members, contacts, and arbitrary workspace pages without feeling like a power-user graph database.
  - Deciding whether *every* Markdown link `[foo](bar.md)` counts as a mention or only links inserted via `@`.

## Recommendation

**Option A — Unified `@mention` Indexing & Dedicated `Mentions` Filter.**

It directly delivers the stated outcome ("track mentions so any `@mention` in a file like `hello, @user1` can be used as a filter") within a small appetite, reuses the exact single-parser + workspace-index + Saved View / CLI filter architecture already proven by `#hashtags`, and preserves Search simplicity for casual household members. If backlink-style filtering for linked pages/contacts is actually needed later, Option A's `Mentions` filter can be extended cleanly without reworking plain `@handle` tracking.

## Out of Scope (for the recommended option)

- Tracking arbitrary Markdown links (`[Title](path.md)`) as mentions / building a general backlink graph.
- Push notifications or unread-mention alerts when someone writes `@user1`.
- Changing `Assigned to` frontmatter semantics or auto-rewriting plain `@handle` text into `household-member:` UUID links.
- Inline tap-to-filter pill styling for plain `@handle` tokens in the editor/reader (can be a small follow-up once indexing and filtering are proven).

## Assumptions to Validate

- Pablo's phrase "any type of mention" primarily means any `@`-style mention (whether structured `[@Name](household-member:...)` or plain `@user1` / non-member handle), rather than requiring general page backlinks in v1.
- Keeping `Mentions` as a separate filter field from `Assigned` (rather than merging them) matches the intended mental model.
- Todo-item views should inherit page-level mentions alongside item-level mentions, matching how `#tags` currently behave in `SavedViewEvaluator`.
