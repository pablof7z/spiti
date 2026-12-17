# Implementation Plan: Universal Attachments

**Branch**: `053-universal-attachments` | **Date**: 2026-12-17 | **Spec**: [spec.md](spec.md)
**Input**: Feature specification from `/specs/053-universal-attachments/spec.md`

## Summary

Replace the legacy `assets/<date>-<uuid>.jpg` binary-in-Loro photo system with universal companion-directory attachments (`path1/image.jpg`, root `/` -> `image.jpg`), disk-backed BLAKE3-verified blob storage streamed peer-to-peer over a dedicated `iroh` QUIC ALPN (`b"household/notes/blobs/1"`), a single file-path UniFFI contract (deleting all byte-carrying FFI APIs and RAM caches), Rust-owned transactional move/delete/link-rewrite and `AttachmentKind` primitives, and native iOS 26 / Mac Catalyst / Android UI supporting exactly three display kinds: inline image, inline audio/voice note, and generic OS-opened file chip.

## Technical Context

**Language/Version**: Rust 1.99.1 (`crates/notes-peer`), Swift 5 / iOS 26.0+ & Mac Catalyst (`apps/ios`), Kotlin / Jetpack Compose (`apps/android`)
**Primary Dependencies**: `iroh 1.6.0`, `blake3 1`, `loro 1.20.0`, `rusqlite 0.41`, `tokio 1`, `uniffi 0.32.2`; Apple `QuickLook`, `AVFoundation`, `PhotosUI`, `UniformTypeIdentifiers`; Android `FileProvider`, `MediaRecorder`, `MediaPlayer`, `ActivityResultContracts`
**Storage**: SQLite (`room_checkpoint`) for Loro catalog metadata only (`ASSETS_ROOM` maps `id -> { path, blake3_hash, byte_len }` + `tombstones`); plain files on disk in the workspace mirror folder (desktop/daemon) or app-private blob store (`<state_dir>/blobs/<blake3>` + materialized view paths on mobile)
**Testing**: Host Rust via `tools/bazelw test //...` and `tools/bazelw build --config=fmt-check //...`; iOS unit & runtime UIKit hierarchy tests via `tools/xcode-verify`; guardrails via `python3 apps/ios/scripts/check-ios-guardrails.py` and `python3 apps/android/scripts/check-android-guardrails.py`; Android tests on M1
**Target Platform**: macOS (Mac Catalyst + `spiti` CLI/daemon), iOS 26.0+, Android
**Project Type**: Cross-platform peer-to-peer workspace app (Rust core + SwiftUI/UIKit + Kotlin/Compose)
**Performance Goals**: Zero raw attachment bytes eagerly cached in store RAM on reload; 15+ MiB blob transfer does not block concurrent Loro text sync; O(1) metadata lookup by normalized path
**Constraints**: No new Rust crates required (reuse `iroh 1.6.0`, `blake3`, `tokio::io`); no `Legacy*` runtime dual-path shims; no `#available(iOS ...)` guards; no hand-rolled fake native controls; `Label(_:systemImage:)` in all SwiftUI `.toolbar` buttons/menus
**Scale/Scope**: Uncapped attachment file size; streaming disk-to-disk I/O with atomic temp-file + BLAKE3 verification

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

- **I. Household Control**: Blob requests on `b"household/notes/blobs/1"` verify the remote `EndpointId` belongs to the local group's authorized member device list at the `group_mobile.rs` accept boundary before serving any bytes. Microphone and camera capture use OS permission prompts (`NSMicrophoneUsageDescription`, `com.apple.security.device.audio-input`, Android `RECORD_AUDIO`).
- **II. Privacy by Default**: Blobs stay strictly peer-to-peer within the household group; no external servers, no attachment contents in logs.
- **III. Clear App Ownership**: Rust `crates/notes-peer` is the single owner of `AssetPath` sanitization/proposal, `AttachmentKind` classification, `ASSETS_ROOM` catalog, disk blob storage, QUIC blob streaming, transactional companion-dir note move/delete, and canonical Markdown link resolution/rewriting. iOS and Android own only native capture, inline image/audio rendering, and OS viewer handoff. Markdown files remain plain, readable relative links.
- **IV. Reliable and Reversible Changes**: Blob writes stream to staging dotfiles, verify full BLAKE3 hash before atomic rename, and keep `ASSETS_ROOM` tombstones monotonic. Note moves relocate companion-dir attachments and rewrite relative links atomically in Rust.
- **V. Verification on Real Workflows**: Verified with synthetic data in Rust two-peer QUIC integration tests, iOS/Mac Catalyst unit + UIKit hierarchy tests + guardrails, and Android guardrails/tests.

