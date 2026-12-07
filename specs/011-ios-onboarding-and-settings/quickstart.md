# Quickstart Validation Guide: Spiti+ iOS Onboarding & Settings Redesign

## 1. Rust Peer & Sync Verification

Run the full Rust workspace suite (including the new display-name replication test in `notes-peer`):

```sh
cargo test --locked --workspace
```

Rebuild the Swift package & XCFramework after Rust FFI changes:

```sh
apps/ios/scripts/build-notes-peer.sh
```

## 2. Regenerate Xcode Project & Run iOS Unit Tests

```sh
xcodegen generate --spec apps/ios/project.yml
xcodebuildmcp simulator test --scheme Spiti --configuration Debug \
  --simulator-id "$NOTES_SIMULATOR_ID" --derived-data-path build/spiti-tests
```

Confirm `SettingsTests` and `NotesPeerTests` pass (including synced display-name update persisting in both local store and synced group roster).

## 3. Simulator UI Review & Visual/Accessibility Verification

Run the UI review suite on a compact iPhone simulator in **Light / Standard** and **Dark / Accessibility XXXL**:

```sh
# Light / Standard
xcodebuildmcp simulator-management set-appearance --simulator-id "$NOTES_SIMULATOR_ID" --mode light
xcrun simctl ui "$NOTES_SIMULATOR_ID" content_size large
xcodebuildmcp simulator test --scheme SpitiUIReview --configuration Debug \
  --simulator-id "$NOTES_SIMULATOR_ID" --derived-data-path build/notes-ui-review-light

# Dark / AXXXL
xcodebuildmcp simulator-management set-appearance --simulator-id "$NOTES_SIMULATOR_ID" --mode dark
xcrun simctl ui "$NOTES_SIMULATOR_ID" content_size accessibility-extra-extra-extra-large
xcodebuildmcp simulator test --scheme SpitiUIReview --configuration Debug \
  --simulator-id "$NOTES_SIMULATOR_ID" --derived-data-path build/notes-ui-review-dark

# Restore simulator defaults
xcodebuildmcp simulator-management set-appearance --simulator-id "$NOTES_SIMULATOR_ID" --mode light
xcrun simctl ui "$NOTES_SIMULATOR_ID" content_size large
```

Export screenshots from the `.xcresult` bundles and inspect visually:
- Dedicated Onboarding screen (Create a Group + Join a Group, zero fluff)
- Create a Group & Join a Group flows
- Redesigned Settings (Profile hero card, Group row + member count, zero `Create a Group`, zero `Notes folder` on iOS)
- Edit Profile (large monogram avatar + synced display name save)
- `Settings > Group` (Members row + isolated bottom `Unlink This iPhone`)
- `Settings > Group > Members` (member list with avatars + `(You)` badge + `Invite Member`)
- `Invite Member` QR code & share controls
- Post-unlink return directly to Onboarding

## 4. Mac Catalyst Build Check

Verify Mac Catalyst compiles cleanly with `Notes folder` preserved on Mac:

```sh
xcodebuild -project apps/ios/Spiti.xcodeproj -scheme Spiti \
  -destination 'platform=macOS,variant=Mac Catalyst' -configuration Debug \
  CODE_SIGNING_ALLOWED=NO build
```
