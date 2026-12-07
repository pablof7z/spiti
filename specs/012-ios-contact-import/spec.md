# Feature Specification: Import Contact from iPhone

**Feature Branch**: `master` (tracked as `012-ios-contact-import`)
**Created**: 2026-12-07
**Status**: Planned
**Input**: User request: "add a way to import a contact from my iphone; if I long press on the contacts' [+] button allow me to choose a contact to import" + decision: "save immediately."

## User Scenarios & Testing *(mandatory)*

### User Story 1 — Long-Press `[+]` in Contacts to Immediately Import an iPhone Contact (Priority: P1)

As a household member viewing the **Contacts** tab, I want to long-press the top-right `[+]` button, choose a contact from my iPhone's Contacts picker, and have it immediately saved into our household `/crm/` Markdown workspace and opened for viewing or adding `#tags` — without granting Spiti+ blanket access to my entire address book.

**Why this priority** — Typing phone numbers, emails, roles, and addresses by hand is slow and error-prone; 1-tap import after picking makes capturing contractors, doctors, teachers, and family effortless while keeping single-tap `[+]` instant for manual entry.

**Independent Test** — Open **Contacts**, tap `[+]` once to verify manual creation still opens immediately, cancel, then long-press `[+]` -> tap **Import from Contacts** -> tap a synthetic contact in the system Contacts picker -> confirm Spiti+ saves `/crm/<sluggified-name>.md` immediately and navigates straight to the contact detail screen with working Call/Email pills and Markdown editor.

**Acceptance Scenarios**:

1. **Given** the user is on the **Contacts** tab, **when** they tap the top-right `[+]` button, **then** the blank **New Contact** form opens immediately (preserving existing behavior).
2. **Given** the user is on the **Contacts** tab, **when** they long-press the top-right `[+]` button, **then** a native iOS menu opens offering **Import from Contacts**.
3. **Given** the user chooses **Import from Contacts**, **when** the system Contacts picker appears, **then** no full-address-book permission prompt is shown and Spiti+ receives only the single contact the user taps.
4. **Given** the user taps a contact in the system picker, **when** the picker dismisses, **then** Spiti+ immediately writes `/crm/<sluggified-name>.md` with valid YAML frontmatter (`Created by`, `phone`, `email`, `role`, `address` where present) and Markdown body (heading plus any secondary phones/emails/addresses/websites), syncs automatically via the existing workspace store, and navigates directly into the new contact screen where the user can call, email, edit fields, or add `#tags`.
5. **Given** the user cancels or swipes away the system Contacts picker, **then** no file is created in `/crm/` and no workspace edit or sync occurs.

---

### User Story 2 — Discoverable Import on Empty Contacts & Accessibility Support (Priority: P2)

As a household member with no contacts saved yet—or using VoiceOver, iPad, or Mac—I want to discover and trigger **Import from Contacts** without relying exclusively on remembering a hidden long-press gesture.

**Why this priority** — Long-press on a toolbar icon is a fast power gesture, while an empty list and assistive technologies need an explicit, labeled path to the same flow.

**Independent Test** — On an empty workspace's **Contacts** tab, verify both **Add Contact** and **Import from Contacts** actions are visible and functional; verify VoiceOver exposes **Import from Contacts** on the `[+]` toolbar button.

**Acceptance Scenarios**:

1. **Given** `/crm/` has zero contacts, **when** the user opens the **Contacts** tab, **then** the empty state offers **Add Contact** (primary) and **Import from Contacts** (secondary).
2. **Given** VoiceOver is active on the **Contacts** tab, **when** focus lands on the `[+]` toolbar button, **then** VoiceOver announces the button and provides an accessible **Import from Contacts** action.

---

### Edge Cases

