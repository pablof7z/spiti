# UI & Module Contracts: Import Contact from iPhone

## 1. Contacts Toolbar `[+]` Control (`ContactsTabView`)

- **Control**: `Menu(content:label:primaryAction:)` inside `ToolbarItem(placement: .topBarTrailing)`
- **Label**: `Label("Add Contact", systemImage: "plus")`
- **Accessibility Identifier**: `add-contact-button` (preserved for backward compatibility with existing UI tests)
- **Interactions**:
  - **Single tap / primary click**: Sets `showingNewContact = true` -> presents blank `NewContactSheet`.
  - **Long-press / secondary menu**: Displays native iOS menu containing:
    - `Button("Import from Contacts", systemImage: "person.crop.circle.badge.plus")` with accessibility identifier `import-contact-menu-button` -> sets `showingContactPicker = true`.
  - **VoiceOver**: Exposes `.accessibilityAction(named: "Import from Contacts")` and `.accessibilityHint("Double-tap to add a contact, or use Actions to import from Contacts.")`.

## 2. Contacts Empty State (`ContactsTabView`)

When `index.contacts.isEmpty`:
- Primary button: `Add Contact` (`.buttonStyle(.borderedProminent)`, identifier `empty-add-contact`) -> opens blank `NewContactSheet`.
- Secondary button: `Import from Contacts` (`.buttonStyle(.bordered)`, identifier `empty-import-contact`) -> opens `CNContactPickerViewController`.

## 3. `ContactPickerPresenter` (`apps/ios/Spiti/ContactImporter.swift`)

```swift
struct ContactPickerPresenter: UIViewControllerRepresentable {
    @Binding var isPresented: Bool
    let onSelect: (ImportedContact) -> Void
}
```

**Behavioral guarantees**:
- Attached via `.background(ContactPickerPresenter(isPresented: $showingContactPicker) { imported in ... })`.
- Does **not** call `CNContactStore.requestAccess` or require `NSContactsUsageDescription`.
- Configures `picker.predicateForSelectionOfContact = NSPredicate(value: true)` and implements only `contactPicker(_:didSelect:)` and `contactPickerDidCancel(_:)` (omitting `didSelectContactProperty:`) so tapping a contact returns the full `CNContact` in one tap.
- Holds a strong reference to `Coordinator` across the picker's lifetime (required for iOS and Mac Catalyst).
- Waits for `picker`'s dismissal transition to complete before setting `isPresented = false` and invoking `onSelect(imported)` so SwiftUI pushes the created contact destination cleanly.
- Handles interactive swipe-down dismissal via `UIAdaptivePresentationControllerDelegate.presentationControllerDidDismiss` so `isPresented` never gets stuck `true`.

## 4. `ContactImportMapper` (`apps/ios/Spiti/ContactImporter.swift`)

```swift
struct ImportedContact: Equatable {
    let name: String
    let role: String
    let phone: String
    let email: String
    let address: String
    let notes: String
}

enum ContactImportMapper {
    static func extract(from contact: CNContact) -> ImportedContact
}
```

**Behavioral guarantees**:
- Pure, deterministic, side-effect-free conversion from `CNContact` to `ImportedContact`.
- Guards every `CNContact` property with `isKeyAvailable` and **never** accesses `CNContactNoteKey`.
- Collapses multi-line postal addresses into single-line comma-separated strings safe for `NoteDocument.settingProperty`.
- Preserves extra phones, emails, addresses, and websites in `notes` as Markdown bullets.

## 5. Immediate Save Handoff (`ContactsTabView`)

When `ContactPickerPresenter.onSelect` fires with `imported`:
```swift
let createdPath = store.createContact(
    name: imported.name,
    phone: imported.phone,
    email: imported.email,
    role: imported.role,
    address: imported.address,
    notes: imported.notes
)
navPath.append(.file(path: createdPath, autoFocus: false))
```
- `NewContactSheet` remains unchanged for manual creation via single-tap `[+]`.

## 6. `WorkspaceStore.createContact` (`apps/ios/Spiti/WorkspaceStore.swift`)

```swift
@discardableResult
func createContact(
    name: String,
    phone: String = "",
    email: String = "",
    role: String = "",
    address: String = "",
    notes bodyNotes: String = ""
) -> String
```

- Backward-compatible default `address: String = ""` preserves all existing call sites and tests.
- Normalizes `address` to a single trimmed line and writes `address:` to YAML frontmatter when non-empty.
