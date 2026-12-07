# Idea Research: Home Feed, Markdown CRM, Bottom Tab Bar, and Photo Attachments

- **Slug**: home-feed-crm-and-photos
- **Created**: 2026-12-07
- **Evidence confidence (overall)**: high

## Users & Demand

- Household owner (Pablo) explicitly requested all four pillars as the next stage of the Household app: a Home feed (recent edits + 7-day upcoming due items), a Markdown-backed people CRM with frontmatter + notes + hashtags, a bottom tab bar opening `/README.md` under Notes, and taking/uploading photos into documents — [source: user intake, 2026-12-07] (confidence: high).
- Earlier in the same session, Pablo asked to remove Search from the root note toolbar specifically because a main home screen will house app-level utilities (Settings, Search) — [source: session history, 2026-12-07] (confidence: high).
- Household management workflows naturally mix freeform lists, recurring household contacts (contractors, doctors, teachers, family, vendors), upcoming deadlines, and visual references (receipts, appliance labels, school flyers, repair photos) — [source: ASSUMPTION] (confidence: medium).

## Prior Art

- **Existing Frontmatter Foundation (`NoteDocument.swift` & `NotePropertiesView.swift`)**: Household Notes already parses and safely round-trips YAML `---` frontmatter key/value pairs while preserving unknown lines and editing the Markdown body cleanly in a single `UITextView` — [source: `apps/ios/HouseholdNotes/NoteDocument.swift`] (confidence: high).
- **Plain Markdown Folders (`NotesFolder.swift` & `WorkspacePath.swift`)**: Notes already map directly to readable `.md` files in a user-selected folder or app storage, matching Constitution Principle III ("files MUST remain readable and editable by household members") — [source: `.specify/memory/constitution.md`, `apps/ios/HouseholdNotes/NotesFolder.swift`] (confidence: high).
- **Obsidian / Monica / Apple Notes / Contacts**: Obsidian Dataview + Tasks + Contacts plugins validate storing one `.md` file per person with YAML properties + `#tags` + Markdown notes, and keeping images in a sibling/folder attachment path (`![caption](assets/...)`); native iOS `PhotosPicker` + `UIImagePickerController` provide frictionless camera/photo insertion — [source: ASSUMPTION] (confidence: medium).

## Market & Context

- Without a Home screen, users must manually navigate folders to remember what changed recently or what is due this week, and Settings/Search have no dedicated top-level home — [source: `apps/ios/HouseholdNotes/WorkspaceViews.swift`] (confidence: high).
- Storing household contacts in Apple Contacts lacks shared household notes, shared history, and custom household tags/fields; storing them in a proprietary SaaS CRM violates the plain-Markdown, local-first household ownership model — [source: `.specify/memory/constitution.md`] (confidence: high).
- Taking photos of receipts, meters, serial numbers, or documents currently forces switching out of Household Notes into Apple Photos or another app — [source: ASSUMPTION] (confidence: high).

## Data & Constraints

- **Sync engine currently allows `.md` files only**: `crates/notes-peer/src/workspace_path.rs` enforces that every synced `WorkspacePath` ends in `.md` (`"workspace path must name a Markdown file"`), and `NotesFolder.swift` filters exclusively on `.md` files. Syncing binary photos across Loro/Iroh peers requires extending the sync/storage layer (e.g., content-addressed media blobs alongside `.md` files) rather than putting large base64 strings into Loro CRDT text — [source: `crates/notes-peer/src/workspace_path.rs`, `apps/ios/HouseholdNotes/NotesFolder.swift`] (confidence: high).
- **Modified timestamps not yet tracked in synced catalog**: `NotesFolder` can read filesystem `contentModificationDateKey`, whereas `crates/notes-peer/src/workspace.rs` (`Catalog`) tracks only `paths` and `tombstones` without per-document `updated_at` timestamps; reliable cross-device "recently modified" ordering needs per-file modification timestamps from disk/peer metadata — [source: `crates/notes-peer/src/workspace.rs`] (confidence: high).
- **Due-date parsing does not exist yet**: `NoteMarkdown.swift` parses headings, lists, checklists, bold/italic/code, and mentions, with no due-date or `#hashtag` parser yet — [source: `apps/ios/HouseholdNotes/NoteMarkdown.swift`] (confidence: high).
- **iOS 17.5+ & Mac (Designed for iPad) target**: Standard SwiftUI `TabView`, `PhotosUI.PhotosPicker`, and camera capture (`UIImagePickerController` where camera is available) work cleanly across iPhone, iPad, and Mac — [source: `apps/ios/project.yml`] (confidence: high).

## Evidence Against the Idea

- **Scope bundling risk**: Combining four distinct capabilities (Home feed + due dates, Markdown CRM + hashtags, bottom TabView shell, and camera/photo attachments + binary peer sync) into one monolithic spec/release risks ballooning scope, complicating testing, and delaying usable value — [source: `crates/notes-peer/src/workspace_path.rs`, ASSUMPTION] (confidence: high).
- **Photo sync complexity**: Binary media sync over Iroh/Loro is fundamentally different from UTF-8 Markdown CRDT sync (size limits, compression, thumbnailing, lazy download, offline storage quotas). Treating photos as an afterthought inside the CRM/Home spec could stall the entire release — [source: `crates/notes-peer/src/workspace.rs`] (confidence: high).
- **Due-date syntax fragility**: If due-date parsing is too rigid, hand-edited Markdown won't show up on Home; if too loose, ordinary dates in prose (birthdays, historical notes) will pollute the "due within 7 days" feed — [source: ASSUMPTION] (confidence: medium).

## Gaps & Open Questions

- [NEEDS CLARIFICATION: Dedicated folder convention for CRM contacts — e.g., `/crm/*.md` vs. `/people/*.md` vs. frontmatter `type: person` anywhere?]
- [NEEDS CLARIFICATION: Due-date syntax for items — e.g., inline `due:2026-12-10` on checklist/bullet items (and optional `due:` in frontmatter), or a specific syntax like `@due(2026-12-10)` / `📅 2026-12-10`?]
- [NEEDS CLARIFICATION: Photo storage & sync expectation — store compressed JPEGs in an `attachments/` folder inside the workspace and sync them over Iroh peers, or start local/folder-backed first?]
- [NEEDS CLARIFICATION: Should we sequence this as two focused specs (1: App Shell + Home Feed + Markdown CRM; 2: Photo Capture, Inline Rendering & Media Sync) or deliver all four together in one milestone?]

## Sources

- Repository files (local read-only): `.specify/memory/constitution.md`, `apps/ios/HouseholdNotes/NoteDocument.swift`, `apps/ios/HouseholdNotes/NotesFolder.swift`, `apps/ios/HouseholdNotes/NoteMarkdown.swift`, `apps/ios/HouseholdNotes/WorkspaceViews.swift`, `crates/notes-peer/src/workspace.rs`, `crates/notes-peer/src/workspace_path.rs`
