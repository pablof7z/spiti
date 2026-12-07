# Research & Technical Decisions: Household Notes Native UI/UX Conformance

**Feature**: `004-ios-native-ui-audit` · **Date**: 2026-12-05

## 1. Settings Field Labeling and Save Action Contrast

- **Decision**: Render an explicit `.subheadline.weight(.medium)` `.foregroundStyle(.primary)` `"Display name"` label above the `TextField` inside the Settings `Form` section, style `"Save name"` with `.buttonStyle(.borderedProminent)` (tinted with an accessible high-contrast color verified by `performAccessibilityAudit()`), disable `"Save name"` when the trimmed name is empty or matches `store.displayName`, support `.submitLabel(.done)` / `.onSubmit`, and clear `"Name saved"` whenever the user edits the field away from the saved value.
- **Rationale**: In commit `ccdf5bf`, removing the `"This device"` section header and tinting `"Save name"` with `.primary` satisfied the initial contrast check on iOS 26.5, but left populated Settings showing two visually identical plain text rows (`Alex` / `Save name`). An explicit primary-contrast label keeps WCAG 3.3.2 compliance when the field is populated, and `.borderedProminent` restores unmistakable native button affordance while passing contrast audits in Light and Dark modes.
- **Alternatives considered**:
  - `LabeledContent` with inline `TextField`: compresses text horizontally on 375pt iPhone SE at `accessibilityExtraExtraExtraLarge`.
  - Plain system-blue text button: previously triggered `Contrast nearly passed` in Light Mode on iOS 26.5.

## 2. Empty Notes CTA Without Breaking Existing XCUITest Selectors

- **Decision**: Upgrade `NotesView` empty state to `ContentUnavailableView` with title `"No notes"`, concise offline-ready description, and a `.borderedProminent` `"Create note"` button, while keeping the top-right toolbar compose button labeled `"New note"`.
- **Rationale**: Fulfils `apps/ios/DESIGN.md` ("Keep compose easy to find on an empty list. Use `ContentUnavailableView` for a meaningful empty state") and avoids XCUITest selector ambiguity with `app.buttons["New note"]`.
- **Alternatives considered**:
  - Labeling the empty-state button `"New note"`: causes `app.buttons["New note"]` to match two elements in UI tests.
  - Leaving `ContentUnavailableView` without an action: fails UX Heuristics Quick Diagnostic ("Is the main action obvious?").

## 3. Collaborator Avatars, People Menu Colors, and Inline Caret Tag at Large Dynamic Type

- **Decision**:
  1. Bound toolbar avatar diameter to `28pt` (with clamped inner Dynamic Type) and render a `+N` circular overflow indicator when `peers.count > 2`, while preserving full participant lists in `.accessibilityValue` and the menu.
  2. Render each `"People in note"` `Menu` entry as a `Button` with a `Label` pairing the participant name (`"\(localName) (you)"` / `peer.peer.name`) with an `.alwaysOriginal` circular color swatch image generated from `CollaboratorColor.forName(_:)`.
  3. Cap the inline caret name tag font via `UIFontMetrics(forTextStyle: .caption1).scaledFont(for: .systemFont(ofSize: 12, weight: .semibold), maximumPointSize: 18)`, add a subtle collaborator-tinted border, and clamp tag Y-placement inside the visible viewport instead of dropping the tag when near the bottom edge.
- **Rationale**: Baseline Dark Mode AXXXL screenshots (`663D6010`) showed unclamped `@ScaledMetric` avatars clipping into rectangles inside the 44pt navigation bar and Marina's inline tag disappearing completely near the keyboard. `Button` items with `.alwaysOriginal` UIImage swatches render at full primary contrast in SwiftUI `Menu` (unlike bare `Text`, which iOS dims to disabled gray) and preserve exact XCUITest/VoiceOver labels (`"Marina"`, `"Pablo (you)"`).
- **Alternatives considered**:
  - Custom `.popover` for People list: adds modal chrome and changes existing `Menu` interaction and test selectors unnecessarily.
  - Leaving `UIFont.preferredFont(forTextStyle: .caption1)` uncapped: fails `specs/003-live-note-collaboration/contracts/editor.md` at AXXXL.

