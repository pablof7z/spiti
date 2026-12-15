# Decision: File Mentions Tracking and Filtering

- **Slug**: mentions-filter
- **Decided**: 2026-12-14
- **Verdict**: go
- **Artifacts reviewed**: intake.md, research.md, problem.md, concept.md

## Scorecard

| Criterion | Rating | Justification |
|-----------|--------|---------------|
| Problem validity | strong | Direct owner request; codebase confirms plain `@user1` is ignored and structured mentions are conflated with `Assigned`. |
| Evidence strength | adequate | High-confidence codebase evidence of the exact indexing/filter gap and `#hashtag` precedent; scope boundary for page links needs owner confirmation. |
| Value vs. inaction | strong | Enables reliable Saved Views and CLI queries for any `@mention` written in Spiti+ or external Markdown tools, cleanly separating mentions from assignment. |
| Feasibility / appetite | strong | Option A fits a small (days) appetite by mirroring the proven `WorkspaceHashtags` single-parser and `FilterField` architecture. |
| Strategic fit | strong | Directly supports Constitution Principle III (human-readable Markdown as source of truth) and unified Saved Views + CLI Search parity. |
| Risk posture | adequate | Parsing false positives (emails, code, URLs) and `Mentions` vs `Assigned` UX clarity are well-understood and mitigable via a single canonical parser and clean Tier 2 labeling. |

## Verdict & Rationale

**Go** — proceed to `$speckit-specify` with **Option A (Unified `@mention` Indexing & Dedicated `Mentions` Filter)** once Pablo confirms whether linked workspace pages/contacts should stay out of v1. Every scorecard criterion is `adequate` or `strong`, the gap in current indexing and filtering is verified directly in source, and the small-appetite approach fits cleanly alongside `#hashtags` without bloating casual Search.

## If go — Handoff to `$speckit-specify`

- **Problem**: Plain-text member `@mentions` (e.g. `hello, @user1`) are ignored by workspace indexing and filtering, while structured `[@Name](household-member:<uuid>)` mentions are currently conflated with `Assigned`, preventing users and agents from filtering notes or Saved Views by mentions independently of assignment.
- **Chosen approach**: Option A (confirmed by Pablo, 2026-12-14) — Member-handle `@mention` tracking & dedicated `Mentions` filter.
- **Locked decisions**:
  1. **Scope — member handles only**: Track household member handles (both structured `[@Name](household-member:<uuid>)` inserted by existing `@` autocomplete and plain-text `@handle` matching a member handle, excluding emails/code/URLs). Linked pages and contacts are out of scope.
  2. **Mentions ≠ Assignment**: Mentions and `Assigned` are distinct concepts. Decouple them so body/item `@mentions` satisfy `Mentions` only (and do not feed into `Assigned`), while `Assigned` remains driven by explicit assignment (`Assigned to`).
  3. **Styling — styled, not tappable**: Keep member mentions styled inline (matching the existing pill styling and `@` autocomplete), non-tappable (no tap-to-filter or link navigation on member mentions).
- **In scope / out of scope**:
  - *In scope*: Canonical member-mention parser + workspace index, dedicated `Mentions` filter field across iOS/Mac Search, Saved Views (Tier 2/3), and Spiti CLI Search (include/exclude/exists/empty, dynamic `Me`), decoupling mentions from `Assigned`, Tier 1 quick `@mention` lookup, page-to-todo mention inheritance matching `#tags`, and consistent non-tappable inline styling.
  - *Out of scope*: Linked workspace page/contact mentions (Option B), arbitrary non-member `@handles`, push/unread mention notifications, tap-to-filter mention links, and auto-rewriting plain `@handle` text into UUID links.
- **Success metrics**: 100% of structured and plain-text member `@mentions` indexed with 0 false positives on emails/code/URLs; `Mentions` and `Assigned` evaluate independently; full filter parity across Search, Saved Views, and CLI Search; uncluttered Tier 1 Search UX.
- **Carried-forward open questions**: None blocking specification.
