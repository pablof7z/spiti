# Data Model: Page Outline Mode (Spec 014)

**Feature**: `014-page-outline-mode`  
**Date**: 2026-12-07  
**Module**: `apps/ios/Spiti/PageOutlineModel.swift` (pure Swift, zero UIKit/SwiftUI dependency so every rule is deterministically unit-testable)

---

## Core Entities

### 1. `OutlineHydratedPage`
Metadata captured for each existing linked descendant page expanded during hydration so round-trip commit preserves frontmatter, headings, and non-destructive empty-page behavior.

| Field | Type | Description |
| --- | --- | --- |
| `path` | `String` | Canonical normalized workspace path (e.g., `path1/item-2.md`) |
| `originalSource` | `String` | Full original file content including YAML frontmatter at session open |
| `strippedHeadingLine` | `String?` | Leading `# ...` line omitted from the indented outline projection, if any |
| `originalHeadingTitle` | `String?` | Plain title extracted from `strippedHeadingLine` (used to detect label renames) |
| `originalLinkLabel` | `String` | Display label from the parent's Markdown link when hydrated |
| `hadHydratedBody` | `Bool` | `true` if the descendant contributed at least one indented body line during hydration |

### 2. `OutlineSessionSnapshot`
Immutable baseline created when entering Outline Mode on `rootPath`.

| Field | Type | Description |
| --- | --- | --- |
| `rootPath` | `String` | Canonical path of the page being outlined (e.g., `path1/README.md`) |
| `initialBuffer` | `String` | Initial hydrated Markdown body presented in the in-place outline editor |
| `hydratedPages` | `[String: OutlineHydratedPage]` | Lookup by lowercased canonical path for all expanded descendants |
| `hydratedLinkTargets` | `[String: String]` | Fallback map from unambiguous raw relative targets to canonical paths so re-parented hydrated links preserve file identity |
| `originalSources` | `[String: String]` | Snapshot of `[path: fullSource]` for `rootPath` plus every hydrated descendant (used for external-modification conflict detection on commit) |

### 3. `OutlineLine` (Internal Parser Token)
Line-level parse unit for column-aware subtree extraction.

