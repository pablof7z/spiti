# Feature Specification: Universal Attachments

**Feature Branch**: `053-universal-attachments`

**Created**: 2026-12-17

**Status**: Draft

**Input**: Universal Attachments Architecture — companion-directory placement (`path1/image.jpg`), disk-backed peer-to-peer blob streaming without binary CRDT storage or arbitrary size caps, inline image & audio/voice-note rendering, generic OS-opened file chips for all other file types, full draft/move/rename/delete lifecycle, and iOS 26 / Mac Catalyst / Android parity.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Attach Any File in the Note's Companion Folder (Priority: P1)

A household member drops, pastes, or picks any file (photo, PDF, archive, spreadsheet, audio clip) onto a note such as `/trips/athens` (or root `/`). The file is stored as a plain file in that note's companion directory (`trips/athens/boarding-pass.pdf`, or `boarding-pass.pdf` at root) preserving the original filename, disambiguating with `-2`, `-3`, ... only when a different file already occupies that name, and reusing the existing file when the bytes are identical. A standard relative Markdown link (`![label](relative/path)`, angle-bracketed when paths contain spaces or parentheses) is inserted into the note.

**Why this priority**: Companion-directory placement and standard Markdown links are the foundation of readable, portable, human-owned workspaces without an `assets/` dumping ground or random UUID filenames.

**Independent Test**: Attach a photo, a PDF with spaces and parentheses in its name (`Q3 Report (Final).pdf`), and a duplicate copy to a note at `/trips/athens` and a note at `/`. Verify exact disk paths, deduplication on identical bytes, `-2` disambiguation on different bytes, and valid relative Markdown syntax.

**Acceptance Scenarios**:

1. **Given** an existing note at `/trips/athens`, **When** the user attaches `boarding-pass.pdf`, **Then** the file is stored at `trips/athens/boarding-pass.pdf` and the note contains `![boarding-pass.pdf](trips/athens/boarding-pass.pdf)` (or `![boarding-pass.pdf](boarding-pass.pdf)` if `/trips/athens` is backed by a folder README).
2. **Given** an existing note at root `/`, **When** the user attaches `receipt.jpg`, **Then** the file is stored at `receipt.jpg` and referenced as `![receipt.jpg](receipt.jpg)`.
3. **Given** `trips/athens/photo.jpg` already exists, **When** the user attaches another file named `photo.jpg` with identical content, **Then** the existing file is reused without creating a duplicate; **When** the content differs, **Then** the new file is saved as `trips/athens/photo-2.jpg`.
4. **Given** a file named `Q3 Report (Final).pdf`, **When** the user attaches it to `/trips/athens`, **Then** the Markdown target is angle-bracketed (`![Q3 Report (Final).pdf](<trips/athens/Q3 Report (Final).pdf>)`) and parses back as an attachment block rather than raw prose.
5. **Given** a file whose original OS filename contains characters unsafe for cross-platform paths (e.g. `?`, `:`, leading `.`, trailing space), **When** attached, **Then** the filename is deterministically sanitized while preserving its readable stem and extension.
6. **Given** an uncommitted new-note draft, **When** the user drops, pastes, picks, or records an attachment onto it, **Then** the draft is materialized to its real note path first (or moved atomically on commit) so the attachment lands in the committed note's companion directory, never under a temporary `__draft__/` or wrong fallback folder.

---

### User Story 2 - Peer-to-Peer Streaming Sync Without Size Caps or Memory Bloat (Priority: P1)

A household member attaches a large file (for example, a 50 MB video or 20 MB archive) on one device. The workspace catalog syncs only tiny metadata (path, content digest, byte length) while the raw bytes remain plain files on disk and stream disk-to-disk to other household devices on demand without blocking note edits, without inflating note history, and without loading entire files into memory.

**Why this priority**: Storing binary files inside collaborative document history caused an artificial 6 MiB cap, bloated history, and loaded every attachment into memory on startup.

**Independent Test**: Attach a 15 MB binary file on Peer A, verify Peer B receives the catalog entry immediately without blocking text edits, streams the file to disk verified by content digest, and opens it while memory usage remains bounded.

**Acceptance Scenarios**:

1. **Given** two connected household peers, **When** Peer A attaches a file larger than 6 MiB, **Then** the attachment succeeds without size rejection and Peer B downloads the verified bytes to disk while text sync continues uninterrupted.
2. **Given** a workspace with many attachments on disk, **When** a user opens the app or reloads the workspace, **Then** attachment bytes are not eagerly read into memory; only lightweight metadata is loaded.
3. **Given** a workspace containing legacy attachments stored in the old format, **When** the workspace opens after upgrade, **Then** legacy attachments are extracted to disk once, recorded in the new catalog, and the old binary rooms are removed.

---

