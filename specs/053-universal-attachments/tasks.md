---

description: "Actionable, dependency-ordered tasks for Universal Attachments"
---

# Tasks: Universal Attachments

**Input**: Design documents from `/specs/053-universal-attachments/`
**Prerequisites**: `plan.md`, `spec.md`, `research.md`, `data-model.md`, `contracts/blob-protocol-and-ffi.md`, `quickstart.md`

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependencies)
- **[Story]**: User story label (`[US1]`, `[US2]`, `[US3]`, `[US4]`)
- Exact file paths included in every task

---

## Phase 1: Setup (Platform Permissions & Build Config)

- [X] T001 [P] Add `NSMicrophoneUsageDescription` to `apps/ios/project.yml` and `com.apple.security.device.audio-input` to `apps/ios/SpitiMacCatalyst.entitlements`
- [X] T002 [P] Add `android.permission.RECORD_AUDIO` to `apps/android/app/src/main/AndroidManifest.xml` and `<files-path name="attachments" path="attachments/" />` to `apps/android/app/src/main/res/xml/file_paths.xml`

---

## Phase 2: Foundational (Rust Core Primitives, Disk Blobs, QUIC Sync & UniFFI)

**Purpose**: Core Rust storage, catalog, QUIC blob protocol, unified link resolution, transactional workspace ops, and file-path FFI. Blocks all client UI stories.

- [X] T003 Implement `AttachmentKind` (`data-model.md` `AttachmentKind`) and `propose_asset_path` (sanitizing `data-model.md` `AssetCatalogEntry.path` constraints, NFC normalization, BLAKE3 dedup, `-2` collision suffixes) in `crates/notes-peer/src/workspace_path.rs`
- [X] T004 Upgrade `AssetsCatalog` in `crates/notes-peer/src/workspace.rs` to single-schema metadata-only storage (`data-model.md` `AssetCatalogEntry.id`, `AssetCatalogEntry.path`, `AssetCatalogEntry.blake3_hash`, `AssetCatalogEntry.byte_len`, `AssetCatalogEntry.tombstoned`)
- [X] T005 Update `crates/notes-peer/src/markdown.rs` (`MarkdownRoot`): delete `MAX_ASSET_BYTES`, `validate_writable_asset`, `read_bytes`, `project_bytes`; add streaming `openat` + staging-dotfile asset hashing, projection, and unmodified-removal methods
- [X] T006 Implement `crates/notes-peer/src/blobs.rs` (`data-model.md` `LocalBlobStore`, streaming BLAKE3 ingest/verify, `BLOB_ALPN` framed stream server/client per `contracts/blob-protocol-and-ffi.md`, and one-time open-time `migrate_checkpoint_store_if_needed` extracting legacy `asset/{uuid}` rooms and deleting them)
- [X] T007 Add `BLOB_ALPN = b"household/notes/blobs/1"` and multi-ALPN endpoint binding in `crates/notes-peer/src/transport.rs`, dispatch `ALPN` vs `BLOB_ALPN` with group-member auth at `endpoint.accept()` in `crates/notes-peer/src/group_mobile.rs`, remove `asset/{id}` room sync/auth, and trigger background/on-demand blob fetches
- [X] T008 Update `crates/notes-peer/src/folder.rs` to project disk-backed blobs via `MarkdownRoot` streaming methods and delete all `asset/{id}` Loro room projection logic
- [X] T009 Implement angle-bracket Markdown destination parsing/formatting (`parse_standalone_attachment_line`, `format_markdown_destination`) and unified `PathResolver::resolve_workspace_link` (`External | Attachment | Note`), deleting `resolve_markdown_link`, in `crates/notes-peer/src/logical_path.rs`
- [X] T010 Lift `apps/backend/src/link_rewrite.rs` into `crates/notes-peer/src/link_rewrite.rs` (delete `apps/backend/src/link_rewrite.rs`), extending it for companion-dir asset moves and angle-bracketed destinations; implement `move_note_tree`, `delete_notes_with_assets`, and `folder_icon_assets` in `crates/notes-peer/src/workspace_ops.rs`
- [X] T011 Update `crates/notes-peer/src/ffi.rs` and `crates/notes-peer/src/lib.rs`: delete `PeerAsset`, `assets()`, `read_asset()`, `save_asset()`, and `resolve_markdown_link`; export `PeerAssetMeta` (`data-model.md` `PeerAssetMeta`), `PeerAttachmentKind`, `ResolvedWorkspaceLink`, `list_assets`, `import_asset_from_file`, `local_asset_path`, `move_note_tree`, `delete_notes_with_assets`, `folder_icon_assets`, `resolve_workspace_link`, `parse_standalone_attachment_line`, `classify_attachment_kind`, `propose_asset_path`, `format_markdown_destination`, and `hash_file_blake3`
- [X] T012 Migrate `apps/backend/src/tree_edit.rs`, `apps/backend/src/write_tx.rs`, `apps/backend/src/outline.rs`, and `apps/backend/src/cli_path.rs` onto `crates/notes-peer` (`workspace_ops`, `blobs`, `propose_asset_path`, `resolve_workspace_link`), removing hardcoded `"assets/{}.{ext}"` and deleted byte-loading calls
- [X] T013 Add host Rust unit and two-peer QUIC integration tests (sanitization/dedup/collision, one-time migration, >10 MiB streaming blob transfer alongside concurrent note sync, atomic move/delete + link rewrite, folder icon resolution) and verify `tools/bazelw test //...` and `tools/bazelw build --config=fmt-check //...` pass

