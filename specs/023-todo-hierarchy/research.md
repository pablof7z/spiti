# Research decisions

- Use the existing Markdown parser, WorkspaceIndex summaries and canonical link resolution. Folder names alone cannot prove checkbox ancestry. For repeated links, prefer links to the source file's companion directory and use a stable tie break. Reject cyclic edges.
- Keep existing per-file filtering and sort. Show ancestors of matching open tasks as context and count matching completions directly.
- Use SwiftUI List with native swipe and onMove reordering available on the deployment target. Provide contextual Move Up and Move Down for people who cannot drag. [Apple drag and drop](https://developer.apple.com/design/human-interface-guidelines/drag-and-drop)
- Edit one source via WorkspaceStore. Preserve the byte ranges outside the moved or removed Markdown branch, including line endings. Undo uses an exact successor check.
- Reuse the index's short Markdown excerpt for both views. Reserve TextKit space for the editor overlay and leave the attributed text's backing characters intact.
