# Idea Intake: File Mentions Tracking and Filtering

- **Slug**: mentions-filter
- **Created**: 2026-12-14
- **Source**: pasted text
- **Type**: new-capability

## Idea (as captured)

> we should track in some way "mentions" such that any type of mention in a file can be used as a filter, like "hello, @user1"

## Restated

Track mentions appearing in workspace Markdown files — including plain-text `@handle` mentions such as `@user1` as well as other mention forms — so that any mention in a file can be used as a filter in search and views.

## Origin & Context

- **Raised by**: Pablo (project owner), 2026-12-14
- **Trigger**: [NEEDS CLARIFICATION: specific workflow or pain point prompting this — e.g. filtering notes mentioning household members, contacts, external people, agents, or pages written outside the iOS `@` picker]

## First-Glance Unknowns

- [NEEDS CLARIFICATION: What counts as "any type of mention" — plain `@handle` tokens, structured household-member links `[@Name](household-member:<uuid>)`, linked contact/page `@` mentions, frontmatter person fields (`Assigned to`, `Created by`), or all of the above?]
- [NEEDS CLARIFICATION: Should a `Mentions` filter be distinct from the existing `Assigned` filter, or should mentions continue to feed into `Assigned` as well?]
- [NEEDS CLARIFICATION: At what granularity should mention filtering apply — whole note/file only, or also per-todo-item (like tags and member mentions in `Todos` views)?]
- [NEEDS CLARIFICATION: Should mentions also appear as quick-filter chips or autocomplete suggestions in Search (similar to `#tags`) and in the Spiti CLI search schema?]
- [NEEDS CLARIFICATION: How should plain `@user1` tokens reconcile with household roster display names or renamed members (e.g., case-insensitive string match vs. resolving to a member/contact identity)?]
