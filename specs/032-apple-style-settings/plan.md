# Implementation Plan: Apple-Style Settings Redesign

**Branch**: `032-apple-style-settings` | **Date**: 2026-12-13 (Revised post-interrogation) | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `specs/032-apple-style-settings/spec.md`

## Summary

Redesign Spiti+ Settings across Mac Catalyst, iPad, and iPhone to follow Apple Human Interface Guidelines and Pablo's prototype-validated hierarchy:
- **Mac Catalyst**: Dedicated, single-instance modeless Settings window (`WindowGroup(id: "settings")`, `UIApplicationSupportsMultipleScenes: true`, explicit `connectedScenes` deduplication, `configureMacWindow()` scoped by `sceneID != "settings"`) using a System Settings `NavigationSplitView`. `agentStore` and `showingSettings` are hoisted to `SpitiApp`, and `SpitiCommands` keeps `⌘,` and `⌘N` enabled while Settings is focused.
- **Top-level hierarchy**: `[Profile]` (`Name & Avatar`), `Groups >` (subtitle: active group name), and `Storage >` (Mac only, single tappable `Location` row). Typed `SettingsDestination` enum cleanly reserves slots for concurrent Spec `031-layered-appearance-settings` (`Appearance`) and `multi-device-member-identity` (`Devices`).
- **`Groups` & Active Group**: Top-right `+` menu (`Create a Group` / `Join a Group` → direct QR scanner with camera-unavailable alert), swipe/context-menu `Leave` for both active and inactive groups (with unified per-group cleanup hook for Spec `031`), tap inactive to switch without dismissing Settings, tap active to open `Name`, `Members >` (top-right `+`, swipe-to-`Remove` backed by CRDT-safe `NotesPeer.remove_member`, no `"Invite member"` text), and `Advanced >` (`Properties >`, `Agent >`).
- **CRDT-safe member removal**: Add monotonic `REVOKED_PEOPLE` tombstone map in `PEOPLE_ROOM` (`crates/notes-peer`) so removing a member revokes all their `GroupPeer` entries without deleting `GroupPerson`, avoiding `"unknown person"` sync poison, ghost resurrection, or lost `note_changes` attribution.
- **Polish**: Shared `AvatarInitials` helper used by both `MemberAvatarView` and `ContactAvatarBadge` (`Pablo (Mac)` → `PM`), zero explanatory footer text, and updated `SpitiUIReviewTests`.

## Technical Context

**Language/Version**: Swift 5.0 (iOS 26.0+ / Mac Catalyst, `apps/ios/project.yml`), Rust (stable, `crates/notes-peer`)
**Primary Dependencies**: SwiftUI, PhotosUI, VisionKit (`DataScannerViewController`), AVFoundation (`AVCaptureSession`), `NotesPeer` (UniFFI XCFramework built via `apps/ios/scripts/build-notes-peer.sh`)
**Storage**: Per-group SQLite `CheckpointStore` + Loro `PEOPLE_ROOM` (synced via Iroh), `GroupRegistry` + `UserProfileStore` in Application Support, security-scoped folder bookmarks in `UserDefaults`
**Testing**: `cargo test -p notes-peer`, `XCTest` (`SpitiTests/SettingsTests.swift`), `SpitiUIReviewTests/BlockWorkspaceWorkflowTests.swift`, `python3 apps/ios/scripts/check-ios-guardrails.py`
**Target Platform**: iOS 26.0+ (iPhone, iPad) and Mac Catalyst (macOS 14.5+ / arm64)
**Project Type**: Mobile + Mac Catalyst desktop app with Rust peer-sync library
**Performance Goals**: Instant pane switching (<16ms), immediate group switch feedback, zero UI stalls during roster/leave mutations
**Constraints**: Offline-capable with CRDT-safe convergence; must pass all 6 checks in `check-ios-guardrails.py`; must preserve concurrent `031-layered-appearance-settings` and `multi-device-member-identity` integration points
**Scale/Scope**: ~5–10 joined groups, ~2–15 members per group, 3 top-level Settings panes (expanding to 5 with `Appearance` and `Devices`)

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

