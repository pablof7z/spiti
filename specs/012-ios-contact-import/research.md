# Research & Technical Decisions: Import Contact from iPhone

## Decision 1: Out-of-Process `CNContactPickerViewController` (Zero Address Book Permission)

- **Decision**: Use `ContactsUI`'s `CNContactPickerViewController` (single-contact selection via `contactPicker(_:didSelect:)` and `predicateForSelectionOfContact = NSPredicate(value: true)`) instead of querying `CNContactStore`.
- **Rationale**: Per Apple's `ContactsUI` SDK headers (`CNContactPickerViewController.h`), the system picker runs out-of-process: Spiti+ requires **no** `NSContactsUsageDescription`, triggers **no** Contacts permission prompt, needs **no** new macOS App Sandbox address-book entitlement, and never sees any contact except the single one the user explicitly taps. This directly satisfies **Constitution Principle II (Privacy by Default)** and `ios-hig-design` (`references/privacy-permissions.md`: *"Use CNContactPickerViewController when possible (no permission)"*).
- **Alternatives considered**:
  - `CNContactStore` custom in-app contact list (rejected: requires blanket `NSContactsUsageDescription` + TCC permission prompt + denied-permission recovery UI + Mac Sandbox entitlement, violating Privacy by Default).
  - iOS 18 `ContactAccessButton` (rejected: Spiti+'s deployment target is iOS 17.5).

## Decision 2: Native Toolbar `Menu(..., primaryAction:)` for Tap + Long-Press on `[+]`

- **Decision**: Replace the plain toolbar `Button` in `ContactsTabView` with SwiftUI's `Menu(content:label:primaryAction:)` inside `ToolbarItem(placement: .topBarTrailing)`, preserving `.accessibilityIdentifier("add-contact-button")`:
  - `primaryAction`: opens blank `NewContactSheet` on single tap (100% backward-compatible with existing UX and `BlockWorkspaceWorkflowTests`).
  - `Menu` content: `Button("Import from Contacts", systemImage: "person.crop.circle.badge.plus")` triggered on long-press (or click-and-hold / secondary click on iPad/Mac).
  - Accessibility: add `.accessibilityAction(named: "Import from Contacts")` and concise `.accessibilityHint` so VoiceOver users can import without a physical long-press.
  - Empty state: add a secondary `.bordered` **Import from Contacts** button beneath **Add Contact** in `ContentUnavailableView`.
- **Rationale**: On iOS 17.5+, SwiftUI compiles `Menu(..., primaryAction:)` in `.toolbar` into native `UIBarButtonItem(primaryAction:menu:)`, delivering native system haptics, spring menu presentation, clean single `+` icon chrome (no clutter), iPad/Mac Catalyst support, and reliable `XCUITest` `.tap()` + `.press(forDuration:)` behavior.
- **Alternatives considered**:
  - Attaching `.simultaneousGesture(LongPressGesture())` to a toolbar `Button` (rejected: unreliable inside UIKit `UIBarButtonItem` on iOS 17+, lacks native menu feedback, and invisible to VoiceOver).
  - Turning `[+]` into a plain `Menu` without `primaryAction` (rejected: adds an extra tap to every manual contact creation and breaks the existing `add-contact-button` tap workflow).
  - Adding a second top-bar icon next to `[+]` (rejected: clutters the compact navigation bar and contradicts the user's explicit long-press `[+]` interaction).

## Decision 3: Dedicated UIKit Presentation Bridge (`ContactPickerPresenter`)

- **Decision**: Present `CNContactPickerViewController` via a lightweight invisible `UIViewControllerRepresentable` host (`ContactPickerPresenter`) attached with `.background(...)`, retaining a strong `Coordinator` implementing `CNContactPickerDelegate` and `UIAdaptivePresentationControllerDelegate`. On selection, extract the immutable `ImportedContact` immediately and wait for the picker's dismissal transition to finish (`transitionCoordinator` / `DispatchQueue.main.async`) before setting `isPresented = false` and delivering the selection to SwiftUI.
- **Rationale**: `CNContactPickerViewController` is a remote view controller that auto-dismisses itself on selection or cancel. Embedding it directly inside a SwiftUI `.sheet` commonly causes blank-sheet dismissal desyncs or double navigation chrome. A presenter bridge guarantees clean dismissal and navigation push on iPhone, iPad, and Mac Catalyst (where strong coordinator retention is also required to prevent dropped delegate callbacks).
- **Alternatives considered**:
  - Wrapping `CNContactPickerViewController` directly in `.sheet(isPresented:)` (rejected: known SwiftUI + remote VC dismissal desync).

## Decision 4: Immediate Save & Open Contact Detail + Safe Field Mapping (Owner Decision)

- **Decision**: Upon selecting a contact in `CNContactPickerViewController`, immediately map it via pure-Swift `ContactImportMapper.extract(from:)`, call `WorkspaceStore.createContact(name:phone:email:role:address:notes:)` to write `/crm/<slug>.md` (non-destructively suffixing `-2.md` on collision), and push `.file(path: createdPath, autoFocus: false)` onto `navPath` so the user lands directly on the contact's card + Markdown editor.
- **Rationale**:
  - Explicitly chosen by Pablo ("save immediately") for minimal friction: tapping a contact in iOS's picker finishes the import in a single step and opens the created Markdown note right away for calling, emailing, editing fields (`Edit Fields`), or adding `#tags`.
  - **Field mapping safety**: Guard every `CNContact` property with `isKeyAvailable`, **never** read `CNContactNoteKey` (which requires the restricted `com.apple.developer.contacts.notes` entitlement and throws `CNPropertyNotFetchedException` if unfetched), collapse postal address newlines into single-line `", "` for valid YAML frontmatter, avoid duplicating `organizationName` into `role` for business-only contacts, and capture secondary phones/emails/addresses/URLs as concise Markdown bullet lines in `notes` so no detail is silently lost.
  - Existing contacts are never overwritten thanks to `WorkspaceStore.availablePath`.
- **Alternatives considered**:
  - Pre-filled intermediate review sheet (`Import Contact` form) before saving (evaluated and rejected by user in favor of saving immediately).
  - Reading `CNContact.note` (rejected: crashes without restricted Apple entitlement).

## Decision 5: Pure-Swift Unit Tests + Real Simulator Picker UI Review

- **Decision**: Add `SpitiTests/ContactImportTests.swift` testing `ContactImportMapper` with in-memory synthetic `CNMutableContact` fixtures and `WorkspaceStore.createContact(..., address:)`, plus a `SpitiUIReviewTests` case exercising the real `CNContactPickerViewController` against the iOS Simulator's built-in synthetic contacts (testing both cancellation and end-to-end import -> immediate save -> contact detail + `performAccessibilityAudit()` in Light/Standard and Dark/AXXXL).
- **Rationale**: Meets **Constitution Principle V (Verification on Real Workflows)** using 100% synthetic data on disposable simulator storage with zero real contacts touched.
- **Alternatives considered**: Mocking the picker in UI tests (rejected: iOS Simulators include deterministic synthetic contacts like *Kate Bell* and *John Appleseed*, allowing true end-to-end verification of the real system picker).
