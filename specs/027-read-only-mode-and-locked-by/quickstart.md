# Quickstart Validation: Read-Only Default Mode, Locked-By Metadata, and Read-Only Todo Editing

## Prerequisites
- Xcode installed with iOS Simulator and Mac Catalyst SDKs
- Python 3 for `apps/ios/scripts/check-ios-guardrails.py`

## 1. Guardrails Check
```sh
python3 apps/ios/scripts/check-ios-guardrails.py
```
Expected: exit code `0`, zero violations.

## 2. Unit Tests (`SpitiTests`)
Run `NoteDocumentTests` and `SegmentedEditorTests` (and full `SpitiTests`) via `xcodebuild test`:
- Verify `NoteDocument.settingLocked(true, by: "Pablo")` writes `lock: true` and `locked by: Pablo`, `lockedBy == "Pablo"`, and `settingLocked(false)` writes `lock: false` and removes `locked by`.
- Verify `NotePropertiesView.summaryItems` includes `"Locked by: Pablo"` when locked and omits it when unlocked.
- Verify `SegmentedEditorSession` in `.reading` mode:
  - Blocks `updateTitle`, `updateProse`, `pasteImage`, `handleBottomCanvasTap`, `applyHeading`.
  - Allows `toggleItem`, `updateItemTitle`, `handleChecklistReturn`, `handleChecklistBackspaceWhenEmpty`, `deleteItem`, `reorderItem`, `indentItem`, `appendNewItem`, `pruneEmptyChecklistItems`.
  - Pressing Return on an empty checklist item in `.reading` mode removes the empty item and dismisses focus without creating prose.
- Verify `SegmentedEditorSession` in `.locked` mode blocks all checklist and document mutations.

## 3. Simulator Verification (`SpitiUIReview`)
- Open an existing note on iPhone/iPad simulator: verify `note-edit-toggle` (`Edit`) is present, prose is read-only, todo items can be toggled/edited/added/deleted without entering `.editing`.
- Tap `Edit`: verify title/prose become editable and toolbar shows `Done`. Tap `Done`: returns to `.reading`.
- Tap `[...]` → `Lock`: verify `Locked by: ...` appears in the summary bar, `Edit` and `+` hide, and todos cannot be modified. Unlock and verify `Locked by` disappears.

## 4. Deploy Verification
Follow `$deploy` for `mac`, `iphone`, `testflight`, and `kind2` (reporting each target's verified status or blocker).