| Principle | Status | How Met |
| --- | --- | --- |
| I. Household Control | PASS | Destructive actions (`Leave Group`, `Remove Member`) require explicit confirmation alerts. Self-removal is disallowed in `Members`. |
| II. Privacy by Default | PASS | No new external services or telemetry. Camera permission for direct QR scan follows iOS privacy guidelines with denied-state recovery. |
| III. Clear App Ownership | PASS | Settings UI lives in `apps/ios/Spiti/SettingsView.swift`; roster revocation lives in `crates/notes-peer` (single source of truth for `PEOPLE_ROOM`). |
| IV. Reliable and Reversible Changes | PASS | `remove_member` uses a monotonic `REVOKED_PEOPLE` tombstone (idempotent, CRDT-safe across concurrent offline edits, preserves historical edit attribution); leaving any group preserves local backup before removing registry entry; inline text edits save on Return/focus loss. |
| V. Verification on Real Workflows | PASS | Covered by `cargo test -p notes-peer` (including concurrent CRDT partition tests), `SpitiTests/SettingsTests.swift`, updated `SpitiUIReviewTests/BlockWorkspaceWorkflowTests.swift`, `check-ios-guardrails.py`, and Mac Catalyst + iPhone walkthroughs in `quickstart.md`. |

## Project Structure

### Documentation (this feature)

```text
specs/032-apple-style-settings/
├── spec.md                                     # Feature specification
├── plan.md                                     # This file
├── research.md                                 # Phase 0 technical decisions
├── data-model.md                               # Phase 1 state & entity model
├── quickstart.md                               # Phase 1 verification guide
└── contracts/
    └── settings-ui-and-peer-contract.md        # UI identifiers, scene & UniFFI contracts
```

### Source Code (repository root)

```text
crates/notes-peer/
├── src/
│   ├── group.rs               # Add REVOKED_PEOPLE LoroMap + revoked_people: BTreeSet<Uuid> on People; ignore peers of revoked people
│   ├── group_mobile.rs        # Add remove_member(person_id) (monotonic tombstone + peer revocation, reject self-removal, nudge sync)
│   └── ffi.rs                 # Export LocalNotes::remove_member(person_id:) over UniFFI; set roster active: !revoked_people.contains(id)
└── tests/
    └── groups.rs              # Tests for remove_member, concurrent register_fork_author & set_display_name CRDT convergence, history preservation, ApprovalRequired

apps/ios/
├── scripts/build-notes-peer.sh # Rebuild NotesPeer XCFramework after Rust changes
├── project.yml                # Add UIApplicationSceneManifest.UIApplicationSupportsMultipleScenes: true
├── DESIGN.md                  # Update Settings pattern documentation
├── Spiti/
│   ├── SpitiApp.swift         # Hoist agentStore & showingSettings above .id(ObjectIdentifier(sync)); add WindowGroup("Settings", id: "settings") with single-instance activation; scope configureMacWindow() by sceneID != "settings"; generalize leaveGroup(entry) with per-group cleanup hook
│   ├── SpitiCommands.swift    # Keep ⌘, and ⌘N enabled while Settings window is focused
│   ├── WorkspaceViews.swift   # Route gear button to single-instance Settings window on Mac, hoisted showingSettings on iOS/iPadOS
│   ├── WorkspaceSyncCoordinator.swift  # Expose removeMember(personID:)
│   ├── InviteViews.swift      # Extract DirectQRScannerSheet reusing InviteQRScanner / CameraQRScanner
│   ├── ContactsView.swift     # Use shared AvatarInitials helper in ContactAvatarBadge
│   └── SettingsView.swift     # Redesign SettingsView (NavigationSplitView on Mac/iPad, NavigationStack on iPhone), GroupsListView, GroupSettingsView, GroupMembersView (active members only, + top-right, swipe-to-Remove), GroupAdvancedView, StorageSettingsView (1-row Location), shared AvatarInitials in MemberAvatarView
├── SpitiTests/
│   └── SettingsTests.swift    # Tests for shared AvatarInitials, inactive-group leave, member removal wiring
└── SpitiUIReviewTests/
    └── BlockWorkspaceWorkflowTests.swift  # Update Settings assertions for new hierarchy, Mac-only Storage, and deep-link join on Simulator
```

**Structure Decision**: Keep Settings UI in `apps/ios/Spiti/SettingsView.swift`, shared initials in one helper, reusable QR scanner in `InviteViews.swift`, app-level scene/store ownership in `SpitiApp.swift`, and CRDT-safe roster revocation in `crates/notes-peer`.

## Post-Design Constitution Re-Check

All five principles remain **PASS** after incorporating all 9 verified interrogation findings. No constitutional violations or complexity exceptions required.

## Complexity Tracking

*No violations to justify.*