## Ownership & Single-Boundary Architecture

| Concern | Single Owning Boundary | Rule / No-Duplication Guarantee |
| --- | --- | --- |
| `AssetPath` sanitization, dedup & collision naming (`propose_asset_path`) | `crates/notes-peer/src/workspace_path.rs` | Exported via UniFFI; iOS, Mac, Android, CLI all call it directly. |
| `AttachmentKind` (`image \| audio \| file`) classification | `crates/notes-peer/src/workspace_path.rs` | Returned on `PeerAssetMeta.kind` and via UniFFI `classify_attachment_kind(path)`. Zero duplicate extension lists in Swift or Kotlin. |
| Single streaming file-path FFI ingestion & removal of legacy byte FFI | `crates/notes-peer/src/ffi.rs` | Explicitly delete `assets()`, `read_asset()`, `save_asset()`, and byte-carrying `PeerAsset`. Expose only `list_assets()`, `import_asset_from_file(src_file_path, target_asset_path)`, and `local_asset_path(asset_path)`. In-memory OS captures (e.g. clipboard `UIImage`) write to a temp file and pass through `import_asset_from_file`. |
| One-time migration of pre-existing `asset/{uuid}` binary Loro rooms | `crates/notes-peer/src/blobs.rs::migrate_checkpoint_store_if_needed` | Invoked once at `CheckpointStore` open before `AssetsCatalog::load`. Extracts binary rooms to disk blobs, converts `ASSETS_ROOM` entries to `{ path, blake3_hash, byte_len }`, deletes all `asset/{uuid}` checkpoints. `AssetsCatalog::load` stays strictly single-schema with zero runtime fallback; all `asset/{uuid}` room handling is deleted from `group_mobile.rs`, `folder.rs`, and `ffi.rs`. |
| QUIC `BLOB_ALPN` connection dispatch & auth | `crates/notes-peer/src/group_mobile.rs` (accept loop) -> `crates/notes-peer/src/blobs.rs` (stream handler/client) | `session.rs` remains strictly Loro CRDT room exchange; `group_mobile.rs` dispatches incoming connections by negotiated ALPN (`ALPN` -> `session.rs`, `BLOB_ALPN` -> `blobs.rs`) and triggers background/on-demand blob fetches. |
| Transactional note + companion-dir asset move/delete & cross-workspace link rewrite | `crates/notes-peer/src/workspace_ops.rs` (new) + `crates/notes-peer/src/link_rewrite.rs` (lifted from `apps/backend/src/link_rewrite.rs`) | Lift `apps/backend/src/link_rewrite.rs` into `crates/notes-peer` (extended for companion-dir asset moves & angle-bracket destinations) and delete `apps/backend/src/link_rewrite.rs`. Migrate `apps/backend/src/tree_edit.rs` (`apply_move`, `attach_photo` — deleting hardcoded `"assets/{}.{extension}"`) and `apps/backend/src/write_tx.rs` onto `workspace_ops.rs` + `blobs.rs` in the same wave. Export `move_note_tree` and `delete_notes_with_assets` via UniFFI so iOS, Android, and `apps/backend` CLI/daemon share one implementation. |
| Angle-bracket Markdown link destination parsing & unified link classification (`attachment \| note \| external`) | `crates/notes-peer/src/logical_path.rs` (`PathResolver::resolve_workspace_link`) | Make `resolve_workspace_link` (aware of both live notes and live asset paths) the **single** link-resolution primitive on `PathResolver` / `LogicalPathResolver` / `LogicalPathCatalog` and delete the parallel attachment-blind `resolve_markdown_link` API (note-only callers match the `.note` variant so attachments never fabricate `<asset>.md`). Delete `resolveAssetLink`, `rewriteRelativeLinks`, `assetsDirectory`/`ASSETS_DIRECTORY`, `supportedImageExtensions`/`SUPPORTED_IMAGE_EXTENSIONS`, `isSupportedImagePath`, and Android `MarkdownPathUtil.resolveLink`. Migrate all callers (`WorkspaceSplitView.swift`, `WorkspaceViews.swift`, `WorkspaceSidebarTree.swift`, `SegmentedEditorSession.swift`, `MarkdownBlocks.swift`, `MarkdownBlockRenderer.swift`, `ViewEvaluator.swift`, `WorkspaceSearchIndex.swift`, `TodosModel.swift`, `apps/backend/src/{outline.rs,cli_path.rs}`) onto `resolve_workspace_link`; inject it into Android `core-domain` via a functional interface wired from `apps/android/app`. |
| Note icon & folder `icon.<ext>` resolution | `crates/notes-peer/src/workspace_ops.rs` (`folder_icon_assets` + `resolve_workspace_link` + `classify_attachment_kind == Image`) | Single Rust query resolves directory owning notes via `PathResolver` (whether `<dir>.md` or `<dir>/README.md`), checks body attachment references using Rust's angle-bracket link parser, and returns `dir -> asset_path` over UniFFI. Both `WorkspaceStore.swift` and `WorkspaceStore.kt` consume it directly (zero duplicated scanning or `cachedAssets`). |
| Safe streaming folder-mirror file I/O (uncapped) | `crates/notes-peer/src/markdown.rs` (`MarkdownRoot`) | Delete `MAX_ASSET_BYTES` (6 MiB cap), `validate_writable_asset`, `read_bytes`, and `project_bytes`; replace with streaming file-backed `openat` + staging-dotfile methods (streaming BLAKE3 hash, streaming file-to-mirror projection, streaming `remove_asset_if_unmodified`) shared by `blobs.rs` and `folder.rs`. |

