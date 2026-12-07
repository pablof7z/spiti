# Quickstart Validation Guide: Import Contact from iPhone

## Prerequisites

- macOS with Xcode installed, `xcodegen`, and `xcodebuildmcp` available.
- A dedicated compact iPhone simulator UUID stored in `$NOTES_SIMULATOR_ID` (e.g. iPhone SE / compact iPhone via `xcodebuildmcp simulator list`).
- No real personal iCloud account or real contacts on the test simulator (use only the iOS Simulator's built-in synthetic contacts such as *Kate Bell* or *John Appleseed*).

## 1. Regenerate Xcode Project & Run Unit Tests

After adding `apps/ios/Spiti/ContactImporter.swift` and `apps/ios/SpitiTests/ContactImportTests.swift`:

```sh
xcodegen generate --spec apps/ios/project.yml
xcodebuildmcp simulator test --scheme Spiti --configuration Debug \
  --simulator-id "$NOTES_SIMULATOR_ID" --derived-data-path build/spiti-tests
```

Expected outcome:
- `ContactImportTests` passes all mapping cases (full contact, organization-only, multi-phone/email/address/URL overflow into notes, multiline postal address normalization, minimal contact fallback, `isKeyAvailable`/no-note safety, and `WorkspaceStore.createContact` with `address` + duplicate-slug `-2.md`).
- `Spec010FeatureTests` continues passing with zero regressions.

## 2. Simulator End-to-End UI Review & Accessibility Audit

Run `SpitiUIReview` in both **Light / Standard** and **Dark / Accessibility XXXL**:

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

Export and visually inspect screenshots from the `.xcresult` bundles:

```sh
xcrun xcresulttool export attachments --path "$NOTES_XCRESULT" \
  --output-path build/notes-ui-review/attachments
```

Verify every scenario from [contracts/contact-import-ui-contract.md](contracts/contact-import-ui-contract.md) and [data-model.md](data-model.md):
1. **Single tap `[+]`** still opens blank **New Contact** sheet immediately.
2. **Long-press `[+]`** opens native menu showing **Import from Contacts** (`person.crop.circle.badge.plus`).
3. **Tap Import from Contacts** opens the real system Contacts picker with **no** Contacts permission alert.
4. **Cancel picker** returns to Contacts with zero new files created.
5. **Select a built-in synthetic simulator contact** (e.g., *Kate Bell*) -> picker dismisses cleanly -> Spiti+ immediately saves `/crm/kate-bell.md` and opens the contact detail screen with working Call/Email pills, single-line `address`, and Markdown notes.
6. Contact detail and Contacts list pass `performAccessibilityAudit()` in Light/Standard and Dark/AXXXL.
7. **Empty Contacts tab** displays both **Add Contact** and **Import from Contacts** buttons.

## 3. Mac Catalyst Compilation Check

```sh
xcodebuild -project apps/ios/Spiti.xcodeproj -scheme Spiti \
  -destination 'platform=macOS,variant=Mac Catalyst' -configuration Debug \
  CODE_SIGNING_ALLOWED=NO build
```

Confirm Mac Catalyst builds cleanly with zero `ContactsUI` availability errors or new entitlement requirements.