**Checkpoint**: Host Rust + backend CLI/daemon fully green with zero legacy binary Loro rooms or byte FFI APIs.

---

## Phase 3: User Story 1 & 2 - Client Store, UniFFI Bindings & Companion-Dir Placement (Priority: P1) 🎯 MVP

**Goal**: Rebuild Swift UniFFI bindings, eliminate eager RAM byte caches on iOS & Android, migrate all link/icon callers to Rust primitives, and wire companion-directory placement + draft materialization.

**Independent Test**: Attach a photo and a PDF with spaces/parens (`Q3 Report (Final).pdf`) to `/path1`, `/`, and an uncommitted draft; verify exact companion-dir paths, zero `cachedAssets` RAM maps, and valid angle-bracketed Markdown.

- [X] T014 [US1] Rebuild iOS/Mac Catalyst `NotesPeer` UniFFI bindings via `apps/ios/scripts/build-notes-peer.sh`
- [X] T015 [US1] Update `apps/ios/Spiti/WorkspacePath.swift`: delete `resolveAssetLink`, `resolveMarkdownLink`, `rewriteRelativeLinks`, `assetsDirectory`, `supportedImageExtensions`, `isSupportedImagePath`; expose `LogicalPathCatalog.resolveWorkspaceLink` and Rust destination formatting helpers
- [X] T016 [US2] Update `apps/ios/Spiti/WorkspaceStore.swift`: delete `cachedAssets: [String: Data]`, store lightweight `PeerAssetMeta` metadata + local file URLs via `list_assets` / `local_asset_path` / `import_asset_from_file`, delegate `moveNode`/`softDelete` to Rust `move_note_tree`/`delete_notes_with_assets`, and consume Rust `folder_icon_assets` + `classify_attachment_kind`
- [X] T017 [US1] Migrate all iOS/Mac link & icon consumers (`apps/ios/Spiti/WorkspaceSidebarTree.swift`, `apps/ios/Spiti/WorkspaceSplitView.swift`, `apps/ios/Spiti/MarkdownBlocks.swift`, `apps/ios/Spiti/MarkdownBlockRenderer.swift`, `apps/ios/Spiti/ViewEvaluator.swift`, `apps/ios/Spiti/WorkspaceSearchIndex.swift`, `apps/ios/Spiti/TodosModel.swift`, `apps/ios/Spiti/KanbanCardView.swift`, `apps/ios/Spiti/SegmentedEditorSession.swift`) to `resolveWorkspaceLink` and `classifyAttachmentKind`
- [X] T018 [US1] Generalize `SegmentedBlock.image` -> `SegmentedBlock.attachment(id:label:target:)` (`data-model.md` `SegmentedBlock.attachment`) using Rust's `parse_standalone_attachment_line` and `format_markdown_destination` in `apps/ios/Spiti/SegmentedDocumentCodec.swift`

---

## Phase 4: User Story 3 & 4 - iOS 26 & Mac Catalyst Native UI, Audio, QuickLook, Drop & Paste (Priority: P2)

**Goal**: Deliver inline image, inline audio player + voice-note recorder sheet, generic file chip + QuickLook preview, downloading `ProgressView`, native Attach `Menu`, universal drop/pasteboard with Finder `.md`/directory short-circuit, and draft materialization across all entry points.

**Independent Test**: Mount every new UI surface in `AttachmentUIHierarchyTests.swift` and run full Mac Catalyst `SpitiTests` + `check-ios-guardrails.py`.

