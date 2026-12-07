# Decision: Home Feed, Markdown CRM, Bottom Tab Bar, and Photo Attachments

- **Slug**: home-feed-crm-and-photos
- **Decided**: 2026-12-07
- **Verdict**: go
- **Artifacts reviewed**: intake.md, research.md, problem.md, concept.md, owner review (`~/Sync/Questions/inbox/2026-12/household/07-home-feed-crm-and-photos-assessment.md`)

## Scorecard

| Criterion | Rating | Justification |
|-----------|--------|---------------|
| Problem validity | strong | Direct product-owner request unifying home overview, upcoming deadlines, household contacts, and visual notes in one Markdown workspace. |
| Evidence strength | strong | Grounded directly in codebase constraints (`NoteDocument` frontmatter, `NotesPeer` sync, single-`UITextView` editor) and confirmed owner decisions. |
| Value vs. inaction | strong | Gives Settings and Search a dedicated Home, surfaces upcoming frontmatter `due:` items automatically, brings household contacts into `/crm/`, indexes `#hashtags` workspace-wide, and adds synced resized photo attachments. |
| Feasibility / appetite | strong | All four capabilities are cleanly bounded now that file layout, due-date format, tag scope, tab structure, and automatic image resizing for binary peer sync are decided. |
| Strategic fit | strong | Aligns directly with Constitution Principle III (plain human-readable Markdown source of truth, simple ownership) and native iOS navigation (`TabView`). |
| Risk posture | adequate | Binary image sync in `NotesPeer` is the highest-complexity slice; resizing images before save/sync bounds payload size and keeps peer sync reliable. |

## Owner Decisions Locked In

1. **Scope & phasing**: Deliver all four capabilities together — including peer-to-peer binary file sync for photos, with automatic photo resizing before storing/syncing so large raw camera images are never sent over the wire.
2. **CRM folder & workspace-wide hashtags**:
   - Store contact files under `/crm/` (one `.md` file per contact, with YAML frontmatter key/value fields like `phone` plus freeform Markdown notes).
   - Store `#hashtags` inline in the Markdown note body. Tag indexing and filtering apply across the entire workspace (any `.md` file, not just `/crm/`), and notes/contacts are searchable by tag.
3. **Due-date format**: `due:` in YAML frontmatter ONLY, using `YYYY-MM-DD` format. Home surfaces items with `due:` within the next 7 days (and recently modified entries).
4. **Navigation chrome**: Bottom tab bar with **Home**, **Notes** (opens `/README.md`), and **Contacts** (opens `/crm/`). Place **Search** and **Settings** on the **Home** tab's top-right toolbar.
5. **Notes directory cards & top-right `[+]`**:
   - Under a directory's `README.md` content, display all files in that directory as cards sorted by most recent activity, showing each file's title and first couple of lines.
   - Add a top-right `[+]` button in Notes that starts a new file in the current directory; once the user writes the title, save the file using the sluggified title (e.g., `My Note` → `my-note.md` in the current directory).
6. **Editor collaboration & checklist polish**:
   - Restore live remote collaborator cursors and color-coded live edit highlight backgrounds over Iroh presence.
   - When toggling a checkbox item to checked, automatically re-sort that checklist with a smooth animation so checked items move to the bottom of the list (and unchecking moves it back up cleanly).

## Verdict & Rationale

**Go** — proceed to `$speckit-specify` with the locked-in decisions above.

## If go — Handoff to `$speckit-specify`

- **Suggested feature branch / spec name**: `010-home-feed-crm-and-photos`
- **Problem statement**: Household members need a Home overview (recent edits + entries due within 7 days via frontmatter `due: YYYY-MM-DD`, with Search and Settings in the top-right toolbar), a bottom tab bar (`Home`, `Notes` at `/README.md`, `Contacts` at `/crm/`), a Markdown CRM under `/crm/` with frontmatter k/v fields and freeform notes, workspace-wide inline `#hashtag` indexing and filtering, and camera/photo-library image capture with automatic resizing and peer-to-peer binary sync.
- **Chosen concept**: Unified single-workspace Markdown hub built on the existing single-`UITextView` editor, `NoteDocument` YAML frontmatter, native iOS `TabView`, workspace-wide tag & due-date index, and resized binary asset sync in `crates/notes-peer`.
- **Key constraints and non-goals**:
  - Plain `.md` files with YAML frontmatter remain the single source of truth; no proprietary database.
  - Due dates are YAML frontmatter `due: YYYY-MM-DD` only (no ad-hoc inline date parsing).
  - Hashtags live inline in note bodies and are indexed workspace-wide across notes and contacts.
  - Photos are automatically resized/compressed before saving and syncing so binary peer sync stays fast and bounded.
  - No rich-text/WYSIWYG database, no external cloud storage, no iOS Contacts two-way sync in v1.
- **Open risks to address during specification and planning**:
  - Binary asset path validation, storage layout, deduplication/naming, and payload size caps in `crates/notes-peer` (`workspace_path.rs` and `workspace.rs`).
  - Tracking per-file modification timestamps (`updated_at`) reliably across local edits and peer sync for the Home "Recently Modified" feed.
  - Rendering inline Markdown images cleanly inside the TextKit 1 `UITextView` without breaking selection, copy/paste, or Dynamic Type.