| Field | Type | Description |
| --- | --- | --- |
| `rawText` | `String` | Line text excluding trailing `\n` |
| `leadingCols` | `Int` | Leading whitespace columns (`" "` = 1, `"\t"` = 2) |
| `isBlank` | `Bool` | `rawText.trimmingCharacters(in: .whitespaces).isEmpty` |
| `isInsideFence` | `Bool` | `true` for lines inside a fenced code block (` ``` ` / `~~~`) |
| `listItem` | `OutlineListItemMeta?` | Present when the line (outside fences) is a bullet (`*`/`-`/`+`), checklist (`- [ ]`/`- [x]`), or ordered (`1.`) item |

### 4. `OutlineListItemMeta`
Parsed metadata for a list item line.

| Field | Type | Description |
| --- | --- | --- |
| `markerPrefix` | `String` | Exact list marker + spacing after leading indent (e.g., `"* "`, `"- "`, `"- [ ] "`, `"1. "`) |
| `rawContent` | `String` | Content following `markerPrefix` |
| `displayLabel` | `String` | Link display label if linked, otherwise `rawContent` |
| `linkTarget` | `String?` | Raw Markdown link target if the item is a full-line link (`[label](target)` or `[file.md]`) |
| `isExternalLink` | `Bool` | `true` when `WorkspacePath.isExternalURL(target)` |

### 5. `OutlineCommitPlan`
Deterministic output of `PageOutlineEngine.planCommit(...)`, executed when closing Outline Mode (**Done**).

| Field | Type | Description |
| --- | --- | --- |
| `writes` | `[String: String]` | Only paths whose target full file content differs from `existingSource(path)` (or did not exist). Empty if nothing changed |
| `createdPaths` | `[String]` | Ordered list of brand-new descendant paths to be created |
| `updatedPaths` | `[String]` | Ordered list of existing descendant paths whose content changed |
| `rootChanged` | `Bool` | `true` if `rootPath` content differs from its snapshot |

### 6. `OutlineCommitResult` & `OutlineConflict`
Return value of `WorkspaceStore.applyOutlineCommit(...)`.

```swift
struct OutlineConflict: Equatable {
    let changedPaths: [String]
}

enum OutlineCommitResult: Equatable {
    case committed(createdCount: Int, updatedCount: Int)
    case noChanges
    case conflict(OutlineConflict)
    case failed(message: String)
}
```

---

## Pure Algorithms (`PageOutlineEngine`)

### Algorithm 1: `hydrate(rootPath:existingPaths:textForPath:maxDepth:)` → `OutlineSessionSnapshot`

1. Read `rootSource = textForPath(rootPath)` and extract `rootBody = NoteDocument(rootSource).body`.
2. Initialize `visited: Set<String> = [rootPath.lowercased()]`, `hydratedPages: [String: OutlineHydratedPage] = [:]`, `originalSources: [String: String] = [rootPath: rootSource]`, and `hydratedLinkTargets`.
3. Recursively expand `expandBody(_ body: String, ownerPath: String, depth: Int) -> [String]`:
   - Track fenced code blocks line-by-line so code lines pass through untouched.
   - For each non-fenced list item whose `linkTarget` resolves (via `WorkspacePath.resolveLink(target, from: ownerPath)`) to a canonical existing path `childPath` where:
     - `depth < maxDepth` (default `12`)
     - `!WorkspacePath.isCRMPath(childPath)`
     - `!visited.contains(childPath.lowercased())`
     - If `childPath` is already in `visited` (cycle or duplicate link), leave the line collapsed without expanding.
   - Mark `visited.insert(childPath.lowercased())`, read `childSource = textForPath(childPath)`, and record `originalSources[childPath] = childSource`.
   - Extract `childBody = NoteDocument(childSource).body`.
   - If the first non-blank line is an H1 heading (`# ...`), strip it plus up to one immediately following blank line; record `strippedHeadingLine` and `originalHeadingTitle`.
   - Trim trailing empty lines from the remaining body lines and record `OutlineHydratedPage`.
   - Emit the parent bullet line preserving its `[label](target)` backing text (rendered in neutral text/bullet color with hidden brackets/target in `.outline` mode) and recursively expand the child body indented by `"  "` (plus the parent item's own indent).

### Algorithm 2: `planCommit(buffer:snapshot:existingPaths:textForPath:creatorReference:)` → `OutlineCommitPlan`

1. Seed `reservedPaths = Set(existingPaths.map { $0.lowercased() })`.
2. Track `writes: [String: String] = [:]`, `createdPaths: [String] = []`, `updatedPaths: [String] = []`, `writtenCanonicalPaths: Set<String> = []`.
3. Run recursive `materialize(lines: [OutlineLine], ownerPath: String) -> String`:
   - Iterate `i = 0 ..< lines.count`:
     - If `lines[i]` is NOT a list item (or is inside a fenced code block): emit `lines[i].rawText` verbatim, `i += 1`.
     - If `lines[i]` IS a list item with `itemIndent = lines[i].leadingCols`:
       - Collect its indented child span `childStart ..< childEnd`:
         - Include line `j` if `!lines[j].isBlank && lines[j].leadingCols > itemIndent` (or inside a fenced block opened within the child).
         - Include blank line `j` **only if** there exists a later non-blank line `k > j` before any non-blank line with `leadingCols <= itemIndent` where `lines[k].leadingCols > itemIndent`.
       - Check whether `childLines` has at least one non-blank line (`hasChildren`).
       - Resolve existing workspace target if `item.linkTarget != nil && !item.isExternalLink` via `WorkspacePath.resolveLink(target, from: ownerPath)` (falling back to `snapshot.hydratedLinkTargets` if the user moved the bullet across levels).
       - **Case 1: Leaf item (`!hasChildren`)**:
         - If `item` points to a hydrated page that originally had content (`hydrated.hadHydratedBody == true`) and hasn't already been written: reconstruct empty body with preserved heading & frontmatter (never deleting the file) and add to `writes` if changed.
         - Otherwise, if `item` points to an existing workspace file, keep its link (updating relative path if moved) without touching the target file.
         - Otherwise (plain leaf bullet like `* item 1`, `* child 2`, `* child 1.1`): emit `lines[i].rawText` verbatim; zero file created.
       - **Case 2: Branch item (`hasChildren`)**:
         - Extract `plainTitle = NoteSummary.plainLine(from: Substring(item.displayLabel)).trimmingCharacters(in: .whitespacesAndNewlines)`.
         - If `plainTitle.isEmpty` or `item.isExternalLink` or resolved target is `/crm/`: emit `lines[i].rawText` and `childLines` verbatim in `ownerPath`.
         - Otherwise choose `targetPath`:
           - Reuse `resolvedTarget` if valid and not yet written in this pass.
           - Else allocate via `WorkspacePath.proposeChildPath(for: plainTitle, from: ownerPath, existingPaths: reservedPaths)` and insert `targetPath.lowercased()` into `reservedPaths`.
         - Mark `writtenCanonicalPaths.insert(targetPath.lowercased())`.
         - De-indent `childLines`: compute `minCols = childLines.filter { !$0.isBlank }.map(\.leadingCols).min() ?? 2` and strip `minCols` columns from each non-blank line.
         - Recursively compute `childBodyContent = materialize(lines: deindentedChildLines, ownerPath: targetPath)`.
         - Build `finalChildSource`:
           - Existing file: restore/update stripped `# Heading` (updating to `# \(item.displayLabel)` if label changed), preserve YAML frontmatter via `NoteDocument(existingSource).replacingBody(with:)`, record in `writes` + `updatedPaths` only if changed.
           - Brand-new file: build `# \(item.displayLabel)\n\n\(childBodyContent)\n`, stamp `Created by` if `creatorReference != nil`, record in `writes` + `createdPaths`.
         - Emit rewritten parent line preserving original indent + `item.markerPrefix` + `[\(escapedLabel)](\(relLink))`.
         - Advance `i = childEnd`.
4. Reconstruct `finalRootSource = NoteDocument(snapshot.originalSources[snapshot.rootPath] ?? "").replacingBody(with: finalRootBody)`. Record in `writes` + set `rootChanged = true` only if changed.

---

## State Transitions (In-Place `WorkspaceDocumentScreen`)

```mermaid
stateDiagram-v2
    [*] --> StandardEditor: Open page
    StandardEditor --> OutlineEditing: Tap [...] -> Outline Mode (hydrate)
    OutlineEditing --> OutlineEditing: Type / Indent / Outdent (buffered in @State)
    OutlineEditing --> ConfirmDiscard: Tap Cancel (dirty)
    OutlineEditing --> StandardEditor: Tap Cancel (clean, 0 writes)
    ConfirmDiscard --> OutlineEditing: Keep Editing
    ConfirmDiscard --> StandardEditor: Discard Changes (0 writes)
    OutlineEditing --> CheckingConflicts: Tap Done (planCommit)
    CheckingConflicts --> StandardEditor: No changes (0 writes)
    CheckingConflicts --> ConflictPrompt: External file changed
    ConflictPrompt --> OutlineEditing: Keep Editing
    ConflictPrompt --> Committing: Overwrite with Outline
    CheckingConflicts --> Committing: Snapshot clean
    Committing --> StandardEditor: Batch write succeeded
    Committing --> SaveFailed: Write error (outline stays active)
    SaveFailed --> Committing: Tap Retry
    SaveFailed --> OutlineEditing: Continue editing
```

---

## Validation Rules

1. Every generated or resolved path MUST pass `WorkspacePath.normalize(_:)` (no `..`, no hidden segments, `.md` extension).
2. `WorkspacePath.isCRMPath(_:)` targets are never hydrated and never written by Outline Mode.
3. `reservedPaths` is case-insensitive (`lowercased()`), preventing APFS collisions.
4. No file is ever deleted during Outline Mode commit.
5. Trailing newline normalization produces clean POSIX-friendly Markdown files.
