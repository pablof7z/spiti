# Problem Definition: Archive Items (Recursive Soft-Hide)

- **Slug**: archive-items
- **Created**: 2026-12-15
- **Inputs used**: intake.md | research.md

## Problem Statement

Household members using Spiti+ have no non-destructive way to retire finished or inactive items and their nested sub-items from everyday workspace views. Today, keeping historical records means either leaving stale projects, notes, tasks, and dates cluttering listings, search, and filters, or manually moving/removing items in ways that lose history or break links.

## Affected Users & Stakeholders

- **Users**: Pablo and household members using Spiti+ (iOS, Mac, and CLI/agent workflows) — accumulate finished projects, past trips, old checklists, and inactive notes that create noise in active listings, search results, todos, calendar, and filtered views.
- **Stakeholders**: Pablo (product owner) — decides scope, UX conventions, and acceptable trade-offs across iOS/Mac and CLI/Markdown portability.

## Goals

- Let a user retire an item—and everything nested under it—without deleting its content or breaking its location/links.
- Keep retired items out of everyday listings, search, and filtered views by default so active workspace views stay focused.
- Let a user intentionally find, inspect, and restore retired items whenever they explicitly choose to include archived items.
- Make retiring an item as fast and natural as removing it in the places where users manage lists of items.
- Keep the archived state portable, human-readable, and reversible in the underlying plain-Markdown workspace.

## Non-Goals

- Permanent deletion, trash/bin retention timers, or automatic purging of archived content.
- Per-user or per-device private muting/hiding (archiving is a shared workspace state, not a personal hide list).
- Moving or renaming files on disk into a separate archive folder hierarchy.
- Archiving the entire workspace root itself.

## Success Metrics

- **Noise reduction (qualitative / verifiable)**: Archiving a parent item immediately removes the parent and all nested descendants from default listings, search, todos, calendar, contacts, and saved views without editing every child item individually (baseline: 0 — requires manual deletion, link removal, or moving files).
- **Reversibility & zero data loss**: Unarchiving restores the parent and all descendants to their original places with zero broken links or edited child files (baseline: manual folder moves break relative links; removing bullets orphans files).
- **Explicit recoverability**: Users can locate and inspect archived items on demand via an explicit include-archived filter (baseline: N/A).
- **Action speed**: Retiring an item from a list row takes a single swipe-and-tap gesture comparable to `Remove` (baseline: no archive action exists; only `Remove`).

## Cost of Inaction

Finished projects and old notes continue to pile up in active listings, search results, Quick Open, Todos, and Calendar. Users either keep using fragile workarounds (manual `archived/` folders that break links, or removing index links while leaving orphan notes in search/todos) or delete records they would prefer to keep for future reference.

## Open Questions

- [NEEDS CLARIFICATION: When a parent note contains a hand-written list of links (such as `Projects`), should links pointing to archived items be hidden in read view while remaining in the Markdown source, or handled differently?]
- [NEEDS CLARIFICATION: Should users be able to unarchive or browse archived items directly from the sidebar/list views, or primarily through Search and Saved Views with an explicit "Include archived" filter?]
- [NEEDS CLARIFICATION: Should `spiti list` in the CLI also omit archived items by default (with an opt-in flag), or remain a raw file-path listing while `spiti search` and app UI apply archive filtering?]
- [NEEDS CLARIFICATION: If a child item inside an archived subtree explicitly marks itself unarchived, should the ancestor's archive state still win or should the child override it?]
