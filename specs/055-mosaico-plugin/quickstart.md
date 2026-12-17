# Quickstart & Validation Guide: Mosaico Compiled Plugin (`055-mosaico-plugin`)

## Scenario 1: Deterministic Rust Socket IPC Tests (Mock `UnixListener`)

```bash
tools/bazelw test //plugins/mosaico/rust/... //crates/notes-peer/...
```
**Expected**:
- Handshake (`protocol: 72`) succeeds; protocol skew returns `PluginError::ProviderFailure` without sending `PleaseExit`.
- `list_children`, `read`, `poll_delta` (timeout-bounded `tail`), and `invoke` (`send_to_session`, `dispatch_agent`) pass against a disposable local `UnixListener` in `TempDir`.
- Signing key is resolved locally and never appears in `ProviderActionResult` or logs.

## Scenario 2: Mac Catalyst SwiftUI & Native UIKit Hierarchy Tests

```bash
tools/xcode-verify test \
  -project apps/ios/Spiti.xcodeproj \
  -scheme Spiti \
  -destination 'platform=macOS,variant=Mac Catalyst' \
  -only-testing:SpitiTests/MosaicoPluginTests
```
**Expected**:
- All 4 native UI hierarchy tests (`MosaicoChannelView`, `MosaicoSessionView`, `MosaicoInspectorView`, `MosaicoRosterBlockView`) pass in live `UIHostingController`.
- Offline daemon renders `ContentUnavailableView` cleanly.
- `@`-mentions return both ephemeral sessions and permanent agents without modifying `.household.json`.

## Scenario 3: Live End-to-End Validation Against Real `~/.mosaico/daemon.sock`

1. Enable `mosaico` in `Personal` group's `.settings.json` (leaving `Household` untouched) and mount `/projects/spiti/mosaico` (`options: {"workspace": "household"}`).
2. Verify via `LocalNotes` / `spiti` against the real running `~/.mosaico/daemon.sock`:
   - `workspace_mount_points()` returns `/projects/spiti/mosaico`.
   - `list_virtual_children("/projects/spiti/mosaico/channels")` returns `#household` and `#household/android`.
   - `list_virtual_children("/projects/spiti/mosaico/sessions")` returns live sessions (e.g., `@quill-964-agy`).
   - `read_virtual_resource("/projects/spiti/mosaico")` returns live sessions + permanent agents (`work-organizer-pi`, `infra-pi`, etc.).
   - Zero Mosaico files or rooms are created in Loro or disk `.md` mirrors.
   - `Household` group returns zero Mosaico mount points, mentions, or commands.
