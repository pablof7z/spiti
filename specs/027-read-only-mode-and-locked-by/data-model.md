# Data Model: Read-Only Default Mode, Locked-By Metadata, and Read-Only Todo Editing

## Entities

### 1. `EditorInteractionMode` (`apps/ios/Spiti/SegmentedNoteEditor.swift`)
State machine governing what interactions are permitted on a note screen.

| State | `allowsDocumentEditing` | `allowsChecklistEditing` | `allowsMetadataEditing` | `allowsWidgetEditing` |
| --- | --- | --- | --- | --- |
| `.locked` | `false` | `false` | `false` | `false` |
| `.reading` | `false` | `true` | `false` | `false` |
| `.editing` | `true` | `true` | `true` | `true` |

State transitions:
- Open existing unlocked note → `.reading`
- Open locked note → `.locked`
- Open new draft / unwritten sub-note → `.editing`
- Tap toolbar `Edit` (`note-edit-toggle`) in `.reading` → `.editing`
- Tap toolbar `Done` (`note-edit-toggle`) in `.editing` → `.reading`
- Switch `activePath` or disappear → resets `isEditing = false` (`.reading` if unlocked, `.locked` if locked)
- Tap `[...]` → `Lock` → sets `lock: true`, `locked by: <member>`, `isEditing = false`, transitions to `.locked`
- Tap `[...]` → `Unlock` → sets `lock: false`, removes `locked by`, transitions to `.reading`

### 2. `NoteDocument` Lock Metadata (`apps/ios/Spiti/NoteDocument.swift`)
Frontmatter fields:
- `NoteDocument.isLocked: Bool` — reads YAML key `lock` (`"true"` case-insensitive).
- `NoteDocument.lockedBy: String?` — reads YAML key `locked by` (case-insensitive, trimmed non-empty string; supports member reference or plain name). Reserved in `NoteDocument.BuiltInField.isReserved`.
- `NoteDocument.settingLocked(_ locked: Bool, by memberReference: String? = nil) throws -> String`:
  - When `locked == true`: sets `lock: true`; if `memberReference` trims to non-empty, sets `locked by: <memberReference>` (reusing existing key casing if present, else `"locked by"`).
  - When `locked == false`: sets `lock: false` and removes any `locked by` row.

### 3. `WorkspaceStore.currentMemberReference` (`apps/ios/Spiti/WorkspaceStore.swift`)
Computed `String?` resolving the active household member for metadata attribution:
1. If `roster?.currentMember` exists → `current.reference(in: roster)`.
2. Else if trimmed `displayName` is non-empty → `displayName`.
3. Else → `nil`.

### 4. `SegmentedEditorSession.PersistenceScope` (`apps/ios/Spiti/SegmentedEditorSession.swift`)
- `.document` — requires `interactionMode.allowsDocumentEditing`.
- `.checklist` — requires `interactionMode.allowsChecklistEditing`.
