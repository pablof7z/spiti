# Quickstart Validation Guide: Household Notes Native UI/UX Conformance

**Feature**: `004-ios-native-ui-audit` · **Date**: 2026-12-05

## Prerequisites

- Repository root `/Users/pablofernandez/Work/household`
- Xcode with iOS 26.5 simulator runtime and `xcodegen` installed
- Dedicated disposable simulators (never touch the paired `Household Notes UI Review` simulator `897C4EFA-925B-49D4-BB94-584D5D20D620`):
  - Compact iPhone SE (3rd gen) simulator (`AUDIT_PHONE_ID`)
  - Regular-width iPad simulator (`AUDIT_IPAD_ID`)

## 1. Regenerate Xcode Project (if `apps/ios/project.yml` changed)

```sh
xcodegen generate --spec apps/ios/project.yml
```

## 2. Run Unit Tests

```sh
xcodebuild test \
  -project apps/ios/HouseholdNotes.xcodeproj \
  -scheme HouseholdNotes \
  -configuration Debug \
  -destination "id=$AUDIT_PHONE_ID" \
  -derivedDataPath build/ui-audit-verify/dd
```

Expected: All unit tests pass (`OfflineNotesTests`, `SettingsTests`, `SyncTests`, `InviteTests`, `LiveCursorTests`, `LiveSessionTests`, plus new `NoteSummary` and `NotesInvite.extract` tests).

## 3. Run Compact iPhone UI Review (Light/Standard & Dark/AXXXL)

```sh
# Light Mode, standard text size
xcrun simctl ui "$AUDIT_PHONE_ID" appearance light
xcrun simctl ui "$AUDIT_PHONE_ID" content_size large
xcodebuild test \
  -project apps/ios/HouseholdNotes.xcodeproj \
  -scheme HouseholdNotesUIReview \
  -configuration Debug \
  -destination "id=$AUDIT_PHONE_ID" \
  -derivedDataPath build/ui-audit-verify/dd \
  -resultBundlePath build/ui-audit-verify/phone-light.xcresult
xcrun xcresulttool export attachments \
  --path build/ui-audit-verify/phone-light.xcresult \
  --output-path build/ui-audit-verify/phone-light

# Dark Mode, largest accessibility text size
xcrun simctl ui "$AUDIT_PHONE_ID" appearance dark
xcrun simctl ui "$AUDIT_PHONE_ID" content_size accessibility-extra-extra-extra-large
xcodebuild test-without-building \
  -project apps/ios/HouseholdNotes.xcodeproj \
  -scheme HouseholdNotesUIReview \
  -configuration Debug \
  -destination "id=$AUDIT_PHONE_ID" \
  -derivedDataPath build/ui-audit-verify/dd \
  -resultBundlePath build/ui-audit-verify/phone-dark-axxxl.xcresult
xcrun xcresulttool export attachments \
  --path build/ui-audit-verify/phone-dark-axxxl.xcresult \
  --output-path build/ui-audit-verify/phone-dark-axxxl
```

Expected:
- All UI review tests pass with 0 unexempted `performAccessibilityAudit()` failures (covering empty/populated Notes list, search, solo editor, save-failure recovery, live collaboration with 3+ peers, Settings, Invite Welcome, and Share Invite).
- Visual inspection of exported PNGs confirms circular unclipped avatars, visible Marina caret tag at AXXXL, visible Display name label and prominent Save button in Settings, actionable empty state, color swatches in People menu, and scrollable Invite Welcome.

## 4. Run iPad Split-View UI Review (Light/Standard & Dark/AXXXL)

```sh
xcrun simctl ui "$AUDIT_IPAD_ID" appearance light
xcrun simctl ui "$AUDIT_IPAD_ID" content_size large
xcodebuild test \
  -project apps/ios/HouseholdNotes.xcodeproj \
  -scheme HouseholdNotesUIReview \
  -configuration Debug \
  -destination "id=$AUDIT_IPAD_ID" \
  -derivedDataPath build/ui-audit-verify/dd \
  -resultBundlePath build/ui-audit-verify/ipad-light.xcresult
xcrun xcresulttool export attachments \
  --path build/ui-audit-verify/ipad-light.xcresult \
  --output-path build/ui-audit-verify/ipad-light
```

Expected: Two-column `NavigationSplitView` renders cleanly with Notes sidebar and Detail editor/placeholder, passing accessibility audits and visual inspection.

## 5. Cleanup

Delete disposable audit simulators and temporary `build/ui-audit-*` directories once verification and visual inspection are complete.