## Project Structure

### Documentation (this feature)

```text
specs/053-universal-attachments/
├── plan.md              # This file
├── research.md          # Phase 0 architectural decisions
├── data-model.md        # Entities, constraints, and state transitions
├── quickstart.md        # End-to-end validation commands
├── contracts/
│   └── blob-protocol-and-ffi.md
└── tasks.md             # Generated by /speckit-tasks
```

### Source Code (repository root)

```text
crates/notes-peer/src/
├── workspace_path.rs    # AssetPath sanitization, propose_asset_path(), AttachmentKind classification
├── workspace.rs         # Single-schema AssetsCatalog (metadata-only: path, blake3_hash, byte_len)
├── markdown.rs          # Delete MAX_ASSET_BYTES/read_bytes/project_bytes/validate_writable_asset; add streaming openat + staging-dotfile asset I/O
├── blobs.rs             # NEW: Disk blob store, streaming BLAKE3 verify, BLOB_ALPN handler/client, one-time open-time migration
├── link_rewrite.rs      # LIFTED from apps/backend/src/link_rewrite.rs (deleted there); extended for companion-dir asset moves & angle-bracket destinations
├── workspace_ops.rs     # NEW: Transactional move_note_tree, delete_notes_with_assets, folder_icon_assets
├── logical_path.rs      # Angle-bracket Markdown destination parser/formatter & single resolve_workspace_link (attachment | note | external); delete resolve_markdown_link
├── transport.rs         # BLOB_ALPN = b"household/notes/blobs/1", multi-ALPN Endpoint binding
├── group_mobile.rs      # Dispatch ALPN vs BLOB_ALPN at endpoint.accept(); remove asset/{id} Loro room sync/auth; trigger blob fetch
├── folder.rs            # Folder mirror projection for disk-backed blobs via MarkdownRoot streaming methods; remove asset/{id} Loro room handling
└── ffi.rs               # Delete legacy assets()/read_asset()/save_asset()/PeerAsset/resolve_markdown_link; export list_assets, import_asset_from_file, local_asset_path, move_note_tree, delete_notes_with_assets, folder_icon_assets, resolve_workspace_link, parse_standalone_attachment_line, classify_attachment_kind, propose_asset_path, format_markdown_destination

apps/backend/src/
├── link_rewrite.rs      # DELETED (lifted into crates/notes-peer/src/link_rewrite.rs)
├── tree_edit.rs         # Route apply_move/delete through crates/notes-peer::workspace_ops; migrate attach_photo to companion-dir propose_asset_path + blobs.rs (delete hardcoded "assets/{}.{ext}")
├── write_tx.rs          # Migrate staged asset commits to streaming disk-backed blobs.rs (delete validate_writable_asset/read_bytes/prepare_asset/project_asset_room calls)
├── outline.rs           # Migrate resolve_markdown_link -> resolve_workspace_link (matching .note)
└── cli_path.rs          # Migrate resolve_markdown_link -> resolve_workspace_link (matching .note)

apps/ios/
├── project.yml                         # Add NSMicrophoneUsageDescription
├── SpitiMacCatalyst.entitlements       # Add com.apple.security.device.audio-input
└── Spiti/
    ├── WorkspacePath.swift             # Delete resolveAssetLink, resolveMarkdownLink, rewriteRelativeLinks, assetsDirectory, supportedImageExtensions, isSupportedImagePath; single LogicalPathCatalog.resolveWorkspaceLink
    ├── WorkspaceMedia.swift            # Universal drop/pasteboard extraction (short-circuit .md/dir, temp-file handoff to import_asset_from_file)
    ├── AudioPlaybackCoordinator.swift  # NEW: AVAudioPlayer + AVAudioRecorder (.m4a), auto-pause on background/note switch
    ├── QuickLookPreview.swift          # NEW: Native QLPreviewController UIViewControllerRepresentable
    ├── SegmentedDocumentCodec.swift    # SegmentedBlock.attachment(id:label:target:), angle-bracket destination parsing & serialization via shared Rust helper
    ├── SegmentedNoteEditor.swift       # Inline image, inline audio bar, generic file chip, downloading ProgressView, Attach Menu, Voice Note .sheet, universal drop
    ├── SegmentedProseTextView.swift    # Universal pasteboard support
    ├── SegmentedEditorSession.swift    # Draft-commit hook before attachment placement; migrate link resolution to resolveWorkspaceLink
    ├── WorkspaceStore.swift            # Delete cachedAssets byte map; metadata + local file URLs; delegate move/delete & folder/note icon resolution to Rust FFI
    ├── WorkspaceSidebarTree.swift      # Consume unified resolveWorkspaceLink (no attachment misclassification)
    ├── WorkspaceViews.swift            # Consume unified resolveWorkspaceLink (QLPreviewController for attachments), draft materialization, Attach Menu + .alert feedback
    ├── WorkspaceSplitView.swift        # Consume unified resolveWorkspaceLink (QLPreviewController for attachments in split panes)
    ├── MarkdownBlocks.swift            # Migrate link resolution to resolveWorkspaceLink (.note)
    ├── MarkdownBlockRenderer.swift     # Migrate link resolution to resolveWorkspaceLink
    ├── ViewEvaluator.swift             # Migrate link resolution to resolveWorkspaceLink (.note)
    ├── WorkspaceSearchIndex.swift      # Migrate link resolution to resolveWorkspaceLink (.note)
    └── TodosModel.swift                # Migrate link resolution to resolveWorkspaceLink (.note)
└── SpitiTests/
    └── AttachmentUIHierarchyTests.swift # NEW: Positive runtime UIKit hierarchy tests for every new iOS/Mac Catalyst UI surface

apps/android/
├── app/src/main/AndroidManifest.xml             # Add RECORD_AUDIO permission
├── app/src/main/res/xml/file_paths.xml          # Expose local attachments/blobs files-path root
├── core-domain/src/main/kotlin/io/f7z/spiti/domain/
│   ├── workspace/WorkspacePath.kt               # Delete resolveAssetLink, rewriteRelativeLinks, ASSETS_DIRECTORY, SUPPORTED_IMAGE_EXTENSIONS, isSupportedImagePath
│   └── markdown/SegmentedDocumentCodec.kt       # Delete MarkdownPathUtil.resolveLink; attachment block & link resolution accept injected Rust-backed functional interface wired from app module
└── app/src/main/kotlin/io/f7z/spiti/
    ├── state/WorkspaceStore.kt                  # Delete cachedAssets ByteArray map; metadata + file paths; thin wrappers over Rust UniFFI (resolve_workspace_link, classify_attachment_kind, folder_icon_assets, move_note_tree, delete_notes_with_assets, import_asset_from_file) and wires AttachmentLinkCodec into SegmentedDocumentCodec
    └── ui/
        ├── editor/MediaAttachments.kt           # Attach menu (Photo, Camera, Voice Note, File), inline audio player, generic file chip + ACTION_VIEW
        ├── editor/SegmentedNoteEditorScreen.kt  # Render attachment blocks + consume WorkspaceStore link resolution
        ├── shell/WorkspaceShellScreen.kt        # Materialize draft before attachment placement
        └── views/ContactDetailScreen.kt         # Consume WorkspaceStore note-icon resolution
```