### User Story 3 - Inline Images, Inline Audio/Voice Notes, and Generic OS-Opened File Chips (Priority: P2)

A household member views and edits a note containing photos, recorded voice notes or audio files, and other files (PDFs, zips, documents). Images render inline as photos, audio files render with an inline play/pause control and scrubber (pausing automatically when switching notes or backgrounding the app), and every other file type renders as a generic file chip showing its system icon, filename, and size that opens directly in the operating system's viewer.

**Why this priority**: Keeps the app focused and native—rich inline UX only for images and voice notes, delegating PDFs and arbitrary files to the OS viewer.

**Independent Test**: Open a note containing one image, one `.m4a` voice note, and one `.pdf` file on iOS, Mac Catalyst, and Android. Verify inline image display, inline audio playback with scrub/pause on note switch, and OS preview opening for the PDF chip and plain `[label](path)` links.

**Acceptance Scenarios**:

1. **Given** a note containing `![photo](path1/photo.jpg)`, `![Voice note](path1/voice.m4a)`, and `![Invoice](path1/invoice.pdf)`, **When** viewed in the editor, **Then** the photo renders inline, the audio renders an inline player with play/pause and scrubber, and the PDF renders a file chip with icon, filename, and formatted byte size.
2. **Given** an audio attachment is playing, **When** the user switches to another note or backgrounds the app, **Then** playback pauses automatically.
3. **Given** a generic file chip (PDF, zip, document) or a plain `[Invoice](path1/invoice.pdf)` link in prose, **When** tapped, **Then** the file opens in the OS viewer (QuickLook on Apple devices, system viewer on Android) rather than creating a `.md` note.
4. **Given** the note toolbar attach menu, **When** the user selects Photo Library, Take Photo (on camera-capable devices), Record Voice Note, or Choose File, **Then** the resulting media or file is saved into the note's companion directory and inserted into the note.

---

### User Story 4 - Drag-and-Drop, Paste, and Full Note Lifecycle (Move, Rename, Delete) (Priority: P2)

A household member drags or pastes files from the OS onto a note, and later moves, renames, or deletes notes. Dragging/pasting supported files attaches the actual file (never a desktop file icon), cleanly rejects `.md` files and directories, and moving or renaming a note moves its companion-directory attachments and rewrites all relative links (both `![...]` and `[...]`, including angle-bracketed paths) across the workspace.

**Why this priority**: Attachments must stay coherent with the workspace tree as users reorganize notes and use native drag/paste workflows on Mac, iPad, iPhone, and Android.

**Independent Test**: Copy a PDF and a `.md` file from Finder on Mac Catalyst and paste into a note; verify the PDF attaches and the `.md` file is rejected without pasting its icon. Then move the note to another folder and verify its companion-dir attachments move with it and all relative links update cleanly.

**Acceptance Scenarios**:

1. **Given** a user copies or drags a PDF/audio/image file from Finder on Mac Catalyst, **When** pasted or dropped into a note, **Then** the actual file bytes are attached (never the Finder preview icon).
2. **Given** a user copies or drags a `.md` file or folder from Finder, **When** pasted or dropped into a note, **Then** it is cleanly rejected without inserting a Finder icon or corrupting the note.
3. **Given** a note at `/path1` with `path1/photo (1).jpg` and another note linking to `[photo](<path1/photo (1).jpg>)`, **When** `/path1` is moved to `/archive/path1`, **Then** `path1/photo (1).jpg` moves to `archive/path1/photo (1).jpg` and all `![...]` and `[...]` links across the workspace rewrite accurately without appending `.md` or truncating at `)`.
4. **Given** a note with companion-directory attachments not referenced by any other note, **When** the note is deleted, **Then** its unreferenced companion-directory attachments are tombstoned/cleaned up rather than orphaned indefinitely.

---

### Edge Cases

