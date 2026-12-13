# Quickstart Validation: Multi-Device Member Identity and Device Linking

**Feature**: `033-multi-device-identity` | **Date**: 2026-12-13

## Prerequisites

- Rust toolchain (`cargo test`)
- Xcode with iOS 26.0+ SDK / Mac Catalyst target
- Spec 032 (`032-apple-style-settings`) merged or available on the integration branch for `SettingsDestination` and `DirectQRScannerSheet`

## 1. Rust Core & Pairing Protocol Tests (`notes-peer` & `notes-kind2`)

```bash
cargo test -p notes-peer multi_device
cargo test -p notes-peer
cargo test -p notes-kind2
```

**Expected outcomes**:
- Multi-group loopback pairing links Device B across 3 groups (1 active, 2 inactive) in one pairing session; all 3 groups retain 1 `GroupPerson` with 2 active `GroupPeer` entries.
- Re-pairing when Device B already belongs to Group 1 skips Group 1 and enrolls Groups 2 and 3 with zero duplicate workspaces.
- Interrupted transfer leaves zero partial stores.
- `remove_device` tombstones matching endpoints in `REVOKED_PEERS`, survives concurrent offline `register_fork_author` and `set_display_name` merges without resurrection, preserves `note_changes` author attribution for edits made on the revoked device, rejects self-endpoint removal, and returns `ApprovalRequired` to the revoked device on sync.
- `notes-kind2` `verify_enrolled_peer` rejects peers tombstoned in `REVOKED_PEERS` (and `REVOKED_PEOPLE`).

## 2. Rebuild XCFramework & Verify iOS Guardrails

```bash
apps/ios/scripts/build-notes-peer.sh
xcodegen generate --spec apps/ios/project.yml
python3 apps/ios/scripts/check-ios-guardrails.py
```

**Expected outcomes**:
- `NotesPeer` XCFramework builds cleanly with new UniFFI symbols.
- `check-ios-guardrails.py` exits 0 with zero errors.

## 3. Swift Unit Tests (Mac Catalyst)

```bash
xcodebuild test \
  -project apps/ios/Spiti.xcodeproj \
  -scheme Spiti \
  -destination 'platform=macOS,variant=Mac Catalyst' \
  -only-testing:SpitiTests/MultiDeviceIdentityTests
```

**Expected outcomes**:
- `DeviceIdentityStore` persists stable `device_id` across reloads.
- Cross-group device aggregation deduplicates by `device_id`, marks current device, and handles legacy peers without `device_id`.
- Per-person presence filtering hides own other linked devices and collapses two remote devices of the same member into one collaborator entry.
- Pairing URL parser distinguishes `spiti://pair#pair.` from `spiti://invite#peer.`.

## 4. End-to-End App Walkthrough (iPhone + Mac Catalyst)

1. **Multi-group pairing**: On iPhone (joined to Group 1 active and Group 2 inactive), open **Settings > Devices**, tap **+ (Add a Device)**. On an unlinked Mac Catalyst build, scan or open the pairing link. Confirm Mac lands in Group 1 with Group 2 switchable in **Settings > Groups**, profile name and avatar copied, and **Group Settings > Members** showing 1 entry for the user in both groups.
2. **Per-person presence & unseen changes**: Open `/README.md` on both iPhone and Mac simultaneously. Confirm neither shows the other as a live collaborator cursor. Edit on iPhone and confirm Mac sees the edit attributed to the user with no unseen-change dot.
3. **Cross-group device removal**: On Mac, open **Settings > Devices**, right-click **Remove** on iPhone (or swipe-to-delete on iPhone for Mac), confirm. Confirm the removed device disappears immediately from **Settings > Devices**, loses sync access across both groups once synced, and historical edits from that device still display the user's name.
4. **Accessibility & appearance**: Verify **Settings > Devices** and **Add a Device** in Light/Standard and Dark/Accessibility-XXXL on iPhone simulator and Mac Catalyst.
