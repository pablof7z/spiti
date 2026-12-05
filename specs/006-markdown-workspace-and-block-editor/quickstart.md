# Quickstart & Validation Guide: Markdown Workspace, Loro Sync & Block Editor

**Feature**: `specs/006-markdown-workspace-and-block-editor`

## Milestone 1 — Backend Filesystem `.md` + Loro Sync

1. **Install dependencies & run backend tests**:
   ```bash
   cd apps/backend
   npm install
   npm run typecheck
   npm test
   ```
   Expected: All existing auth/roster tests plus new workspace filesystem, external-edit `LoroText.update()` watcher, concurrent Loro merge, path-safety, and `/v2/workspace/sync` + `/v2/live` tests pass with 0 failures.

2. **Manual round-trip disk check**:
   Start backend pointing at a temp `--notes-dir`:
   ```bash
   node src/main.ts --state-dir /tmp/hn-state --notes-dir /tmp/hn-notes --listen 127.0.0.1:18761
   ```
   - Edit `/tmp/hn-notes/README.md` with any text editor → verify `/v2/workspace/sync` returns the Loro update reflecting the edit.
   - Submit a Loro update from a client → verify `/tmp/hn-notes/README.md` updates atomically on disk with clean Markdown.

## Milestone 2 — iOS Loro Integration + Block-Based Drill-In Editor

1. **Regenerate Xcode project & run unit tests**:
   ```bash
   xcodegen generate --spec apps/ios/project.yml
   xcodebuild test \
     -project apps/ios/HouseholdNotes.xcodeproj \
     -scheme HouseholdNotes \
     -destination 'platform=iOS Simulator,name=iPhone 16 Pro'
   ```
   Expected: All unit tests pass, including Loro round-trip/offline-merge, lossless `MarkdownBlock` parsing & serialization, link promotion, slug collision avoidance, and `DirectoryEntry` unlinked-sibling calculation.

2. **Run UI Review & Accessibility Audits (Light/Standard & Dark/AXXXL)**:
   ```bash
   xcodebuild test \
     -project apps/ios/HouseholdNotes.xcodeproj \
     -scheme HouseholdNotesUIReview \
     -destination 'platform=iOS Simulator,id=<DISPOSABLE_SIM_ID>'
   ```
   Verify exported screenshots cover:
   - Root `/README.md` home view with unlinked sibling file (`3.md`) appearing below the last line.
   - Swipe left on `* project1` → lazy sub-note creation → back without typing leaves no file/link → swipe left + type + back promotes to `* [project1](project1.md)` with `>` affordance → tap navigates directly into `project1.md`.
   - Drilling from `project1.md` into `* budget` creates `project1/budget.md` without moving `project1.md`.
   - Unlinked checkbox 1-tap toggle & swipe-right toggle; linked checkbox independent circle toggle vs. row navigation.
   - Global search across nested folders, live collaboration presence, Settings, and Invite flows — 0 unexempted `performAccessibilityAudit()` failures.