## 4. Editor Auto-Focus, Placeholder, and Keyboard Dismissal

- **Decision**: Pass `autoFocus: Bool` (true only for newly created blank notes) and a `dismissFocusTrigger: Int` + `onFocusChange: (Bool) -> Void` callback into `CollaborativeNoteEditor`. Render a non-interactive, accessibility-hidden `UILabel` placeholder (`"Start writing…"`) aligned to `UITextView` text insets when `textView.text` is empty, and show a top-right `"Done"` toolbar button while the editor is first responder.
- **Rationale**: Matches Apple Notes and `apps/ios/DESIGN.md` ("Give the text the space and focus needed to start or resume writing") without inserting fake placeholder characters into `UITextView.text` (preserving `NoteStore` drafts, `LiveCursor` UTF-16 offsets, and `editor.value as? String` assertions).
- **Alternatives considered**:
  - SwiftUI `TextEditor`: incompatible with `003-live-note-collaboration`'s `UITextView` caret/selection geometry contract.
  - Focusing on every note open (including reopened existing notes): could obscure reading on compact phones; limiting auto-focus to newly created blank notes matches Apple Notes behavior.

## 5. Adaptive iPad Split Navigation

- **Decision**: Branch layout in `NotesView` using `@Environment(\.horizontalSizeClass)`: keep `NavigationStack(path: $path)` for `.compact` (iPhone) and use `NavigationSplitView` with list selection and a `"Select a note"` `ContentUnavailableView` detail placeholder for `.regular` (iPad), keying `NoteDetail` with `.id(selectedID)` so switching notes cleanly resets `LiveNoteSession`.
- **Rationale**: Preserves zero-risk, identical single-column push navigation on iPhone while delivering native two-column Apple Notes ergonomics on iPad.
- **Alternatives considered**:
  - Unconditional `NavigationSplitView` on all size classes: changes compact navigation bar and back-button behavior across iOS versions and risks unnecessary churn on iPhone UI tests.

## 6. Resilient Invite Paste and Accessible QR Code

- **Decision**: Add `NotesInvite.extract(from: String) -> URL?` to parse either a direct URL or a valid Household Notes invite URL embedded inside pasted message text, and invoke an explicit error callback when pasted clipboard text contains no valid invite link. Replace `Image(decorative: code, scale: 1)` in `InviteQRCode` with `Image(code, scale: 1, label: Text(...))` so VoiceOver reads the QR code. Wrap `InviteWelcomeView` in a `ScrollView` and handle `.restricted` camera authorization distinctly from `.denied`.
- **Rationale**: Eliminates silent paste failures (Severity 3), fixes the contradictory `Image(decorative:)` + `.accessibilityLabel` bug, and prevents button clipping on compact iPhone SE at AXXXL.
- **Alternatives considered**:
  - Requiring exact bare URL paste only: breaks the common household flow of copying a chat message containing an invite link.

## 7. Debug-Simulator-Only Review Fixtures

- **Decision**: Extend the existing `#if DEBUG && targetEnvironment(simulator)` launch-environment mechanism (`HOUSEHOLD_NOTES_UI_REVIEW_ID`, `HOUSEHOLD_NOTES_UI_REVIEW_LIVE`) with `HOUSEHOLD_NOTES_UI_REVIEW_SCENARIO` (`invite-welcome`, `share-invite`, `save-failure`) and `HOUSEHOLD_NOTES_UI_REVIEW_PEERS` (optional synthetic collaborator count) to test every screen and recovery state with isolated synthetic data.
- **Rationale**: Complies with Constitution II & V (synthetic data only, zero exposure of household data) and enables `HouseholdNotesUIReview` to audit Invite Welcome, Share Invite, Save Failure, and Live Collaboration automatically.
- **Alternatives considered**:
  - Running UI review against the `Release` build configuration: requires real Keychain credentials and risks touching real household peers or records.
