# Problem Definition: File Mentions Tracking and Filtering

- **Slug**: mentions-filter
- **Created**: 2026-12-14
- **Inputs used**: intake.md, research.md

## Problem Statement

Household members and automated agents who write or reference `@mentions` in Markdown notes (such as plain `"hello, @user1"` or structured member/page mentions) cannot filter notes or saved views by those mentions today. Only UUID-linked household member mentions are recognized, and they are silently folded into the `Assigned` filter, leaving plain-text `@handles`, non-member references, and non-assignment mentions invisible to structured filtering.

## Affected Users & Stakeholders

- **Users**:
  - **Household members using Spiti+ (iOS/Mac)** — cannot build Saved Views or filter searches by who or what is mentioned in a note without conflating mentions with task assignment or resorting to noisy substring search.
  - **External Markdown authors & agents (Opensidian, CLI, bots)** — naturally write plain-text `@user1` mentions that Spiti+ ignores during indexing and filter evaluation.
- **Stakeholders**:
  - **Pablo (project owner)** — decides product scope, Search/Filter UX simplicity, and cross-surface parity (iOS, Mac, CLI, Android).

## Goals

- Recognize mentions written naturally in Markdown files (including plain-text `@user1` alongside existing structured mentions) without requiring opaque link syntax.
- Let users and agents filter notes (and saved views) by any tracked mention with the same predictability as tags (include, exclude, exists/empty, composable in `All`/`Any` rules).
- Keep the Search experience simple for casual household members while preserving plain, human-readable Markdown files as the source of truth.

## Non-Goals

- Push notifications, inbox alerts, or unread-mention badges triggered by `@mentions`.
- Replacing or breaking the existing `Assigned to` ownership workflow for household members.
- Automatic migration or rewriting of existing Markdown notes to convert plain `@handle` text into UUID links.
- Building a full knowledge-graph visualization or external identity/SSO directory.

## Success Metrics

- **Mention capture accuracy**: Plain-text mentions (`hello, @user1`, `(@user1)`) and structured household-member mentions are indexed and filterable, with zero false positives from email addresses (`a@b.com`), inline code, fenced code blocks, or URLs (baseline: 0% plain-text `@handle` mentions indexed).
- **Filter parity**: A user can filter by a mention in Search, save it as a Saved View (personal or group-shared), and run the equivalent query via Spiti CLI search with identical results (baseline: no `Mentions` filter exists).
- **Casual UX preservation (qualitative)**: Opening Search Tier 1 remains uncluttered for non-technical household members, and `Mentions` vs `Assigned` semantics are clear in Tier 2/3 filters.

## Cost of Inaction

Plain-text `@mentions` written by humans or agents remain second-class text that only works via fragile substring search. Users cannot create reliable Saved Views for "everything mentioning `@user1`" (or excluding a mention), and mentions of household members remain conflated with `Assigned to`, blurring the line between "referenced in a note" and "responsible for a task."

## Open Questions

- [NEEDS CLARIFICATION: Should "any type of mention" cover `@handle` + structured household-member mentions only, or also linked workspace pages/contacts inserted via the `@` picker?]
- [NEEDS CLARIFICATION: Should `Mentions` be completely separate from `Assigned`, or should plain `@name` mentions matching a household member also satisfy `Assigned`?]
- [NEEDS CLARIFICATION: Should plain `@user1` mentions also be styled/tappable inline in the note reader/editor (like `#hashtags`), or is indexing + filtering sufficient for the first pass?]
