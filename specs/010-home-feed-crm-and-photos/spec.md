# Feature Specification: Home Feed, Markdown CRM, Directory Cards, Photos, Live Cursors & Smart Checklists

**Feature Branch**: `master` (tracked as `010-home-feed-crm-and-photos`)
**Created**: 2026-12-07
**Status**: Approved (`go` via `.specify/assessments/home-feed-crm-and-photos/decision.md`)

## User Scenarios & Testing

### User Story 1 — Home Feed, Bottom Tab Bar & Workspace-Wide Search/Tags (Priority: P1)
As a household member, I want a bottom tab bar (**Home**, **Notes**, **Contacts**) where **Home** shows items due within the next 7 days (from YAML frontmatter `due: YYYY-MM-DD`) and recently modified entries across notes and contacts, with **Search** (full-text + workspace-wide `#hashtag` filtering) and **Settings** in Home's top-right toolbar.

**Acceptance Scenarios**:
1. App opens with a native iOS `TabView` containing **Home**, **Notes**, and **Contacts**.
2. Home top-right toolbar has **Search** and **Settings**.
3. Home displays an **Upcoming** section for notes/contacts whose frontmatter `due:` is overdue or within the next 7 days, plus a **Recently Modified** feed sorted newest-first with title, 2-line preview, folder/contact context, hashtags, and relative timestamp.
4. Opening Search allows filtering all notes and contacts by keyword or by tapping any `#hashtag` present in any `.md` file body.

### User Story 2 — Markdown CRM under `/crm/` (Priority: P1)
As a household member, I want a **Contacts** tab backed by plain Markdown files under `/crm/` (one `.md` file per contact) with YAML frontmatter key/value fields (`phone`, `email`, `role`, `address`, plus custom keys), freeform Markdown notes, and inline `#hashtags`.

**Acceptance Scenarios**:
1. Contacts tab lists all `/crm/*.md` files with search, `#hashtag` filter chips, monogram avatars, and key field previews.
2. Tapping `+` creates a new contact via a native form (Name, Phone, Email, Role) saved to `/crm/<sluggified-name>.md`.
3. Opening a contact shows a compact interactive contact-field card (1-tap phone/email links + Edit Fields) directly above the real single-`UITextView` Markdown editor.

### User Story 3 — Notes Directory File Cards & Top-Right `[+]` New File (Priority: P1)
As a household member viewing a directory's `README.md` in **Notes**, I want to see all sibling files in that directory as cards below the README sorted by most recent activity (title + first couple of lines), and a top-right `[+]` button that starts a new file in the current directory and saves it under the sluggified title once typed.

**Acceptance Scenarios**:
1. Viewing `/README.md` (or `<dir>/README.md`) renders directory file cards below the editor content, sorted by most recent activity, showing title and 2-line preview, without breaking single-`UITextView` selection.
2. Tapping `+` in Notes opens a blank focused draft in the current directory without creating an empty file on disk yet.
3. Once the user writes a title (e.g., `Summer Packing`), the app saves `<current-dir>/summer-packing.md` automatically and stays seamlessly in the editor.

### User Story 4 — Resized Photo Capture/Upload, Inline Rendering & Binary Peer Sync (Priority: P1)
As a household member, I want to take a photo or choose one from my photo library and insert it into any note or contact, with automatic photo resizing and peer-to-peer binary sync over Iroh.

**Acceptance Scenarios**:
1. Keyboard toolbar provides an Insert Photo action offering Choose Photo (`PhotosPicker`) and Take Photo (camera when available).
2. Selected photos are automatically resized (max 1600px longest edge, JPEG compressed ≤ 900 KB), saved to `assets/<id>.jpg`, synced over Iroh via `notes-peer`, and inserted as standard Markdown `![Photo](relative/path.jpg)`.
3. Images render inline inside the single-`UITextView` editor without corrupting Markdown text or selection, and tapping an image opens a zoomable viewer.

### User Story 5 — Live Collaborator Cursors, Tinted Live Edits & Animated Checklist Auto-Sort (Priority: P1)
As a household member collaborating on a shared note or checking off a shopping list, I want to see other members' live cursors/name tags and color-coded backgrounds on their live edits over Iroh, and I want checking a checkbox to smoothly animate the checked item to the bottom of its checklist.

**Acceptance Scenarios**:
1. Iroh presence exchanges remote cursor UTF-16 selection ranges alongside `(room, name, editing)`.
2. Remote cursors render with collaborator-colored carets, non-colliding floating name pills, and color-tinted background highlights on live remote insertions (excluding blank lines).
3. Tapping a checkbox to complete it smoothly animates the item to the bottom of its checklist (keeping child sub-items attached); unchecking moves it back above checked items.

## Functional Requirements
- **FR-001**: `crates/notes-peer` tracks `updated_at_ms` per note in Loro metadata so recent activity syncs across peers.
- **FR-002**: `crates/notes-peer` supports binary image assets via `ASSETS_ROOM` + immutable `asset/<uuid>` Loro rooms with path validation (`.jpg`, `.jpeg`, `.png`, `.webp`, `.heic`) and 2 MB hard safety cap.
- **FR-003**: `crates/notes-peer` `PeerPresence` carries optional `selection_start` and `selection_end` (UTF-16 offsets) with `#[serde(default)]` backward compatibility.
- **FR-004**: `NoteDocument` reads and writes YAML frontmatter `due: YYYY-MM-DD` (supporting both unquoted and quoted ISO dates) while preserving existing YAML safety guarantees.
- **FR-005**: Workspace-wide inline `#hashtag` parser indexes tags across all `.md` files (excluding headings, URLs, and code spans).
- **FR-006**: All new screens pass `performAccessibilityAudit()` in Light/Standard and Dark/Accessibility-XXXL on compact iPhone SE simulator.
