# Quickstart Validation Guide: Page Outline Mode (Spec 014)

**Feature**: `014-page-outline-mode`  
**Spec**: [spec.md](spec.md) · **Data Model**: [data-model.md](data-model.md) · **Contract**: [contracts/outline-mode-contract.md](contracts/outline-mode-contract.md)

---

## Prerequisites

- macOS with Xcode 16+ and `xcodegen` installed (`brew install xcodegen`)
- Dedicated compact iPhone simulator UUID (`$NOTES_SIMULATOR_ID`) from `xcodebuildmcp simulator list`
- Repository root: `/Users/pablofernandez/Work/household`

Regenerate Xcode project after adding new Swift files:

```sh
xcodegen generate --spec apps/ios/project.yml
```

---

## Validation 1: Deterministic Unit Tests (`SpitiTests`)

Run the new `PageOutlineTests` suite plus existing workspace/editor tests:

```sh
xcodebuildmcp simulator test \
  --scheme Spiti \
  --configuration Debug \
  --simulator-id "$NOTES_SIMULATOR_ID" \
  --derived-data-path build/spiti-tests \
  --extra-args "-only-testing:SpitiTests/PageOutlineTests"
```

### Scenarios Verified by `PageOutlineTests`
1. **Canonical `/path1/README.md` bulk creation**:
   - Exact input from [spec.md](spec.md) (`item 1`, `item 2` → `child 1` with intro prose, `child 1.1`/`child 1.2`, trailing prose, `child 2`, `item 3`, trailing root line).
   - Verifies exact file set created (`path1/item-2.md`, `path1/item-2/child-1.md`), exact contents of all 3 files, and zero files created for leaf bullets.
2. **Leaf note parent (`trips/greece.md`)**:
   - Outlining `* Athens` with indented `* Acropolis` creates `trips/greece/athens.md` and rewrites parent bullet to `* [Athens](greece/athens.md)`.
3. **Hydration round-trip & frontmatter preservation**:
   - Re-hydrating `path1/README.md` expands `item-2.md` and `item-2/child-1.md` without duplicating `# item 2` / `# child 1` or leaking YAML frontmatter (`icon`, `due`, `Created by`).
   - Committing unchanged hydrated buffer produces `.noChanges` (zero writes).
   - Editing a hydrated descendant and adding a new sibling branch preserves existing frontmatter and creates only the new file.
   - Renaming a hydrated bullet's label preserves the existing path and updates the matching H1 heading.
4. **Edge cases**:
   - 4-space and tab indentation de-indent cleanly.
   - Fenced code blocks inside indented children preserve code indentation and do not parse `* ` inside code as bullets.
   - Checklists (`- [ ]`) and ordered items (`1.`) preserve markers when promoted to links.
   - Duplicate sibling bullet titles allocate unique paths (`notes.md`, `notes-2.md`).
   - Cyclic links (`a.md -> b.md -> a.md`) and duplicate links terminate cleanly without infinite recursion or dual-write clobbering.
   - External URLs (`https://...`) and `/crm/` links are never hydrated or materialized.
   - Clearing all content under a hydrated link updates the file to heading-only without deleting it.
5. **Editor indent/return ergonomics (`NoteMarkdown`)**:
   - `indentEdit(outdent:at:includeNonListLines: true)` indents/outdents both bullets and continuation prose lines.
   - `returnEdit(at:preserveParagraphIndent: true)` keeps leading indentation on continuation prose and steps out on whitespace-only indented lines.
6. **Atomic store commit, conflict detection & save failure (`WorkspaceStore`)**:
   - `applyOutlineCommit` commits root + descendants in one atomic `applyWorkspaceChanges` batch and stamps `Created by` on new files.
   - External modification of root or hydrated descendant returns `.conflict(...)` with zero overwrites until forced.
   - Injected `beforeSave` error returns `.failed(...)` without modifying persisted state; clearing error and retrying commits cleanly.

---

## Validation 2: End-to-End Simulator UI Review & Accessibility (`SpitiUIReview`)

Run the automated UI review suite on a compact iPhone simulator in Light/Standard and Dark/Accessibility-XXXL:

```sh
# Light / Standard
xcodebuildmcp simulator-management set-appearance --simulator-id "$NOTES_SIMULATOR_ID" --mode light
xcrun simctl ui "$NOTES_SIMULATOR_ID" content_size large
xcodebuildmcp simulator test \
  --scheme SpitiUIReview \
  --configuration Debug \
  --simulator-id "$NOTES_SIMULATOR_ID" \
  --derived-data-path build/notes-ui-review \
  --extra-args "-only-testing:SpitiUIReviewTests/BlockWorkspaceWorkflowTests/testPageOutlineModeBulkDescendantCreation"

# Dark / Accessibility-XXXL
xcodebuildmcp simulator-management set-appearance --simulator-id "$NOTES_SIMULATOR_ID" --mode dark
xcrun simctl ui "$NOTES_SIMULATOR_ID" content_size accessibility-extra-extra-extra-large
xcodebuildmcp simulator test \
  --scheme SpitiUIReview \
  --configuration Debug \
  --simulator-id "$NOTES_SIMULATOR_ID" \
  --derived-data-path build/notes-ui-review-dark-axxxl \
  --extra-args "-only-testing:SpitiUIReviewTests/BlockWorkspaceWorkflowTests/testPageOutlineModeBulkDescendantCreation"

# Restore standard simulator appearance/type size
xcodebuildmcp simulator-management set-appearance --simulator-id "$NOTES_SIMULATOR_ID" --mode light
xcrun simctl ui "$NOTES_SIMULATOR_ID" content_size large
```

### End-to-End UI Flow Checked
1. Open a note, tap `[...]` (`note-actions`) → **Outline Mode** (`note-outline-mode`).
2. Verify the editor swaps **in-place** (no modal sheet) with `Cancel`, `Done`, zero live status count banners, uniform neutral bullets (no blue bullet tinting), and keyboard bar Indent/Outdent controls.
3. Type a 2-level nested outline with indented continuation prose using keyboard Indent/Outdent.
4. Capture screenshot and run `performAccessibilityAudit()` (expect 0 unexempted failures).
5. Tap **Done**; verify the normal page editor returns in-place, the parent bullet is now a clickable link, tapping into the created child page shows `# <title>` and its link to the grandchild, and tapping into the grandchild shows its de-indented prose + leaf bullets.
6. Re-open `[...]` → **Outline Mode** on the parent note; verify the tree hydrates inline and **Cancel** exits in-place cleanly with zero extra writes.

---

## Validation 3: Mac Catalyst Build Check

Verify Mac Catalyst compilation (in-place editor swap + `Tab`/`Shift+Tab`/`⌘]`/`⌘[` key commands):

```sh
xcodebuild -project apps/ios/Spiti.xcodeproj \
  -scheme Spiti \
  -configuration Debug \
  -destination 'platform=macOS,variant=Mac Catalyst' \
  CODE_SIGNING_ALLOWED=NO \
  build
```

Expected outcome: `BUILD SUCCEEDED` with zero compiler errors.
