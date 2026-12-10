# Implementation plan for Todo hierarchy

SwiftUI and TextKit on iOS 17.5+ and Mac Catalyst. The source remains the Markdown in WorkspaceStore. Existing sync, filters, sort and embedded widget contracts continue to use their existing paths.

## Constitution check

- Household control and privacy. Writes follow explicit gestures in the active workspace. No additional destinations or diagnostics record note text.
- Ownership. WorkspaceStore writes the source, the index supplies metadata and excerpts, and the two views present them.
- Reversibility. Validate source identity and lock state. Undo restores an exact prior source only while its successor still matches. Existing local save and retry paths handle errors.
- Verification. Exercise ordering, removal, Undo, linked descendants and excerpts through synthetic fixtures in the app.

## Design

1. Retain checked and unchecked index entries and derive a task forest after applying existing query, tag, person, due and scope rules.
2. Use the parsed Markdown list and one deterministic link parent for each reachable child file. Stop cycles and show matching descendants with ancestors as context.
3. Use platform list sections, swipe actions and drag/drop with a sibling guard, with accessible commands for each operation.
4. Share the indexed body excerpt. Present it in the editor through layout and UIKit overlays without changing editor text.
5. Check the existing filter and sort flows and review on compact and regular width.

The design keeps Markdown hand-editable and mutations local to one note. No constitutional exceptions.
