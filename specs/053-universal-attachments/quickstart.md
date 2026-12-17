# Quickstart Validation Guide: Universal Attachments

## 1. Host Rust Tests & Formatting
```bash
tools/bazelw test //...
tools/bazelw build --config=fmt-check //...
```
Verifies:
- `AssetPath` sanitization and `propose_asset_path` deduplication/collision rules.
- `AssetsCatalog` metadata-only persistence + one-time migration of legacy `asset/{uuid}` rooms.
- Two-peer `iroh` QUIC `BLOB_ALPN` streaming transfer of a >10 MiB blob with BLAKE3 verification and concurrent Loro text sync.
- Atomic `move_assets` and `delete_assets` catalog + folder mirror behavior.

## 2. Rebuild UniFFI Bindings & iOS/Mac Catalyst Verification
```bash
apps/ios/scripts/build-notes-peer.sh
xcodegen generate --spec apps/ios/project.yml
python3 apps/ios/scripts/check-ios-guardrails.py
tools/xcode-verify -project apps/ios/Spiti.xcodeproj -scheme Spiti -destination 'platform=macOS,variant=Mac Catalyst' test
```
Verifies:
- Companion-directory placement for regular notes, folder READMEs, root `/`, and uncommitted drafts.
- Angle-bracketed Markdown round-trip for filenames with spaces and parentheses (`Q3 Report (Final).pdf`, `photo (1).jpg`).
- `AttachmentKind` classification (`.image`, `.audio`, `.file`), plain `[label](path)` asset-first resolution, note move/delete companion-dir relocation, and Mac Catalyst Finder `.md`/folder paste/drop rejection.
- Zero `cachedAssets` byte buffers held in `WorkspaceStore`.

## 3. Android Guardrails & Parity Verification
```bash
python3 apps/android/scripts/check-android-guardrails.py
```
And on M1 (per `m1-simulator-tests`): rebuild `libnotes_peer.so` + Kotlin bindings via `apps/android/scripts/build-notes-peer.sh` and run `:core-domain:test` + `:app:testDebugUnitTest`.
