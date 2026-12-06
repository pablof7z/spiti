# Decision: Markdown Outliner & Workflowy-Style Child Expansion

- **Slug**: markdown-outliner-navigation
- **Decided**: 2026-12-06
- **Verdict**: go
- **Artifacts reviewed**: intake.md | research.md | problem.md | concept.md

## Scorecard

| Criterion | Rating | Justification |
|-----------|--------|---------------|
| Problem validity | strong | Owner directly hit daily friction with native list rows and swipe-to-drill navigation across iPhone and Mac (`intake.md`, `problem.md`). |
| Evidence strength | strong | Grounded in direct owner testing, current editor/store/frontmatter code, Specs 005–007, and explicit owner decisions (`research.md`, `concept.md`). |
| Value vs. inaction | strong | Keeping the current list/swipe editor leaves the core writing surface fighting Markdown workflows (`problem.md`). |
| Feasibility / appetite | strong | Option A with per-device expansion state eliminates shared-frontmatter array risk and fits cleanly within a medium appetite (`concept.md`). |
| Strategic fit | strong | Aligns with Constitution Principle III (clean Markdown files as source of truth, including `README.md` as folder index, with zero app-only frontmatter clutter). |
| Risk posture | strong | All three blocking product rules are resolved: explicit promote (no file explosion), per-device expansion (no cross-user churn or Obsidian frontmatter noise), and deterministic `README.md` deduplication. |

## Verdict & Rationale

**Verdict: `go`.** All scorecard criteria are `strong`. Pablo confirmed Option A (seamless borderless Markdown outliner with explicit linked-note promotion and recursive Workflowy-style inline child expansion), per-device local persistence for expanded branches, and automatic `README.md` bullet linking (replacing *Also in this folder*) with multi-peer deduplication.

## If go — Handoff to `$speckit-specify`

- **Problem**: Replace the native list-cell and swipe-action block editor with a seamless Markdown outliner that supports drag-and-drop list reordering, explicit linked-note creation, recursive Workflowy-style inline expansion/editing across linked child `.md` files (with per-device expansion state), and automatic `README.md` bullet linking in place of *Also in this folder*.
- **Chosen approach**: Option A — Seamless Markdown Outliner with Explicit Linked-File Expansion (per-device expansion state, `README.md` auto-linking with deduplication).
- **In scope / out of scope**:
  - *In scope*: Borderless Markdown list and prose rendering (retiring native list cells, separators, and swipe actions), non-swipe linked-note promotion and zoom navigation, recursive inline expand/collapse and live inline editing of linked child `.md` files (with cycle guard and per-device local persistence), drag-and-drop reordering of list items/subtrees within a file (touch + Mac pointer), and auto-appending unlinked directory files as Markdown bullet links in `README.md` with CRDT duplicate suppression.
  - *Out of scope*: Automatic file splitting on every plain bullet indent, cross-file drag-and-drop rewriting relative links between separate `.md` files, syncing expansion state across devices/members, auto-renaming/deleting `.md` files when bullets change, and changes to peer sync transport/invites/roster.
- **Success metrics**: Zero native-list/swipe chrome on iPhone and Mac; zero screen transitions to view or edit an expanded 3-level linked tree; per-device expansion survives relaunch; reliable touch + pointer DnD list reordering; unlinked directory files appear as deduplicated `README.md` bullets with zero *Also in this folder* section; clean CommonMark interoperability in Obsidian and offline Loro sync.
- **Carried-forward open questions**: Exact non-swipe interaction for promoting an unlinked bullet to a linked note (keyboard bar + context menu recommended) and cycle-display fallback when `A → B → A`.