- **Coexisting `<dir>.md` and `<dir>/README.md`**: Companion directories follow `LogicalPathInfo.companion_dir` (`path1` for `path1.md`, `path1/README` for coexisting `path1/README.md`).
- **Emoji or text `icon:` frontmatter**: Removing image-extension restrictions from generic asset link resolution must NOT misinterpret emoji/symbol `icon:` values (e.g. `icon: 🚀`) as attachment paths.
- **Dropping a file literally named `icon.png`**: Must not unintentionally hijack a folder's sidebar icon unless explicitly configured or disambiguated.
- **Offline peer / missing local blob**: When a catalog entry exists on a peer whose local bytes have not finished downloading yet, the attachment renders a clear unavailable/downloading state and fetches on demand when a peer holding the blob connects.
- **Interrupted blob transfer or corrupt bytes**: Transfers write to a staging file, verify the full BLAKE3 digest before moving into place, and discard corrupt partial transfers cleanly.
- **Microphone permission denied**: Recording a voice note prompts for microphone permission and shows a clear non-crashing message if denied.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: System MUST store every attachment as a plain file in the target note's companion directory (`LogicalPathInfo.companion_dir`; workspace root for `/`), preserving the original sanitized filename and disambiguating (`-2`, `-3`, ...) only on byte-different collisions while reusing identical `(path, digest)` entries.
- **FR-002**: System MUST NOT store attachment binary bytes in collaborative document rooms or SQLite checkpoints; the shared catalog MUST store only lightweight metadata (`path`, `blake3_hash`, `byte_len`, tombstone state).
- **FR-003**: System MUST stream attachment bytes disk-to-disk between peers over a dedicated blob transfer channel with BLAKE3 verification, no arbitrary file-size cap, and no blocking of text note synchronization.
- **FR-004**: System MUST perform a one-time migration of existing legacy binary asset rooms to disk-backed blobs and catalog metadata, removing legacy rooms after migration.
- **FR-005**: System MUST expose metadata- and file-path-based attachment operations to clients and MUST NOT eagerly load all attachment bytes into memory on workspace open or reload.
- **FR-006**: System MUST parse, render, and serialize standard Markdown `![label](relative/path)` links—including angle-bracketed `![label](<path>)` when paths contain whitespace or parentheses—across iOS, Mac Catalyst, and Android.
- **FR-007**: System MUST classify attachments into exactly three display kinds: inline image, inline audio player (play/pause + scrubber, auto-pausing on note switch or app background), and generic OS-opened file chip (icon + filename + size).
- **FR-008**: System MUST resolve plain `[label](path)` links against the live attachment catalog before falling back to note resolution, opening matching attachments in the OS viewer and preserving their paths during link rewrites without appending `.md`.
- **FR-009**: System MUST provide a native Attach menu offering Photo Library, Take Photo (where camera hardware exists), Record Voice Note (AAC `.m4a`), and Choose File on iOS, Mac Catalyst, and Android.
- **FR-010**: System MUST accept drag-and-drop and pasteboard attachments for images, audio, PDFs, movies, archives, and local file URLs while prioritizing local file URLs over preview images and cleanly rejecting `.md` files and directories without falling through to desktop icons.
- **FR-011**: System MUST materialize uncommitted draft notes before computing companion-directory placement (or atomically relocate staged draft attachments on commit) on both iOS and Android.
- **FR-012**: System MUST move companion-directory attachments atomically with moved/renamed notes, check asset paths during move collision resolution, rewrite all relative attachment links across the workspace, and tombstone unreferenced companion-directory attachments when a note is deleted.

### Key Entities

- **AttachmentCatalogEntry**: Lightweight synced metadata record mapping a normalized relative workspace asset path to its content digest (BLAKE3), byte length, and live/tombstoned state.
- **LocalBlobFile**: Plain binary file stored on disk (workspace mirror folder or mobile app storage) whose contents match a catalog entry's BLAKE3 digest.
- **AttachmentKind**: Display classification with exactly three values: `image`, `audio`, and `file`.
- **AttachmentBlock**: Editor block representing a standalone `![label](target)` Markdown attachment line, preserving label, target, and angle-bracket formatting when needed.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: Attaching any file (image, audio, PDF, archive, >10 MiB binary) to any note places it at the exact companion-directory path with zero `assets/` prefix and zero random UUID filenames.
- **SC-002**: A 15+ MiB attachment transfers end-to-end between two peers with verified BLAKE3 integrity while concurrent note text edits sync in under 1 second.
- **SC-003**: Workspace startup and reload memory usage does not scale linearly with total attachment byte volume (0 raw attachment bytes eagerly cached in store memory on reload).
- **SC-004**: 100% of filenames with spaces, parentheses, Unicode diacritics, or OS-unsafe characters round-trip through Markdown parsing, editor rendering, and note moves without corruption.
- **SC-005**: Inline image, inline audio playback, generic OS-opened file chip, voice-note recording, and note move/delete lifecycle work consistently across iOS, Mac Catalyst, and Android, verified by automated tests and guardrails.

## Assumptions

- Existing household peer transport (`iroh` QUIC endpoint and peer discovery) is reused by adding a dedicated blob transfer ALPN rather than introducing a separate server or external storage service.
- Voice notes are recorded in AAC `.m4a` format, which plays natively on iOS, Mac Catalyst, and Android without third-party codecs.
- Folder-backed desktop/daemon workspaces store attachment bytes directly at their relative paths in the workspace folder mirror; mobile clients store blobs in app-private storage exposed to OS viewers via local file URLs (iOS/Mac) and `FileProvider` (Android).
- No in-app PDF viewer or video player is built; PDFs, videos, archives, and all non-image/non-audio files open via the OS viewer.
