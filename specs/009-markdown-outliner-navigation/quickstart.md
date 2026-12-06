# Quickstart Validation Guide: Spec 009 Markdown Outliner & Inline Expansion

## 1. Unit Tests

Run all unit tests on the dedicated review simulator:

```sh
xcodebuildmcp simulator test \
  --project-path apps/ios/HouseholdNotes.xcodeproj \
  --scheme HouseholdNotes \
  --configuration Debug \
  --simulator-id 897C4EFA-925B-49D4-BB94-584D5D20D620 \
  --derived-data-path build/notes-ui-review
```

Verify passing coverage for:
- `MarkdownBlocksTests`: indent/outdent, single-item & nested-subtree DnD move, `README.md` link append (existing bullet list, no bullet list, empty file), and multi-peer duplicate link deduplication.
- `OutlineProjectionTests`: 3-level recursive inline projection, matching child `# Title` suppression, empty child placeholder, cycle detection (`A → B → A`), and per-device `ExpansionStateStore` persistence.
- `WorkspaceStoreTests`: directory reconciliation auto-linking unlinked sibling files and subdirectories into `README.md` without duplicates.

## 2. Simulator UI Review & Accessibility Audits

Run `HouseholdNotesUIReview` in **Light / Standard** and **Dark / Accessibility XXXL** (restoring `large` afterward):

```sh
xcodebuildmcp simulator-management set-appearance --simulator-id 897C4EFA-925B-49D4-BB94-584D5D20D620 --mode light
xcrun simctl ui 897C4EFA-925B-49D4-BB94-584D5D20D620 content_size large
xcodebuildmcp simulator test \
  --project-path apps/ios/HouseholdNotes.xcodeproj \
  --scheme HouseholdNotesUIReview \
  --configuration Debug \
  --simulator-id 897C4EFA-925B-49D4-BB94-584D5D20D620 \
  --derived-data-path build/notes-ui-review
```

Verify via exported screenshots & assertions:
1. Root `README.md` opens as borderless Markdown (zero list separators, zero swipe actions, zero *Also in this folder* section) with loose `3.md` auto-linked as a Markdown bullet inside `README.md`.
2. Promoting `* project1` via non-swipe action creates `project1.md` on edit (and leaves no orphan file if backed out empty).
3. Expanding `project1` inline reveals its child items directly beneath it, allows editing directly into `project1.md`, and stays expanded across relaunch on the same device without modifying `README.md` frontmatter.
4. Reordering list items moves the item (and nested children) cleanly in both UI and saved Markdown.
5. `performAccessibilityAudit()` passes with 0 unexempted failures in Light/Standard and Dark/Accessibility-XXXL.

## 3. Real Device & Mac Verification

Build and install the `Staging` configuration on Pablo's iPhone and Mac ("Designed for iPad"), then verify borderless Markdown editing, inline expansion, drag-and-drop reordering, and Obsidian folder interoperability.
