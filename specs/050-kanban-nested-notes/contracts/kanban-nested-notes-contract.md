# Contract: Kanban Nested Child Notes

## Saved View YAML / JSON Schema Extension

Inside `kanbanConfig`:

```yaml
kanbanConfig:
  childNotes: grouped # separate (default) | grouped | hidden
  columns:
    - id: planning
      title: Planning
      color: blue
      startsFolded: false
      childPropertyKey: status
      rules:
        - id: planning-status
          key: status
          target:
            kind: value
            value: planning
```

## Hierarchy Folding Contract

Given ordered on-board entries `E` (matching the view filter + archive mode + live search, and landing in either an explicit column or the fallback column):

1. For each `e` in `E`, normalize `p = (WorkspacePath.normalize(e.path) ?? e.path).trimmingCharacters(in: CharacterSet(charactersIn: "/"))`, and compute `ownerDir(e) = WorkspacePath.companionDirectory(for: p).lowercased()`.
2. Build `ownerByDir: [String: WorkspaceEntrySummary]` for all `e` with `!ownerDir(e).isEmpty`. If both `foo.md` and `foo/README.md` map to `"foo"`, prefer `foo.md` (matching `WorkspaceSidebarTree`, `WorkspacePath.navigationTrail`, and `WorkspaceIndex.directoryCards`).
3. For each `e` in `E`, find `nearestAncestor(e)`:
   - First check `ownerByDir[ownerDir(e)]`; if present and its normalized lowercased path differs from `e`'s (e.g. `e` is `foo/README.md` and owner is `foo.md`), return that owner.
   - Otherwise walk `WorkspacePath.parentDirectory(of:)` upward from `ownerDir(e)` until hitting a non-empty key in `ownerByDir` (whose path differs from `e`) or reaching `""`.
4. Depth of `e` in the matched forest:
   - Depth 0 (root): `nearestAncestor(e) == nil`.
   - Depth 1 (direct child): `nearestAncestor(e)` has depth 0.
   - Depth 2+ (descendant): `nearestAncestor(e)` has depth >= 1.
5. Output by `config.childNotes`:
   - `.separate`: all `e` in `E` are root cards (`children = []`).
   - `.hidden`: only depth-0 entries are root cards (`children = []`).
   - `.grouped`: only depth-0 entries are root cards; each root card's `children` are all depth-1 entries whose `nearestAncestor` is that root, in their existing `E` sort order, with `propertyValue` resolved from the root's bucket column `childPropertyKey`. Depth 2+ entries are omitted.

## Card Interaction Contract

- Dragging or invoking `Move to…` on a `KanbanCardItem` passes `card.entry.path` only.
- Tapping the parent card area calls `onOpenPage(card.entry.path)`.
- Tapping a child row calls `onOpenPage(child.entry.path)`.
- When `card.children.count > 5`, render the first 5 rows and a `Show N more` button that toggles showing all rows (and `Show less` when expanded).