- **Duplicate contact name**: If `/crm/<slug>.md` already exists, `WorkspaceStore.availablePath` saves the newly imported contact to `/crm/<slug>-2.md` (never overwriting an existing household contact).
- **Organization-only contact**: A business entry (e.g., `Acme Plumbing` with empty first/last name) uses the organization name as the contact's title without duplicating it into the `role` field.
- **Multiple phone numbers / emails / addresses / websites**: The first non-empty phone, email, and postal address populate `phone`, `email`, and `address` YAML frontmatter fields (powering 1-tap `Call` / `Email` pills and search); additional phones, emails, addresses, and websites are formatted as concise bullet lines in the Markdown body so nothing is silently dropped.
- **Multi-line postal address**: Line breaks from `CNPostalAddressFormatter` are normalized to single-line comma-separated text (`", "`) so YAML frontmatter stays valid single-line scalars editable by `NoteDocument`.
- **Unfetched / restricted contact notes**: Spiti+ never reads `CNContact.note` (`CNContactNoteKey`), preventing `CNPropertyNotFetchedException` crashes and avoiding the restricted Apple `com.apple.developer.contacts.notes` entitlement.
- **Minimal contact**: A contact with only a phone number or email and no name falls back to that phone or email as the contact's title (or `"Imported Contact"` if completely empty).
- **Offline device**: Contact import works 100% offline using on-device Contacts and local SQLite/folder storage; created `/crm/*.md` files sync automatically once reconnected.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: The Contacts toolbar `[+]` control MUST preserve single-tap creation of a blank **New Contact** sheet and open a native iOS menu on long-press containing **Import from Contacts**.
- **FR-002**: Selecting **Import from Contacts** MUST present Apple's out-of-process `CNContactPickerViewController` without requesting `CNContactStore` authorization or adding `NSContactsUsageDescription`.
- **FR-003**: Selecting a contact MUST map available `CNContact` fields into an `ImportedContact` payload (`name`, `role`, `phone`, `email`, `address`, `notes`), save `/crm/<slug>.md` immediately via `WorkspaceStore.createContact`, and navigate directly to the new contact document.
- **FR-004**: Every `CNContact` property read MUST verify `isKeyAvailable` and MUST NOT read `CNContactNoteKey`.
- **FR-005**: `WorkspaceStore.createContact` MUST support an optional single-line `address` YAML frontmatter property while keeping `/crm/<slug>.md` human-readable and backward-compatible with `NoteDocument`, `WorkspaceIndex`, and `ContactHeaderCard`.
- **FR-006**: Cancelling the system picker MUST leave the workspace unchanged.
- **FR-007**: The Contacts empty state MUST offer **Import from Contacts** alongside **Add Contact**, and the `[+]` toolbar button MUST expose **Import from Contacts** cleanly to VoiceOver.
- **FR-008**: The feature MUST compile and function cleanly on iPhone, iPad (iOS 17.5+), and Mac Catalyst (macOS 14.5+) without new App Sandbox or Contacts entitlements.

### Key Entities

- **ImportedContact**: Pure in-memory value extracted from a picked `CNContact` (`name`, `role`, `phone`, `email`, `address`, `notes`) and passed directly to `WorkspaceStore.createContact`.
- **Contact Markdown Record (`/crm/<slug>.md`)**: Existing household CRM document with YAML frontmatter (`Created by`, `phone`, `email`, `role`, `address`) and Markdown body notes + inline `#hashtags`.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: Tapping `[+]` opens the blank **New Contact** form in 1 tap; long-pressing `[+]` -> **Import from Contacts** opens the system picker with zero permission dialogs.
- **SC-002**: Tapping a synthetic contact in the system picker saves `/crm/<slug>.md` immediately and opens the contact detail screen with accurate name, role/company, clickable `Call`/`Email` pills, single-line `address`, and any secondary numbers/emails/URLs in the Markdown body.
- **SC-003**: Unit tests cover full, organization-only, multi-value, multi-line address, minimal, and duplicate-name contact mappings with zero real-user data.
- **SC-004**: UI review tests on a compact iPhone simulator pass in Light/Standard and Dark/Accessibility-XXXL with zero `performAccessibilityAudit()` regressions, and Mac Catalyst builds cleanly.