## Native UI Components Commitment (iOS 26 / Mac Catalyst)

Every planned `apps/ios/` UI surface commits to a real native SwiftUI or UIKit platform class and a positive runtime UIKit hierarchy test in `apps/ios/SpitiTests/AttachmentUIHierarchyTests.swift`:

| Surface | Native Platform Class | Runtime UIKit Hierarchy Test (`AttachmentUIHierarchyTests.swift`) |
| --- | --- | --- |
| Toolbar Attach control | SwiftUI `.toolbar` + `Menu` + `Label("Attach", systemImage: "paperclip")` + native `Button` items (`Photo Library`, `Take Photo`, `Record Voice Note`, `Choose File`) | Mount in `UIHostingController` inside `UINavigationController` and assert a real `UIBarButtonItem` with a `UIMenu` exists. |
| File / Photo / Camera pickers | Native `.photosPicker` (`PhotosUI`), native `UIImagePickerController` (iOS camera), native `.fileImporter` (`UniformTypeIdentifiers`) | System modal pickers (native platform controllers). |
| Voice-note recording UI | Native SwiftUI `.sheet` (with `.presentationDetents([.height(220)])` + `NavigationStack` + `.toolbar` + native `Button`/`Label` Stop & Cancel controls) backed by `AVAudioRecorder` | Mount `VoiceNoteRecorderSheet` in `UIHostingController` inside `UINavigationController` and assert real `UIBarButtonItem` / `UIButton` controls exist in the live view tree. |
| Inline audio player | `AVAudioPlayer` + native SwiftUI `Button` (play/pause) + native SwiftUI `Slider` scrubber | Mount `InlineAudioAttachmentView` in `UIHostingController` and assert real `UISlider` and `UIButton` exist in the live view tree. |
| Generic file chip | Native SwiftUI `Button` styled with system semantic color `Color(.secondarySystemGroupedBackground)`, system icon, filename, and `ByteCountFormatter` size (no `.ultraThinMaterial`/`.thinMaterial` fake chrome) | Mount `FileAttachmentChipView` in `UIHostingController` and assert a real `UIButton` exists and zero `UIVisualEffectView` material mimics exist in the live view tree. |
| Generic file preview | Native `QLPreviewController` wrapped in `UIViewControllerRepresentable` (`QuickLookPreview`) | Mount `QuickLookPreview` in `UIHostingController` and assert a real `QLPreviewController` child view controller exists in the live hierarchy. |
| Downloading / unavailable attachment state | Native SwiftUI `ProgressView` (backed by `UIActivityIndicatorView`) inside the attachment container | Mount `AttachmentDownloadingView` in `UIHostingController` and assert a real `UIActivityIndicatorView` exists in the live view tree. |
| Microphone-denied / rejected-file feedback | Native SwiftUI `.alert` (backed by `UIAlertController`) | System native alert controller (no hand-rolled toast/banner overlays). |

## Complexity Tracking

No constitution violations; zero new crate dependencies added.
