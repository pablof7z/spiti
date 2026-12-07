# Concept: Home Feed, Markdown CRM, Bottom Tab Bar, and Photo Attachments

- **Slug**: home-feed-crm-and-photos
- **Created**: 2026-12-07
- **Recommended option**: Option A — Two-Phase Delivery (Phase 1: Tab Shell, Home Feed & Markdown CRM; Phase 2: Photo Capture, Inline Rendering & Peer Media Sync)

## Options

### Option A — Two-Phase Delivery (Markdown Core First, Then Photos + Media Sync)
- **Sketch**: Ship in two fast, clean milestones that never block each other. **Phase 1** introduces the native bottom tab bar (`Home`, `Notes` → `/README.md`, `People`/CRM), puts Settings and Search on Home, builds the Home feed (recently modified files + items due within 7 days), and adds the Markdown-based People CRM (one `.md` file per person in a dedicated folder like `/people/`, with frontmatter key/value fields like `phone`, full Markdown notes editor, and `#hashtag` filtering). **Phase 2** adds camera + photo library capture, saves compressed images cleanly in the workspace (`attachments/`), renders inline Markdown images inside the single-`UITextView` editor, and extends `NotesPeer` with binary blob sync so photos appear on all household devices.
- **Appetite**: medium (Phase 1: ~1 week; Phase 2: ~1–2 weeks)
- **Trade-offs**: Delivers Home, Tab Bar, Due Dates, and Markdown CRM immediately on top of the existing `.md`-only sync engine without stalling on binary media sync; photos arrive cleanly in Phase 2 with proper cross-device sync instead of being hacked into text sync or broken across peers.
- **Rabbit holes**: Over-engineering natural-language date parsing on Home; building custom CRM field schemas instead of flexible frontmatter key/values; syncing uncompressed multi-megabyte RAW/HEIC images over peer transport.

### Option B — Single Combined Release with Folder-Only Photos First
- **Sketch**: Build the bottom tab bar, Home feed (recent edits + 7-day due items), Markdown People CRM, and camera/photo insertion all in one milestone — storing inserted images in an `attachments/` folder inside the notes directory so they work immediately on-device and via external synced folders (iCloud Drive / local folder), deferring Iroh peer-to-peer binary blob sync to a follow-up.
- **Appetite**: medium (~1.5–2 weeks)
- **Trade-offs**: Gets all four requested features into Pablo's hands in one pass (including taking/inserting photos right away), but photos inserted on one iPhone won't appear on another peer-synced iPhone until peer binary sync is added later (unless using a shared folder).
- **Rabbit holes**: User confusion when a note synced via Iroh shows a broken image placeholder on a second device; combining four large UI/data changes into one testing surface.

## Recommendation

Recommend **Option A** (Two-Phase Delivery) — or **Option B** only if Pablo wants local/folder photo insertion right away and is okay with peer-to-peer photo sync landing in a follow-up. Phase 1 leverages every piece already working cleanly today (plain `.md` sync, YAML frontmatter editing, single-`UITextView` Markdown editor) with zero transport risk, while Phase 2 gives photo attachments and binary media sync the focused engineering they need.

## Out of Scope (for the recommended option)

- Two-way Apple Contacts synchronization or contact import/export wizards.
- Complex recurrence rules ("every third Tuesday") for due dates in v1 (start with explicit ISO dates `YYYY-MM-DD`).
- Video, audio, or arbitrary file attachments (photos/images only).
- Multi-column Kanban or sales-pipeline CRM stages.

## Assumptions to Validate

- A dedicated folder (e.g. `/people/` or `/crm/`) is the cleanest, most portable way to separate CRM people from general notes while keeping everything plain Markdown.
- Explicit ISO date tags (e.g. `due:2026-12-10` inline on a task or `due: 2026-12-10` in frontmatter) give reliable, zero-false-positive 7-day due-date detection.
- Inline `#hashtags` in a contact's Markdown body (and/or `tags:` frontmatter) cover categorization cleanly without introducing a separate database.
- Peer-synced modified timestamps can be tracked cleanly so Home's "recently modified" feed matches across iPhone and Mac.
