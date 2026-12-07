# Tasks: Import Contact from iPhone (Spec 012)

**Input**: Design documents from `/specs/012-ios-contact-import/`
**Prerequisites**: [plan.md](plan.md), [spec.md](spec.md), [research.md](research.md), [data-model.md](data-model.md), [contracts/contact-import-ui-contract.md](contracts/contact-import-ui-contract.md), [quickstart.md](quickstart.md)

## Phase 1: Core Import Mapping & Persistence

- [x] T001 Create `apps/ios/Spiti/ContactImporter.swift` implementing `ImportedContact`, `ContactImportMapper.extract(from:)` (guarding every `CNContact` property with `isKeyAvailable`, never accessing `CNContactNoteKey`, normalizing multi-line postal addresses, and routing overflow phones/emails/addresses/websites to Markdown notes), and `ContactPickerPresenter` (`UIViewControllerRepresentable` bridge for `CNContactPickerViewController` with safe dismissal handoff).
- [x] T002 Update `WorkspaceStore.createContact` in `apps/ios/Spiti/WorkspaceStore.swift` to accept backward-compatible `address: String = ""`, normalize newlines to single-line `", "`, and persist `address:` YAML frontmatter when non-empty.

## Phase 2: Contacts Tab UX, Accessibility & Documentation

- [x] T003 Update `ContactsTabView` in `apps/ios/Spiti/ContactsView.swift`: replace toolbar `[+]` `Button` with `Menu(..., primaryAction:)` preserving single-tap `NewContactSheet` and exposing **Import from Contacts** (`person.crop.circle.badge.plus`) on long-press and as a VoiceOver custom action; add **Import from Contacts** secondary button to the empty state; attach `ContactPickerPresenter` to save immediately via `store.createContact(...)` and push the newly created contact onto `navPath`.
- [x] T004 Update `apps/ios/DESIGN.md` to document the Contacts `[+]` tap/long-press menu and zero-permission contact import pattern.
- [x] T005 Regenerate `apps/ios/Spiti.xcodeproj` with `xcodegen generate --spec apps/ios/project.yml`.

## Phase 3: Unit Tests, Simulator UI Review & Verification

- [x] T006 Create `apps/ios/SpitiTests/ContactImportTests.swift` covering full contact, organization-only, multi-phone/email/address/URL overflow, multi-line address normalization, minimal/empty contact fallbacks, partial-key `isKeyAvailable` / no-note safety, and `WorkspaceStore.createContact` address + duplicate-slug `-2.md` persistence.
- [x] T007 Add end-to-end contact import UI review test in `apps/ios/SpitiUIReviewTests/BlockWorkspaceWorkflowTests.swift` exercising single-tap `[+]`, long-press `[+]` -> **Import from Contacts** -> real simulator `CNContactPickerViewController` cancel and immediate import -> contact detail verification + `performAccessibilityAudit()`.
- [x] T008 Run `Spiti` unit tests and Mac Catalyst build check to verify zero regressions and clean compilation on iOS 17.5+ and Mac Catalyst 14.5+.
- [x] T009 Run `SpitiUIReview` on compact iPhone simulator in Light/Standard and Dark/Accessibility-XXXL, export and visually inspect screenshots, and restore simulator defaults.
- [x] T010 Commit all Spec 012 changes cleanly without touching unrelated concurrent edits.
