# Phase 1 Quickstart: Multi-Household Groups & Switching

**Feature**: `018-multi-household-groups` | **Date**: 2026-12-09 | **Spec**: [spec.md](spec.md)

Use this guide to validate the multi-household Rust peer changes, UniFFI bindings, Swift unit tests, and iOS/Mac UI workflows end-to-end using disposable synthetic workspaces.

## Prerequisites

- Repo root: `~/Work/household`
- Rust toolchain (pinned in `rust-toolchain.toml`)
- Xcode + `xcodegen` + `xcodebuildmcp`
- Dedicated iOS simulator (compact iPhone) for visual and accessibility review

## 1. Rust Peer & Group Rename Verification

Verify `group::rename_group`, `LocalNotes::group_id`, `LocalNotes::rename_group`, `inspect_invite`, and live sync/presence across a group rename:

```sh
cargo test -p notes-peer
cargo test -p notes-backend
```

**Expected outcomes**:
- `rename_group` updates `.household.json` group name while keeping `group.id` immutable and rejects blank, control-char, oversized (>120 UTF-8 bytes), or non-member callers.
- Two live peers synchronize cleanly after one peer renames the group; the receiving peer updates `group_name()` without hitting `"membership belongs to another group"` or dropping active presence/sync connections.
- `inspect_invite(token)` returns matching `group_id` and `group_name` for valid tokens and `None` for malformed tokens.

## 2. Rebuild UniFFI XCFramework & Xcode Project

After modifying `crates/notes-peer/src/ffi.rs` and adding `apps/ios/Spiti/GroupRegistry.swift`:

```sh
./apps/ios/scripts/build-notes-peer.sh
xcodegen generate --spec apps/ios/project.yml
```

**Expected outcomes**:
- `build/notes-peer/NotesPeer/Sources/NotesPeer/notes_peer.swift` exposes `PeerInviteInfo`, `inspectInvite(token:)`, `LocalNotes.groupId()`, and `LocalNotes.renameGroup(name:)`.
- `apps/ios/Spiti.xcodeproj` builds cleanly for both iOS Simulator and Mac Catalyst.

## 3. Swift Unit Tests (`SpitiTests`)

Run unit tests covering `GroupRegistry`, legacy single-group auto-seeding, multi-group switching, media cache isolation, duplicate-join detection, group rename, and post-unlink fallback:

```sh
xcodebuildmcp simulator test \
  --project-path apps/ios/Spiti.xcodeproj \
  --scheme Spiti \
  --configuration Debug \
  --simulator-id "$NOTES_SIMULATOR_ID" \
  --derived-data-path build/spiti-unit-tests \
  -- -only-testing:SpitiTests
```

**Expected outcomes**:
- Legacy single-group storage auto-seeds into `groups.json` without losing notes or peer keys.
- Switching between Group A and Group B with identical asset path (`assets/shared.jpg`) returns each group's own image bytes (zero `WorkspaceMedia` cache bleed).
- Unlinking Group B while Group A remains selects Group A as fallback and preserves Group B's offline backup outside `groups.json`.
- Unlinking the last remaining group empties `groups.json` so onboarding appears.

## 4. Real Simulator UI & Accessibility Review (`SpitiUIReview`)

Run the UI review suite (including the new multi-household switching, `+` Create/Join, Group Rename, and multi-group Unlink scenario) in both **Light / Standard** and **Dark / Accessibility-XXXL**:

```sh
# Light mode, standard text size
xcodebuildmcp simulator-management set-appearance --simulator-id "$NOTES_SIMULATOR_ID" --mode light
xcrun simctl ui "$NOTES_SIMULATOR_ID" content_size large
xcodebuildmcp simulator test \
  --project-path apps/ios/Spiti.xcodeproj \
  --scheme SpitiUIReview \
  --configuration Debug \
  --simulator-id "$NOTES_SIMULATOR_ID" \
  --derived-data-path build/notes-ui-review

# Dark mode, largest accessibility text size
xcodebuildmcp simulator-management set-appearance --simulator-id "$NOTES_SIMULATOR_ID" --mode dark
xcrun simctl ui "$NOTES_SIMULATOR_ID" content_size accessibility-extra-extra-extra-large
xcodebuildmcp simulator test \
  --project-path apps/ios/Spiti.xcodeproj \
  --scheme SpitiUIReview \
  --configuration Debug \
  --simulator-id "$NOTES_SIMULATOR_ID" \
  --derived-data-path build/notes-ui-review-dark-axxxl

# Restore simulator defaults
xcodebuildmcp simulator-management set-appearance --simulator-id "$NOTES_SIMULATOR_ID" --mode light
xcrun simctl ui "$NOTES_SIMULATOR_ID" content_size large
```

**Expected outcomes**:
- In Settings, `+` beside `Groups` opens the menu with `Create a Group` and `Join a Group`.
- Creating a second group from Settings lands in the new group; reopening Settings shows both groups alphabetically with the active group marked `Active` + disclosure chevron and the inactive group without a chevron.
- Tapping the inactive group switches immediately, dismisses Settings, and displays only the first group's notes/contacts/photos (zero bleed).
- Tapping the active group opens `GroupSettingsView`, where renaming the group saves immediately and updates Settings and the Mac/iPad sidebar title.
- Unlinking one of two groups switches directly to the remaining group; unlinking the last group returns to Onboarding.
- `performAccessibilityAudit()` passes with **0** unexempted failures in Light/Standard and Dark/Accessibility-XXXL.

## 5. Mac Catalyst Build & Orientation Check

Verify Mac Catalyst builds cleanly and shows the active group name in the sidebar while keeping `Notes Folder` strictly Mac-only:

```sh
xcodebuild -project apps/ios/Spiti.xcodeproj \
  -scheme Spiti \
  -destination 'platform=macOS,variant=Mac Catalyst' \
  -configuration Debug \
  -derivedDataPath build/spiti-catalyst \
  CODE_SIGNING_ALLOWED=NO \
  build
```

**Expected outcome**: Clean build with zero warnings/errors in changed files; launching on Mac displays active group name in sidebar and allows switching cleanly between synced groups and a local Notes Folder.
