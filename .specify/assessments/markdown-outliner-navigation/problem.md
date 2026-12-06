# Problem Definition: Markdown Outliner & Workflowy-Style Child Expansion

- **Slug**: markdown-outliner-navigation
- **Created**: 2026-12-06
- **Inputs used**: intake.md | research.md

## Problem Statement

Household Notes users trying to organize nested plans and household lists on iPhone and Mac currently face a rigid native-list/swipe editing surface that feels foreign to Markdown writing and forces tedious back-and-forth drill-in whenever viewing or extending multi-level hierarchies. At the same time, unlinked files in a folder appear only in a separate app-only appendix rather than as part of the folder's Markdown `README.md`, splitting navigation between real Markdown content and synthetic app chrome.

## Affected Users & Stakeholders

- **Users**:
  - **Pablo (primary author across iPhone, Mac, and Obsidian)** — wants fast, fluid Markdown list authoring, drag-and-drop list reordering, and deep hierarchical views without constantly pushing into and backing out of child notes.
  - **Household collaborators (e.g., Marina on iPhone)** — rely on effortless list/checklist editing, offline safety, and readable Markdown files that stay clean and predictable across peer sync.
- **Stakeholders**:
  - **Project owner (Pablo)** — sets product direction and owns Constitution Principle III (plain, human-readable Markdown files as source of truth across external editors).

## Goals

- Replace the native list-cell and swipe-action presentation with a natural Markdown document feel across iPhone, iPad, and Mac.
- Make it effortless to create, reorder (via drag-and-drop), view, and edit multi-level hierarchies across linked child Markdown files without repeated push/back navigation.
- Preserve chosen deep-view expansion states across reopenings (and, if desired, across devices) so important hierarchies stay visible where they matter.
- Unify folder discovery into `README.md` itself so every file in a directory is represented as ordinary Markdown rather than an app-only appendix.
- Keep every underlying `.md` file clean, valid, and cleanly interoperable with external editors (such as Obsidian) and peer-to-peer Loro sync.

## Non-Goals

- Changing the peer-to-peer Iroh/Loro sync transport, device invites, household roster, or `.household.json` structure (owned by Specs 007 and 008).
- Replacing Markdown files with a proprietary outliner database or non-standard link format.
- Building full WYSIWYG rich-text publishing features (tables, embeds, attachments, or arbitrary non-list block types beyond existing Markdown support).
- Solving arbitrary graph transclusion cycles beyond safe non-infinite display.

## Success Metrics

- **Zero native-list/swipe friction (qualitative, owner verification)**: Opening and editing a note with mixed prose, bullets, and checklists on iPhone and Mac feels like editing normal Markdown, with zero swipe-to-drill list chrome.
- **Reduced navigation hops for multi-level work**: Creating or updating a 3-level nested note tree (`parent → child → grandchild`) requires zero screen transitions when expanded inline (baseline: 2+ swipe-and-push navigations and 2 back transitions today).
- **Persistent deep view**: Reopening a note with expanded child branches restores the exact same expanded tree view without manual re-expanding (baseline: 0% — inline expansion does not exist today).
- **List organization ergonomics**: Reordering list items via drag-and-drop and promoting a list item into a linked note both succeed reliably on touch (iPhone) and pointer (Mac) without corrupting Markdown or losing edits.
- **Single Markdown folder index**: Dropping an unlinked `.md` file into a directory results in it appearing as a normal bullet link in that directory's `README.md` with zero separate "Also in this folder" section and zero duplicate bullets after multi-device sync.
- **External editor & sync integrity**: All created/edited `.md` files remain clean, valid CommonMark in Obsidian and converge cleanly across offline multi-device Loro sync.

## Cost of Inaction

Household Notes remains stuck on a list/swipe UI that the primary user already finds frustrating on both iPhone and Mac, discouraging everyday capture of multi-level household projects and pushing real work back to external tools instead of using the app.

## Open Questions

- [NEEDS CLARIFICATION: Should every nested bullet automatically create a separate `.md` file when indented, or should bullets stay plain Markdown until explicitly linked/promoted, with inline child editing applying to linked notes?]
- [NEEDS CLARIFICATION: Should expanded-branch state be saved inside the shared `.md` frontmatter (syncing across devices and household members) or kept per-device?]
- [NEEDS CLARIFICATION: When auto-adding unlinked files into `README.md`, what rule prevents duplicate bullets across syncing devices and prevents re-adding links a user intentionally deleted from `README.md`?]
- [NEEDS CLARIFICATION: Without swipe actions, what primary gesture/control should promote an item to a linked note and zoom into it?]
- [NEEDS CLARIFICATION: Should drag-and-drop move an entire nested subtree together, and should it allow moving items across child-file boundaries or keep reordering within a single file initially?]
