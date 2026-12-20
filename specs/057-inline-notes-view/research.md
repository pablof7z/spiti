# Research — Inline Notes Views

## Local definitions and editor routing

**Decision.** Use the existing local `spiti-view` definition and insert/edit form. Both commands capture an editor-owned insertion anchor and commit through the same structural edit path.

**Evidence.** [The inline block](../../apps/ios/Spiti/SegmentedInlineViewSection.swift) wires Edit and has an Insert form mode. [The existing command dispatcher](../../apps/ios/Spiti/WorkspaceViews.swift) routes the Kanban picker using workspace-level state and a path-based delivery. [The editor session](../../apps/ios/Spiti/SegmentedEditorSession.swift) owns the caret, structural mutations, and Undo. Its current-cursor helper can append when the target disappears, which is unsuitable for an anchor captured before a sheet opens. Two panes can show the same path.

**Alternative considered.** Reuse the path-based notification verbatim or insert Markdown at the selection active when the sheet closes. An originating editor identity and a captured anchor make the edit land in the intended editor. Move both insertion commands onto the existing editor-owned mutation route.

## Relative paths and result freshness

**Decision.** Bind relative operands against the canonical logical parent at evaluation time. Share lexical path joining with workspace link resolution and keep the typed bound query inside evaluation. Preserve the existing sorting and Todo completion rules.

**Evidence.** [LogicalPath](../../crates/notes-peer/src/logical_path.rs) already models canonical parent and path segments. Its link resolver has the dot-segment join along with link-only behaviors. [LogicalPathCatalog](../../apps/ios/Spiti/WorkspacePath.swift) supplies the note’s canonical logical identity and can change that identity as aliases change. Ordinary storage parent and companion directory are different concepts. [ViewEvaluator](../../apps/ios/Spiti/ViewEvaluator.swift) checks path operands during indexed candidate planning, hidden path policy, and final predicate matching. An invalid operand must stay distinct from an empty prefix, which can match everything. [The headless build](../../apps/backend/scripts/build-search-engine.sh) compiles the same Swift query sources. [The Full View sheet](../../apps/ios/Spiti/SegmentedInlineViewSection.swift) currently stores a resolved View, so a live host and block reference is needed for relative scope.

**Alternative considered.** Rewrite paths in each screen or replace relative operands with absolute operands when saving. Binding once makes preview, inline, and Full View agree while letting the original definition follow the host. Existing absolute queries retain their scope, including through the headless caller.

## Row metadata and native controls

**Decision.** Reuse the Notes list row, one property catalog, the native editor form, and the sidebar’s unread visual. Store only ordered field keys.

**Evidence.** [The row](../../apps/ios/Spiti/LinkListDisplayCell.swift) already uses UIKit list cells and a status-shaped pill, currently used for the archive marker. Selected Status reads page frontmatter, whereas the unqualified View filter `status` evaluates Todo state. [The property registry](../../apps/ios/Spiti/PropertyRegistry.swift) and [PathMetadata](../../apps/ios/Spiti/PathMetadata.swift) provide existing typed presentation functions. [The sidebar](../../apps/ios/Spiti/WorkspaceSidebarOutlineView.swift) draws one visual for unread state and also handles tree-specific descendant state. Share the visual and use direct unread for result rows. The design guide already uses independent native switches in forms. [Spiti+ design guide](../../apps/ios/DESIGN.md)

**Alternative considered.** Add a second row view around every evaluated result or embed property values in Markdown. The existing row retains navigation, reuse, and accessibility behavior. Its metadata can refresh from existing snapshots with the current viewer’s state.

## Footer removal

**Decision.** Remove the built-in footer and its exclusive session tracking.

**Evidence.** [The footer](../../apps/ios/Spiti/NoteFooterSlotView.swift) is the only production consumer of the editor’s body-link snapshot. [The index](../../apps/ios/Spiti/WorkspaceIndex.swift) also uses the underlying link extraction for other directory operations. [Workflow UI tests](../../apps/ios/SpitiUIReviewTests/BlockWorkspaceWorkflowTests.swift) use footer rows in independent workflows, including a Search preview check.

**Alternative considered.** Hide the header or rows with a condition. Removing the owner and its exclusive tracking removes the generated list and its background work. Keep shared extraction and move unrelated tests to their ordinary navigation route.

No open product or technical clarification is required for Phase 1. Android inline rendering remains tracked in the existing parity entry. A shared notes-peer change still invokes the repository’s mobile binding verification rules.
