# Idea Research: Markdown Outliner & Workflowy-Style Child Expansion

- **Slug**: markdown-outliner-navigation
- **Created**: 2026-12-06
- **Evidence confidence (overall)**: high

## Users & Demand

- **Direct rejection of native list rows & swipe navigation**: On 2026-12-06, Pablo tested the Spec 006 `BlockNoteEditor` on both iPhone (iOS 27.3) and Mac ("Designed for iPad") and concluded that native list views with swipe-to-open actions do not feel or work right for Markdown notes — [source: `.specify/assessments/markdown-outliner-navigation/intake.md` + current conversation] (confidence: high).
- **Strong demand for low-friction deep nesting without constant drill-in/back-out**: Pablo explicitly wants Workflowy-like inline expansion and editing across child `.md` files (with expanded paths persisted in frontmatter), drag-and-drop list reordering, and linked note creation so deep note trees can be built and viewed in one place — [source: `intake.md`] (confidence: high).
- **Preference for `README.md` as the single source of folder membership**: Replacing the separate "Also in this folder" UI appendix with automatic bullets in `README.md` eliminates a synthetic non-Markdown UI section and keeps the folder index visible in external editors like Obsidian — [source: `intake.md`, `specs/007-peer-workspace-sync/spec.md` US3/FR-004] (confidence: high).
- **Secondary household user needs (e.g., Marina)**: Other household members share the same synced Markdown workspace on iPhone and expect simple list editing, checklists, offline reliability, and clean Markdown — [source: `specs/002-collaborative-ios-notes/spec.md`, `specs/007-peer-workspace-sync/spec.md`, ASSUMPTION on Marina's Workflowy preference] (confidence: medium).

## Prior Art

- **Spec 005 live-rendered Markdown editor (still in repo)**: `apps/ios/HouseholdNotes/MarkdownEditorControls.swift` (`MarkdownTextView`, `MarkdownPresentation`, `MarkdownGutter`) and `NoteMarkdown.swift` already implement a native `UITextView` with live Markdown syntax hiding, interactive checkboxes, bullets, bold, `@mentions`, and indent/outdent commands — unused since Spec 006 replaced the editor with `BlockNoteEditor.swift` — [source: `apps/ios/HouseholdNotes/MarkdownEditorControls.swift`, `NoteMarkdown.swift`] (confidence: high).
- **Spec 006 block editor (`UICollectionView` + `UICollectionLayoutListConfiguration`)**: Chosen specifically to get native UIKit swipe actions and self-sizing block cells (`specs/006-markdown-workspace-and-block-editor/research.md`), but proved awkward in practice: row height, swipe affordances, bullet sizing, and tap-vs-edit mode splitting created ongoing visual and ergonomic friction, and building a 3-level tree required repeated swipe → push → type → back loops — [source: `apps/ios/HouseholdNotes/BlockNoteEditor.swift`, `specs/006-markdown-workspace-and-block-editor/research.md`] (confidence: high).
- **Spec 006 Option A companion directory convention**: Today, `README.md` places children as siblings (`child.md`), while leaf note `child.md` places its children in `child/<grandchild>.md` without moving or symlinking `child.md` — [source: `apps/ios/HouseholdNotes/WorkspacePath.swift`, `specs/006-markdown-workspace-and-block-editor/research.md`] (confidence: high). Notably, Pablo's example (`/path1.md` → `* child` → `/child/grandchild.md`) closely aligns with companion directories, though the exact parent-vs-root prefix (`path1/child.md` vs `/child.md`) needs clarity.
- **External outliner + Markdown prior art (Workflowy, Logseq, Obsidian Outliner, Bike/TaskPaper)**:
  - Workflowy and Logseq prove that inline expand/collapse + zoom-in + drag-and-drop subtree reordering is the fastest model for building deep hierarchies without losing context — [source: ASSUMPTION / well-established external product pattern] (confidence: high).
  - Obsidian supports transclusion (`![[child]]`) and Markdown folding, and its Outliner plugin adds list drag-and-drop, though inline editing *through* transcluded child files is famously tricky because edits must route back to the owning file — [source: ASSUMPTION / external product behavior] (confidence: medium).

## Market & Context

- Household Notes already syncs real `.md` files peer-to-peer via Loro over Iroh to Kind2, iPhones, and a Mac folder peer (`~/Sync/household`) opened in Obsidian — [source: `specs/007-peer-workspace-sync/spec.md`, commit `be0139d`] (confidence: high).
- Continuing with the current `BlockNoteEditor` leaves Pablo fighting the primary writing/navigation surface every day; switching back to raw un-enhanced plain text without inline expansion or DnD would lose the hierarchical workflow that motivated Spec 006 — [source: `intake.md`, `specs/006-markdown-workspace-and-block-editor/spec.md`] (confidence: high).

## Data & Constraints

- **Constitution Principle III (Clear App Ownership)**: *"For workflows that use Markdown as their source of truth, the files MUST remain readable and editable by household members"* — [source: `.specify/memory/constitution.md`] (confidence: high). Any multi-file expansion or frontmatter metadata must keep every `.md` file clean and valid in Obsidian and plain text editors.
- **Constitution Principle IV (Reliable and Reversible Changes)**: *"Retries MUST preserve a single logical outcome, and conflicting edits MUST preserve existing work"* — [source: `.specify/memory/constitution.md`] (confidence: high).
- **Current frontmatter parser (`NoteDocument.swift`)**: `NoteDocument` currently only parses single-line scalar string properties; YAML arrays/lists (`expanded: [...]`) are recognized as complete values only when single-line JSON/flow syntax (`[...]`) and are currently marked `value == nil` (`hasUnsupportedProperties = true`), which causes `NotePropertiesView` to show them as unsupported/read-only unless `NoteDocument` is extended — [source: `apps/ios/HouseholdNotes/NoteDocument.swift` lines 134–136, 271–333] (confidence: high).
- **Multi-file persistence & Loro sync (`WorkspaceStore.swift`, `NotesPeer`)**: Each `.md` file is its own Loro document in `LocalNotes` (`notes.saveNote(path:markdown:)` and `notes.saveLinkedNote(parent:parentMarkdown:child:childMarkdown:)`). Editing an expanded subtree inline means a single view can edit multiple underlying Loro documents simultaneously — [source: `apps/ios/HouseholdNotes/WorkspaceStore.swift` lines 169–302] (confidence: high).
- **External folder mode (`NotesFolder`)**: Users can also point Household Notes directly at a local Files/iCloud folder (`folder.write(...)` with conflict detection) where each file is written individually — [source: `apps/ios/HouseholdNotes/WorkspaceStore.swift` lines 179–180, 286–290] (confidence: high).
- **Cross-platform surface**: The app runs on iPhone (iOS 17.5+ target, tested on iOS 26.5/27.3), iPad, and Apple Silicon Mac ("Designed for iPad"), so touch + trackpad/pointer interactions (especially DnD and creating/expanding links) must work cleanly on both touch and pointer — [source: `apps/ios/project.yml`, `apps/ios/DESIGN.md`, observed Mac execution] (confidence: high).

## Evidence Against the Idea

- **File-explosion risk if every indented bullet creates a `.md` file**: If indenting under any bullet automatically splits out a new `.md` file, an ordinary shopping list or quick outline with 15 sub-items would create 15 tiny `.md` files in `~/Sync/household`, cluttering Obsidian, causing filename collisions, and surprising external editors — [source: `WorkspacePath.swift`, `specs/007-peer-workspace-sync/spec.md` FR-004] (confidence: high).
- **Auto-appending unlinked files into `README.md` risks CRDT duplicate links and "zombie" links**:
  - In a multi-peer Loro workspace, if two offline devices open a folder containing a newly synced unlinked file `3.md` and both auto-append `* [3](3.md)` to `README.md`, Loro text CRDT merges both independent insertions as **two duplicate bullets** — [source: `specs/007-peer-workspace-sync/spec.md`, `WorkspaceStore.swift`] (confidence: high).
  - If a user intentionally deletes a bullet linking to `old.md` from `README.md` (without deleting `old.md`), unconditional auto-append will silently re-insert it on next open — [source: logical consequence of `WorkspaceStore.unlinkedEntries` + `intake.md`] (confidence: high).
  - Turning a read (opening a folder) into a write creates `README.md` files on disk/sync even when the user only browsed a folder — [source: `WorkspaceStore.swift`, `specs/006-markdown-workspace-and-block-editor/spec.md` US2 scenario 3] (confidence: high).
- **Frontmatter `expanded` state in shared `.md` files creates cross-user churn**: Persisting UI view state (`expanded: [...]`) in the shared file's YAML frontmatter syncs to every household member (so Person A collapsing a section collapses it for Person B) and adds app-specific metadata to every Markdown file in Obsidian — [source: `specs/007-peer-workspace-sync/spec.md`, `.specify/memory/constitution.md` Principle III] (confidence: high).
- **Tension between "just normal Markdown text" and "inline multi-file editing + DnD subtree reordering"**: A single flat `UITextView` struggles when lines inside the same text buffer belong to different `.md` files (separate Loro CRDTs, separate save-failure banners, cross-file selections, undo/redo, cycle detection when A links to B links to A) and does not natively provide block/subtree drag-and-drop — [source: `MarkdownEditorControls.swift`, `BlockNoteEditor.swift`, `WorkspaceStore.swift`] (confidence: high).

## Gaps & Open Questions

- [NEEDS CLARIFICATION: Should nested bullets split into child `.md` files automatically when indented, or stay plain Markdown until explicitly linked/promoted (with inline editing applying to linked child files)?]
- [NEEDS CLARIFICATION: Should `expanded` state live in each note's shared YAML frontmatter (syncing across devices/people) or in local/per-device state?]
- [NEEDS CLARIFICATION: When auto-appending unlinked files to `README.md`, how should we prevent duplicate bullets across syncing peers and avoid re-adding links a user intentionally removed?]
- [NEEDS CLARIFICATION: How should users create/promote a linked note and zoom into a child note without swipe actions (e.g., inline disclosure/link affordance, keyboard toolbar button, or context menu)?]
- [NEEDS CLARIFICATION: When dragging a list item with nested children (including expanded child-file items), should the entire subtree move together, and should DnD allow moving items across file boundaries or only within the same file?]

## Sources

- Repository codebase (read-only local inspection):
  - `apps/ios/HouseholdNotes/BlockNoteEditor.swift`
  - `apps/ios/HouseholdNotes/MarkdownEditorControls.swift`
  - `apps/ios/HouseholdNotes/NoteMarkdown.swift`
  - `apps/ios/HouseholdNotes/NoteDocument.swift`
  - `apps/ios/HouseholdNotes/WorkspaceStore.swift`
  - `apps/ios/HouseholdNotes/WorkspacePath.swift`
  - `apps/ios/HouseholdNotes/WorkspaceViews.swift`
- Repository specifications & governance:
  - `.specify/memory/constitution.md`
  - `specs/005-markdown-and-properties/spec.md`
  - `specs/006-markdown-workspace-and-block-editor/spec.md`
  - `specs/006-markdown-workspace-and-block-editor/research.md`
  - `specs/007-peer-workspace-sync/spec.md`
- User intake:
  - `.specify/assessments/markdown-outliner-navigation/intake.md`
