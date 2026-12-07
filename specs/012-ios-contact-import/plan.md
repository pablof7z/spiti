# Implementation Plan: Import Contact from iPhone

**Branch**: `master` (tracked as `012-ios-contact-import`) | **Date**: 2026-12-07 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `/specs/012-ios-contact-import/spec.md`

## Summary

Add privacy-preserving iPhone contact import to Spiti+'s **Contacts** tab using Apple's out-of-process `CNContactPickerViewController` (zero address-book permission prompts, zero new `Info.plist` usage strings or entitlements). Upgrade the Contacts toolbar `[+]` button to a native SwiftUI `Menu(..., primaryAction:)` so single tap keeps opening the blank **New Contact** form while long-pressing `[+]` reveals **Import from Contacts** (also surfaced in the empty Contacts state and as a VoiceOver custom action). When a user taps a contact in the system picker, immediately map its safe available fields (`name`, `role`, primary `phone`, primary `email`, single-line `address`, and overflow secondary phones/emails/addresses/websites in `notes` — never touching restricted `CNContactNoteKey`), save `/crm/<slug>.md` via `WorkspaceStore.createContact` (non-destructively suffixing `-2.md` on collision), and navigate directly to the newly created contact screen.

## Technical Context

**Language/Version**: Swift 5.0 (iOS 17.5 / macOS 14.5 Mac Catalyst)
**Primary Dependencies**: SwiftUI, UIKit, Contacts (`CNContact`, `CNContactFormatter`, `CNPostalAddressFormatter`), ContactsUI (`CNContactPickerViewController`) — all Apple system frameworks, zero new third-party or Rust dependencies
**Storage**: Existing `/crm/<slug>.md` Markdown files via `WorkspaceStore` (SQLite/Loro checkpoint store or Mac local folder)
**Testing**: `SpitiTests` (XCTest unit tests with in-memory synthetic `CNMutableContact` fixtures) and `SpitiUIReviewTests` (XCUITest simulator visual & `performAccessibilityAudit()` runs in Light/Standard and Dark/AXXXL against built-in synthetic simulator contacts)
**Target Platform**: iOS 17.5+ (iPhone & iPad) and Mac Catalyst 14.5+
**Project Type**: Native iOS / Mac Catalyst app (`apps/ios/`)
**Performance Goals**: Instant system picker presentation, synchronous < 10ms `CNContact` -> `ImportedContact` mapping, and immediate local save + navigation push on picker dismissal
**Constraints**: Zero full-address-book permission prompts (`NSContactsUsageDescription` NOT added); never access restricted `CNContactNoteKey`; preserve single-tap `[+]` behavior and existing `add-contact-button` UI test flow; work 100% offline; preserve concurrent edits on `master`
**Scale/Scope**: Single-contact immediate import per interaction; 1 new Swift file (`ContactImporter.swift`), targeted updates to `ContactsView.swift`, `WorkspaceStore.swift`, `apps/ios/DESIGN.md`, and unit + UI review tests

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

- **I. Household Control**: Passes — Importing is strictly user-initiated per contact; tapping a contact in Apple's picker explicitly authorizes copying that one contact into `/crm/`, and cancelling writes nothing.
- **II. Privacy by Default**: Passes — `CNContactPickerViewController` runs out-of-process with zero address-book permission grant; Spiti+ receives only the single contact the user taps, never accesses `CNContact.note`, sends nothing to external services beyond existing household peer sync, and logs no contact contents.
- **III. Clear App Ownership**: Passes — Reuses Spiti+'s existing `/crm/<slug>.md` Markdown source of truth, `NoteDocument` YAML frontmatter, `WorkspaceIndex`, and `ContactHeaderCard` with no Rust or backend changes.
- **IV. Reliable and Reversible Changes**: Passes — Cancelling the picker writes nothing; duplicate contact names never overwrite existing files (`availablePath` produces `<slug>-2.md`); single-line postal address normalization ensures valid YAML frontmatter; works offline and opens the created Markdown document immediately for editing.
- **V. Verification on Real Workflows**: Passes — Verified via pure-Swift unit tests on synthetic `CNMutableContact` records, real simulator `CNContactPickerViewController` UI review tests on Apple's built-in synthetic contacts in Light/Standard and Dark/AXXXL with `performAccessibilityAudit()`, and Mac Catalyst compilation check.

*Post-design re-check*: All five principles remain fully satisfied after Phase 1 design (`data-model.md`, `contracts/contact-import-ui-contract.md`, `quickstart.md`).

## Project Structure

### Documentation (this feature)

```text
specs/012-ios-contact-import/
├── spec.md                                 # Feature specification
├── plan.md                                 # This file ($speckit-plan output)
├── research.md                             # Phase 0 technical & UX decisions
├── data-model.md                           # Phase 1 entity, mapping & state model
├── quickstart.md                           # Phase 1 end-to-end validation guide
├── contracts/
│   └── contact-import-ui-contract.md       # Phase 1 UI & component contracts
└── tasks.md                                # Phase 2 output ($speckit-tasks - not created here)
```

### Source Code (repository root)

```text
apps/ios/
├── DESIGN.md                               # UPDATE: Document Contacts [+] tap/long-press menu & zero-permission immediate import pattern
├── project.yml                             # No schema change needed (Spiti/ & SpitiTests/ auto-include new Swift files); regenerate Spiti.xcodeproj with xcodegen
├── Spiti/
│   ├── ContactImporter.swift               # NEW: ImportedContact, ContactImportMapper (safe CNContact mapping), ContactPickerPresenter (UIKit CNContactPickerViewController bridge)
│   ├── ContactsView.swift                  # UPDATE: Menu(..., primaryAction:) on [+] toolbar button + VoiceOver action, empty-state Import button, ContactPickerPresenter attachment saving immediately and pushing the new contact
│   └── WorkspaceStore.swift                # UPDATE: Add optional `address: String = ""` parameter to createContact(...) writing single-line `address:` YAML frontmatter
├── SpitiTests/
│   └── ContactImportTests.swift            # NEW: Unit tests for ContactImportMapper (all edge cases + isKeyAvailable safety) and WorkspaceStore.createContact address & duplicate-slug handling
└── SpitiUIReviewTests/
    └── BlockWorkspaceWorkflowTests.swift   # UPDATE: Add long-press [+] -> Import from Contacts -> real simulator picker cancel & immediate import -> contact detail + accessibility audit test
```

**Structure Decision**: Keep the change tightly isolated inside `apps/ios/` with zero Rust (`crates/notes-peer`) or backend modifications. Isolating `ImportedContact`, `ContactImportMapper`, and `ContactPickerPresenter` in `ContactImporter.swift` keeps `ContactsView.swift` minimal, leaves `NewContactSheet` untouched, makes all mapping rules directly unit-testable without UIKit presentation, and avoids touching unrelated workspace/editor/onboarding files.

## Complexity Tracking

No constitution violations; no extra complexity justifications required.
