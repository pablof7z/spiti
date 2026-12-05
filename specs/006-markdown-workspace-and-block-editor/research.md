# Research & Architectural Decisions: Markdown Workspace, Loro Sync & Block Editor

**Feature**: `specs/006-markdown-workspace-and-block-editor`  
**Date**: 2026-12-06

## 1. Real Markdown Files on Disk + Loro CRDT Bridge

- **Decision**: Keep plain UTF-8 `.md` files inside `--notes-dir` (defaulting to `<state-dir>/notes`) as the human-readable source of truth, paired with a hidden sidecar directory `<state-dir>/loro/` storing each file's binary `LoroDoc` snapshot (`<sha256-of-path>.loro`) and sync metadata (last written SHA-256 hash + mtime).
- **Rationale**:
  - Any external editor (Obsidian, VS Code, vim, scripts, agents) reads and writes ordinary `.md` files without touching binary CRDT internals.
  - **App → Disk**: When a client sends Loro updates (`POST /v2/workspace/sync` or live WS frame), the server imports the binary update into the file's `LoroDoc`, exports the resulting UTF-8 text from `doc.getText("content")`, atomically writes `<path>.tmp` → `<path>` (updating the sidecar hash/mtime first to suppress watcher echo), and broadcasts the Loro update to connected peers.
  - **Disk → App (External edits)**: A filesystem watcher (`fs.watch` recursive + debounced reconciliation + on-sync stat sweep) detects modified/created/deleted `.md` files, compares SHA-256 against the last exported hash, and diffs external text into the file's `LoroDoc` using Loro's built-in Myers-diff `text.update(diskText)`. That produces minimal Loro operations that merge cleanly with any in-flight mobile edits instead of clobbering them!
- **Alternatives considered**:
  - *SQLite-only with manual 3-way merge*: Rejected — traps notes inside a database and forces manual conflict reviews.
  - *Symlinking `project1/README.md` → `project1.md`*: Rejected — breaks relative links depending on opened path and causes duplicate indexing in Obsidian, Git, and folder-sync tools.

## 2. Sub-Note Path Convention (Option A — No Moves, No Symlinks)

- **Decision**:
  - From any `README.md` (e.g., `/README.md` or `/trips/README.md`), drilling into `* project1` lazily creates a sibling file `project1.md` (or `trips/project1.md`) and promotes the bullet to `* [project1](project1.md)`.
  - From a leaf file `project1.md`, drilling into `* budget` lazily creates `project1/budget.md` and promotes the bullet to `* [budget](project1/budget.md)` **without moving or symlinking `project1.md`**.
  - When rendering `project1.md`, its unlinked-children directory is `project1/` (if that directory exists). When rendering `README.md` (root `/` or `trips/README.md`), its unlinked-siblings directory is the containing directory (`/` or `trips/`).
- **Rationale**: Zero file moves, zero cross-workspace link rewrites, zero broken Obsidian/Git relative links, and zero empty directories for leaf notes like `shampoo.md`.

## 3. Loro Bindings on Backend (`loro-crdt`) and iOS (`loro-swift`)

- **Decision**:
  - Backend (`apps/backend/`): `loro-crdt` npm package (`LoroDoc`, `LoroText.update`, `export({ mode: 'snapshot' | 'update', from })`, `import`, `oplogVersion` / `version`).
  - iOS (`apps/ios/project.yml`): `loro-swift` Swift Package (`https://github.com/loro-dev/loro-swift.git`, product `Loro`), providing `LoroDoc`, `LoroText`, `VersionVector`, `export(mode:)`, `import(_:)`.
  - Keep existing `apps/backend/src/db.ts` SQLite strictly for installation auth (`installation`), household roster (`household_member`, `installation_member`), and invites; retire SQLite note bodies into real `.md` files (with automatic one-time migration of any existing legacy SQLite notes into `<notes-dir>/` on startup!).
- **Rationale**: Official first-party Rust CRDT bindings on both server and iOS share the exact binary wire format; zero custom CRDT or manual conflict-merge code needed.

## 4. Block-Based Native iOS Editor (`UICollectionView` + Compositional List Layout)

- **Decision**: Replace the monolithic `CollaborativeNoteEditor` text view with a UIKit `UICollectionView` configured with `UICollectionLayoutListConfiguration` (wrapped cleanly for SwiftUI via `UIViewControllerRepresentable` / `UIViewRepresentable`) rendering lossless parsed `MarkdownBlock` items:
  - `.heading(level, range, text)` — auto-sizing inline `UITextView` cell (bold title/heading typography).
  - `.paragraph(range, text)` — auto-sizing inline `UITextView` cell (supports inline `**bold**`, `*italic*`, `` `code` ``, `@mentions`, and tappable Markdown links).
  - `.bullet(indentLevel, range, label, linkTarget?)` — native list cell with crisp bullet indicator, subtle trailing `>` chevron when linked, trailing swipe action ("Open note" / "Edit label"), tap-to-navigate when linked, tap-to-edit when unlinked.
  - `.checklist(checked, indentLevel, range, label, linkTarget?)` — native list cell with optically aligned 44×44pt checkbox button, leading swipe action ("Done" / "Undo"), trailing swipe action ("Open note" / "Edit label"), 1-tap toggle when unlinked (when not editing text), independent toggle vs. navigate when linked, dimmed/strikethrough styling when checked.
  - `.codeBlock(range, raw)` — preserved verbatim monospaced block so fenced code never gets mangled.
  - Followed by an optional `.unlinkedSection` appendix listing unlinked sibling/child `.md` files & subdirectories as native tappable list cells with `>` chevrons!
- **Rationale**:
  - `UICollectionView` with `UICollectionLayoutListConfiguration` delivers genuine native iOS `leadingSwipeActionsConfigurationProvider` & `trailingSwipeActionsConfigurationProvider`, smooth self-sizing cells (`invalidateIntrinsicContentSize` / batch updates without losing keyboard focus), zero SwiftUI `List`+`TextEditor` focus glitches, and full VoiceOver custom actions.
  - Lossless block parsing (extending `NoteMarkdown`) maps every block to its exact UTF-16 range in the file's `LoroText`, preserving arbitrary Markdown/frontmatter byte-for-byte without `swift-markdown` re-serialization noise.
- **Alternatives considered**:
  - *SwiftUI `List` with nested `TextEditor`*: Rejected — notorious iOS focus jumping, keyboard avoidance glitches, and poor self-sizing reliability.
  - *Single `UITextView` + TextKit 2*: Rejected — custom swipe gestures fight `UITextView` selection/scroll gestures and lack native iOS Mail/Reminders swipe feel.