- [X] T019 [P] [US3] Create `apps/ios/Spiti/QuickLookPreview.swift` (`QLPreviewController` via `UIViewControllerRepresentable`)
- [X] T020 [P] [US3] Create `apps/ios/Spiti/AudioPlaybackCoordinator.swift` (`AVAudioPlayer` with auto-pause on note switch / `scenePhase` background, plus `AVAudioRecorder` outputting AAC `.m4a` to a temp file)
- [X] T021 [US4] Update `apps/ios/Spiti/WorkspaceMedia.swift` and `apps/ios/Spiti/SegmentedProseTextView.swift` for universal drop & pasteboard (`[.fileURL, .image, .audio, .pdf, .movie, .archive]`), checking local `pasteboard.urls` before `pasteboard.image`, short-circuiting `.md` and directories cleanly without falling through to Finder icons, and staging clipboard images to temp files for `import_asset_from_file`
- [X] T022 [US3] Update `apps/ios/Spiti/SegmentedNoteEditor.swift`, `apps/ios/Spiti/SegmentedEditorSession.swift`, and `apps/ios/Spiti/WorkspaceViews.swift`: render `.image` inline, `.audio` inline (`InlineAudioAttachmentView` with native `Button` + `Slider`), `.file` generic chip (`FileAttachmentChipView` opening `QuickLookPreview`), downloading state (`AttachmentDownloadingView` with `ProgressView`), native Attach `Menu` (`Label("Attach", systemImage: "paperclip")`), `VoiceNoteRecorderSheet` (`.sheet` + `NavigationStack` + `.toolbar`), native `.alert` for mic-denied/rejected-file feedback, draft-commit before placement on all entry points, and asset-first plain `[label](path)` link tap opening `QuickLookPreview`
- [X] T023 [US3] Regenerate `apps/ios/Spiti.xcodeproj` via `xcodegen generate --spec apps/ios/project.yml`, add unit & runtime UIKit hierarchy tests in `apps/ios/SpitiTests/AttachmentUIHierarchyTests.swift` and update existing tests in `apps/ios/SpitiTests/`, then verify `python3 apps/ios/scripts/check-ios-guardrails.py` and `tools/xcode-verify` pass

---

## Phase 5: Android Parity (Priority: P2)

**Goal**: Match companion-directory placement, file-path store without RAM byte maps, Rust-backed link/icon/move/delete primitives, inline image/audio + generic `ACTION_VIEW` file chip, Attach menu (including voice notes), and draft materialization on Android.

**Independent Test**: `python3 apps/android/scripts/check-android-guardrails.py` passes locally and Android unit tests pass on M1 after rebuilding Kotlin bindings.

- [X] T024 [P] [US1] Delete `resolveAssetLink`, `rewriteRelativeLinks`, `ASSETS_DIRECTORY`, `SUPPORTED_IMAGE_EXTENSIONS`, `isSupportedImagePath` from `apps/android/core-domain/src/main/kotlin/io/f7z/spiti/domain/workspace/WorkspacePath.kt` and delete `MarkdownPathUtil.resolveLink` from `apps/android/core-domain/src/main/kotlin/io/f7z/spiti/domain/markdown/SegmentedDocumentCodec.kt`, generalizing `SegmentedBlock` to attachment blocks using an injected `AttachmentLinkCodec` interface
- [X] T025 [US2] Update `apps/android/app/src/main/kotlin/io/f7z/spiti/state/WorkspaceStore.kt`: delete `cachedAssets: ConcurrentHashMap<String, ByteArray>`, store `PeerAssetMeta` + local file paths via Rust UniFFI (`listAssets`, `importAssetFromFile`, `localAssetPath`, `moveNoteTree`, `deleteNotesWithAssets`, `folderIconAssets`, `resolveWorkspaceLink`, `classifyAttachmentKind`), and wire `AttachmentLinkCodec`
- [X] T026 [US3] Update `apps/android/app/src/main/kotlin/io/f7z/spiti/ui/editor/MediaAttachments.kt`, `SegmentedNoteEditorScreen.kt`, `WorkspaceShellScreen.kt`, `ContactDetailScreen.kt`, `SearchAndQuickOpenScreen.kt`, `LinkedNoteRows.kt`, and `KanbanScreen.kt` for companion-dir placement, draft materialization, Attach menu (Photo, Camera, Voice Note via `MediaRecorder` `.m4a`, Choose File via `OpenDocument`), inline audio player (`MediaPlayer`), generic file chip (`FileProvider` + `ACTION_VIEW`), and Rust-backed link/icon resolution
- [X] T027 [US4] Run `python3 apps/android/scripts/check-android-guardrails.py` locally and verify zero guardrail violations

---

## Phase 6: Polish, Cross-Cutting Verification & Delivery

- [X] T028 Run full host Rust test + format checks (`tools/bazelw test //...`, `tools/bazelw build --config=fmt-check //...`), iOS guardrails, Mac Catalyst `tools/xcode-verify` suite, and Android guardrails
- [X] T029 Execute mandatory `after_implement` Spec Kit hooks (`speckit.architecture-audit.review`, `speckit.native-ui-audit.review`, `speckit.maintain-verification`, `speckit.ship-verify`) and update `/projects/spiti/work/universal-attachments` in Spiti+
