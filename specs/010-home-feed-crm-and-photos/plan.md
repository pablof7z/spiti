# Implementation Plan: 010 Home Feed, Markdown CRM, Directory Cards, Photos, Live Cursors & Smart Checklists

## Architecture & Slice Order

1. **Rust `crates/notes-peer` (Sync, Metadata, Binary Assets, Cursor Presence)**
   - `workspace_path.rs`: add `AssetPath` validator for `.jpg`, `.jpeg`, `.png`, `.webp`, `.heic`.
   - `workspace.rs`: add `ASSETS_ROOM = "assets"` and `AssetsCatalog` (mirrors `Catalog` with append-only path claims and tombstones).
   - `presence.rs`: add `#[serde(default)] selection_start: Option<u32>`, `selection_end: Option<u32>` to `Activity` and `PeerPresence`.
   - `ffi.rs`:
     - Add `updated_at_ms: i64` to `PeerNote` (stored in Loro `note` map on save).
     - Add `PeerAsset { path, bytes, pending }`, `save_asset(path, bytes)`, `assets()`, `read_asset(path)`.
     - Update `set_open_note(path, name, editing, selection_start, selection_end)`.
   - `group_mobile.rs` & `session.rs`: authorize and exchange `ASSETS_ROOM` and `asset/<uuid>` rooms (tolerating older peers that decline `ASSETS_ROOM`), validate `AssetsCatalog` successor on import.
   - Add Rust integration tests (`cargo test -p notes-peer`) covering `updated_at_ms`, binary asset sync between two peers, and cursor presence exchange.
   - Rebuild UniFFI bindings + `NotesPeerFFI.xcframework` via `apps/ios/scripts/build-notes-peer.sh`.

2. **Swift Data & Sync Layer (`apps/ios/HouseholdNotes/`)**
   - `NoteDocument.swift`: support frontmatter `due: YYYY-MM-DD` (`dueDateString`, `dueDate`, `settingDueDate`), expose helper to read/write common scalar fields cleanly (`phone`, `email`, etc.), add `Due date` native `DatePicker` section in `NotePropertiesView.swift`.
   - `NotesFolder.swift` & `WorkspaceStore.swift`:
     - Track per-path `modifiedAt: [String: Date]` (from disk modification dates + `PeerNote.updatedAtMs`).
     - Support reading/writing binary assets (`saveAsset`, `assetData(for:)`, `assetURL(for:)`), syncing both folder-backed and `LocalNotes`-backed stores.
     - Add `availablePath(inDirectory:slug:)` (public) and `WorkspaceIndex.swift` for fast derived queries: `upcomingDueItems(withinDays: 7)`, `recentItems`, `crmContacts`, `allTags`, `filesInDirectory(forReadmePath:)`, `search(query:tag:)`, and inline `#hashtag` extraction.
   - `WorkspaceMedia.swift`: orientation-normalized photo downscaling (max 1600px, JPEG quality 0.78, ≤ 900 KB) + unique `assets/YYYYMMDD-xxxxxxxx.jpg` path generator.
   - `LiveCollaboration.swift`: restore `LiveEditHighlights`, `LiveCursor` UTF-16 projection, `EditorMarker`, and `MarkerOverlay` wired into `WorkspaceSyncCoordinator.swift` (with 1s live polling while editing/collaborating and remote diff attribution).

3. **Editor Enhancements (`MarkdownBlocks.swift`, `MarkdownEditorControls.swift`, `BlockNoteEditor.swift`)**
   - `MarkdownBlocks.swift`: add `sortChecklistAfterToggle(in:toggledLineLocation:)` moving checked items to the bottom of their checklist (preserving child subtrees) and returning old→new line movement mapping for smooth spring animation.
   - `MarkdownEditorControls.swift`:
     - Detect inline `#hashtag` spans (tinted & tappable) and Markdown image lines `![alt](target)` (reserving exact vertical space in paragraph style so `UITextView` never breaks UTF-16 offsets).
     - Render rounded inline image cards in an overlay synced with layout rects; tap opens full-screen photo viewer.
     - Add Photo button (`photo.badge.plus`) to the minimal keyboard toolbar (`Bold`, `Bulleted List`, `Checklist`, `Photo`, `Dismiss keyboard`).
   - `BlockNoteEditor.swift`:
     - Integrate `MarkerOverlay` for live remote cursors + collaborator-tinted live edit highlights.
     - Integrate animated snapshot slide when checklist auto-sort reorders items (respecting Reduce Motion).
     - Host optional directory file cards footer directly inside `textView`'s scroll area when viewing a `README.md`, preserving single-`UITextView` selection and zero nested scrolling.
     - Support deferred draft-to-slug creation (`onDraftTitleReady`) for Notes' top-right `+` flow.

4. **Native iOS UI Surfaces (`WorkspaceViews.swift`, `HomeView.swift`, `ContactsView.swift`, `SearchView.swift`, `PhotoViews.swift`)**
   - `WorkspaceRootView`: native 3-tab `TabView` (**Home**, **Notes**, **Contacts**), each with its own `NavigationStack`.
   - `HomeView`: top-right **Search** + **Settings** buttons, **Upcoming (Next 7 Days)** due cards, **Recently Modified** feed cards.
   - `SearchView`: full-text + workspace-wide `#hashtag` filter chips + instant results across notes & contacts.
   - `ContactsView`: `/crm/` list with `.searchable`, `#hashtag` filter bar, `+` New Contact sheet, and `ContactDocumentScreen` (compact 1-tap Phone/Email/Role frontmatter card + Edit Fields + full `BlockNoteEditor`).
   - `WorkspaceDocumentScreen` (Notes): top-right `+` button starting a deferred draft in the current directory, directory file cards under `README.md`, existing `< parentDir` + `title / firstPath` nav bar, and photo picker/camera sheets.
   - Update `project.yml` (`NSCameraUsageDescription`) and regenerate Xcode project via `xcodegen generate --spec apps/ios/project.yml`.

5. **Verification & Delivery**
   - Rust `cargo test -p notes-peer` green.
   - Swift unit tests (`HouseholdNotes`) covering `NoteDocument` due dates, `#hashtag` extraction, `WorkspaceIndex`, checklist auto-sorting, photo resizing, and `LiveEditHighlights`.
   - `HouseholdNotesUIReview` updated and expanded to exercise Home feed, due items, Search + `#hashtag` filtering, Contacts CRM create/edit, Notes directory cards + `+` slug creation, photo insertion + inline rendering, live collaborator cursor overlay, and checklist auto-sort — verified in **Light/Standard** AND **Dark/Accessibility-XXXL** with screenshot inspection and `performAccessibilityAudit()`.
   - Restore simulator to Light/`large`, commit cleanly on `master`, build + install + launch the signed build on Pablo's iPhone + Mac.
