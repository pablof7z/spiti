# Quickstart Validation: Apple-Style Settings Redesign

**Feature**: `032-apple-style-settings` | **Date**: 2026-12-13

## Prerequisites

- Repo root: `/Users/pablofernandez/Work/household`
- Xcode + `xcodegen` installed; Rust toolchain for `crates/notes-peer`
- Rebuild `NotesPeer` XCFramework after Rust changes:
  ```sh
  apps/ios/scripts/build-notes-peer.sh
  ```
- Regenerate Xcode project after `apps/ios/project.yml` changes:
  ```sh
  xcodegen generate --spec apps/ios/project.yml
  ```

## 1. Automated Verification

```sh
# Rust peer tests (including remove_member + revocation enforcement)
cargo test -p notes-peer remove_member

# iOS guardrails (must pass with zero errors)
python3 apps/ios/scripts/check-ios-guardrails.py

# Swift unit tests (Mac Catalyst)
xcodebuild test \
  -project apps/ios/Spiti.xcodeproj \
  -scheme Spiti \
  -destination 'platform=macOS,variant=Mac Catalyst,arch=arm64' \
  -only-testing:SpitiTests/SettingsTests
```

## 2. Mac Catalyst Manual / UI Walkthrough

1. Launch Spiti+ on Mac with 2+ joined groups.
2. Press `⌘,` (and test sidebar gear button):
   - Verify a **modeless** Settings window opens with native traffic lights, sidebar (`[Profile]`, `Groups`, `Storage`), and detail pane—no modal backdrop, no blue `Done` pill, no iOS large title.
   - Press `⌘,` again: verify the existing Settings window focuses without creating a duplicate.
   - Verify main workspace window still hides its titlebar and `⌘N` still creates a new note.
3. Click **`Storage`**:
   - Verify only a single `Location` row appears (`Choose Folder…` and `Use App Storage` are absent).
   - Click `Location` and verify the macOS folder picker opens directly.
4. Click **`Groups`**:
   - Verify subtitle on `Groups` sidebar item matches the active group.
   - Click an inactive group → verify active group switches immediately and sidebar subtitle updates.
   - Click the active group → verify `Name`, `Members >`, `Advanced >` appear with zero explanatory footer text.
   - Open `Members` → verify top-right `+` button opens invite QR/link, no `"Invite member"` row exists, and swipe/right-click `Remove` removes a non-self member (not offered on `You`).
   - Open `Advanced` → verify `Properties >` and `Agent >` work.
   - Swipe/right-click `Leave` on an inactive group → verify it is removed without interrupting the active group.
5. Check **`[Profile]`**:
   - Set display name to `Pablo (Mac)` with no photo → verify initials show `PM` (not `P(`).

## 3. iPhone Manual / UI Walkthrough

1. Open Settings from the sidebar drawer gear button on iPhone.
2. Verify `.insetGrouped` sheet with `.inline` title and plain `xmark` close button.
3. Verify top-level shows `[Profile]` and `Groups >` (with active group subtitle) and does **not** show `Storage`.
4. Tap `Groups` → tap `+` → `Join a Group` → verify camera QR scanner opens directly with no paste-link screen.
5. Verify light mode, dark mode, and Accessibility Dynamic Type (`accessibility-extra-extra-extra-large`).
