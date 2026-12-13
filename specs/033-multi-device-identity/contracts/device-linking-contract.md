# Contracts: Multi-Device Member Identity and Device Linking

**Feature**: `033-multi-device-identity` | **Date**: 2026-12-13

## 1. Pairing Link & QR Format (`NotesInvite.swift` + `crates/notes-peer/src/pairing.rs`)

- **Web handoff URL**: `https://notes.f7z.io/pair#pair.<base64url>`
- **App deep link URL**: `spiti://pair#pair.<base64url>`
- **Payload** (JSON serialized, URL-safe base64 without padding, `<= 512` bytes):
  ```json
  {
    "endpoint": "<64-char hex ephemeral Iroh EndpointId>",
    "token": "<32-byte random pairing secret, base64url>",
    "loopback": "127.0.0.1:54321" // optional, local test fixtures only
  }
  ```
- **Security**: Never contains any group `SecretKey` or group IDs. Valid only while the host's ephemeral Iroh pairing endpoint is open; single-use (host closes listener after one authenticated exchange).

## 2. Iroh Pairing Wire Protocol (`ALPN = b"household/notes/pair/1"`)

Length-delimited JSON frames over one bidirectional QUIC stream (`MAX_PAIRING_FRAME = 16 MiB`, `FRAME_TIMEOUT = 30s`):

1. **Client -> Host (`PairRequest`)**:
   ```rust
   struct PairRequest {
       version: u32,                // 1
       token: [u8; 32],             // Constant-time verified against QR token
       device_id: Uuid,             // Persistent per-install UUID
       device_name: String,         // Validated via group::label()
       device_class: String,        // "iphone" | "ipad" | "mac"
       existing_group_ids: Vec<Uuid>, // Groups client already belongs to (skipped by host)
   }
   ```
2. **Host -> Client (`PairResponse`)**:
   ```rust
   struct PairResponse {
       version: u32,                // 1
       display_name: String,
       avatar: Option<Vec<u8>>,     // <= 128 KiB
       groups: Vec<PairedGroupBundle>,
       skipped_group_ids: Vec<Uuid>,
   }

   struct PairedGroupBundle {
       group_id: Uuid,
       group_name: String,
       secret_key: [u8; 32],        // Fresh Iroh SecretKey for client in this group
       people_snapshot: Vec<u8>,    // Loro snapshot of PEOPLE_ROOM (already includes new GroupPeer)
       contacts: Vec<EndpointId>,   // Up to 8 active peer endpoints (host first)
       is_active: bool,             // True for the host's currently active group
   }
   ```
3. **Error frame**: If `token` is invalid or version unsupported, host immediately closes the stream with application error code `InvalidPairingToken` without leaking group metadata.

## 3. UniFFI Contract (`crates/notes-peer/src/ffi.rs`)

### New / Extended Records

```rust
#[derive(uniffi::Record)]
pub struct PeerDevice {
    pub endpoint: String,
    pub device_id: Option<String>,
    pub device_name: Option<String>,
    pub device_class: Option<String>,
    pub is_current_endpoint: bool,
}

#[derive(uniffi::Record)]
pub struct PairGroupSource {
    pub state_path: String,
    pub is_active: bool,
}

#[derive(uniffi::Record)]
pub struct PairedGroupResult {
    pub group_id: String,
    pub group_name: String,
    pub secret_key: Vec<u8>,
    pub people_snapshot: Vec<u8>,
    pub is_active: bool,
}

#[derive(uniffi::Record)]
pub struct PairingTransferResult {
    pub display_name: String,
    pub avatar: Option<Vec<u8>>,
    pub groups: Vec<PairedGroupResult>,
    pub skipped_group_ids: Vec<String>,
}
```

### New `LocalNotes` & Top-Level Methods

- `LocalNotes::set_device_metadata(&self, device_id: String, device_name: String, device_class: String) -> Result<(), WorkspaceError>`
- `LocalNotes::linked_devices(&self) -> Result<Vec<PeerDevice>, WorkspaceError>` *(active devices mapped to `current_member_id` only)*
- `LocalNotes::remove_device(&self, device_id: Option<String>, endpoint: Option<String>) -> Result<bool, WorkspaceError>` *(tombstones matching peer(s) of `current_member_id` in `REVOKED_PEERS`; rejects self-endpoint)*
- `LocalNotes::enroll_paired(&self, secret_key: Vec<u8>, people_snapshot: Vec<u8>, device_id: String, device_name: String, device_class: String) -> Result<(), WorkspaceError>`
- `DevicePairingHost::start(groups: Vec<PairGroupSource>, display_name: String, avatar: Option<Vec<u8>>, local_fixture: bool) -> Result<Arc<DevicePairingHost>, WorkspaceError>`
  - `pairing_token(&self) -> String`
  - `wait_for_pairing(&self) -> Result<String, WorkspaceError>` *(resolves with paired device's name on completion, or cancelled/error)*
  - `cancel(&self)`
- `pair_with_device(token: String, device_id: String, device_name: String, device_class: String, existing_group_ids: Vec<String>, local_fixture: bool) -> Result<PairingTransferResult, WorkspaceError>`

## 4. Settings UI & Accessibility Contract (`apps/ios/Spiti`)

Plugs directly into Spec 032's `SettingsDestination`:

- `SettingsDestination.devices` → top-level row `settings-devices-row` (`Label("Devices", systemImage: "laptopcomputer.and.iphone")`, subtitle showing linked device count when > 1).
- `DevicesSettingsView`:
  - Top-right `+` toolbar button (`devices-add-button`, label `"Add a Device"`) → presents `AddDevicePairingView` (compact QR code `pairing-qr-code`, `Share Pairing Link`, `Copy Pairing Link` `pairing-copy-link`, waiting indicator).
  - Current device row (`device-row-current`): displays device icon (`iphone`/`ipad`/`laptopcomputer`), device name, `"This [Device]"` subtitle/badge. **No swipe-to-delete or context-menu Remove.**
  - Other linked device rows (`device-row-<id>`): displays device icon, device name, group count subtitle (`"3 groups"`). Swipe-to-delete (iOS) + context menu `Remove` (Mac) → confirmation alert `"Remove <Name>?"` → calls `DevicePairingCoordinator.removeDevice(_:)`.
  - Minimal Apple Settings chrome: zero explanatory footer paragraphs unless an error alert/banner requires action.
- Receiving side:
  - Onboarding `Join a Group` and Settings `Groups > + > Join a Group` (Spec 032 `DirectQRScannerSheet`) + `spiti://pair#pair.<token>` deep links recognize pairing tokens and route to `DevicePairingCoordinator.acceptPairing(_:)`.
  - Also exposes a secondary `"Link to Existing Device"` / `"Scan Pairing Code"` entry in `Settings > Devices` when a user wants to pull in groups from another device.
