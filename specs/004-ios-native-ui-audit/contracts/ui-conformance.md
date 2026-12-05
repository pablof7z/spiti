# UI Conformance Contract: Household Notes iOS

**Feature**: `004-ios-native-ui-audit` · **Date**: 2026-12-05

This contract specifies the observable native UI, accessibility, and interaction guarantees for every Household Notes iOS screen on iOS 17+.

## 1. App Startup (`HouseholdNotesApp`)

- On cold start, render `ProgressView("Opening notes…")` while storage initializes; never flash an error view during normal launch.
- If local storage fails to open, render `ContentUnavailableView` titled `"Notes unavailable"` with plain-language explanation and a `"Try again"` button.

## 2. Notes List (`NotesView`)

- **Navigation**: `NavigationStack` on `.compact` horizontal size class; `NavigationSplitView` on `.regular` horizontal size class with a `"Select a note"` `ContentUnavailableView` detail placeholder when no note is selected.
- **Toolbar**: Leading `"Settings"` (`gearshape`, `⌘,`); Trailing `"New note"` (`square.and.pencil`, `⌘N`).
- **Empty State**: `ContentUnavailableView` with `"No notes"`, concise offline description, and a prominent `"Create note"` primary button.
- **Search**: Native `.searchable(text: $searchQuery, prompt: "Search notes")` filtering notes by full text case-insensitively; displays `ContentUnavailableView.search(text: searchQuery)` when no notes match.
- **Row Anatomy**:
  - Title: `NoteSummary.title` (`.body`, `.lineLimit(typeSize.isAccessibilitySize ? nil : 2)`).
  - Preview: `NoteSummary.preview` if present (`.subheadline`, `.secondary`, `.lineLimit(typeSize.isAccessibilitySize ? 2 : 1)`).
  - Sync badge: `NoteSummary.syncIndicator` when non-`.none`, distinguishing `"Waiting to sync"` from `"Needs attention"`.
- **Bottom Status / Creation Error**:
  - When `store.creationFailed` is true, display an error banner with warning icon, `"Couldn’t create the note."`, and a `"Retry"` button.
  - Otherwise, when `showsApproval` is true, show `sync.status.label` in the list bottom bar (`accessibilityIdentifier("sync-status")`).

## 3. Note Editor & Live Collaboration (`NoteDetail` + `CollaborativeNoteEditor`)

- **Auto-Focus & Placeholder**: Newly created blank notes focus `UITextView` automatically; empty notes show a non-interactive, accessibility-hidden `"Start writing…"` label that never mutates `textView.text`.
- **Keyboard Dismissal**: While the editor is focused, show a `"Done"` button in `.topBarTrailing` to resign first responder.
- **Save Failure Recovery**: When `store.didFailSave(id)` is true, display a high-contrast recovery banner explaining `"Couldn’t save changes"` and `"Your text is still here. Retry to save it to this device."` with a `"Retry"` button.
- **Actionable Sync Errors**: Inside `NoteDetail`, surface sync bar only when `sync.status` requires user action (`.requestTooLarge`, `.invalidRequest`, `.incompatibleState`), keeping quiet `"Up to date"` chrome out of the keyboard area.
- **Collaborator Avatars**: Bounded circular avatars (diameter `28pt`, clamped Dynamic Type inside the toolbar capsule) showing local initial + up to 2 remote peers + `+\(overflow)` badge when `peers.count > 2`.
- **People in Note Menu**: Native `Menu` accessible as `"People in note"` with `.accessibilityValue` naming every participant. Menu items render at full contrast with each participant's matching color swatch (`CollaboratorColor.forName`).
- **Inline Caret Name Tag**: Font scaled via `UIFontMetrics(forTextStyle: .caption1)` capped at `18pt`, subtle collaborator border, truncated cleanly at narrow/large sizes, and clamped inside the visible editor viewport so it never silently vanishes at `AXXXL`.

## 4. Settings (`SettingsView`)

- Visible `"Display name"` label always rendered above the `TextField` in high-contrast primary style.
- `TextField` configured with `.textContentType(.name)`, `.textInputAutocapitalization(.words)`, `.submitLabel(.done)`, `.onSubmit(saveName)`, and accessible as `"Display name"`.
- `"Save name"` styled with `.buttonStyle(.borderedProminent)` (passing Light and Dark contrast audits), disabled when trimmed input is empty or unchanged from `store.displayName`.
- Save confirmation (`"Name saved"`) clears automatically when the user edits the name away from the saved value.
- Subtle `.sensoryFeedback(.success / .error)` on save outcomes.

## 5. Invites (`InviteWelcomeView` + `ShareInviteView`)

- **`InviteWelcomeView`**: Vertically scrollable (`ScrollView`), accessible at `AXXXL` on 375×667pt screens; `PasteButton` extracts invite URLs via `NotesInvite.extract(from:)` and surfaces an alert when pasted text contains no valid invite; camera `.restricted` status shows accurate non-Settings guidance; already-configured alert says `"This device is already set up."`.
- **`ShareInviteView`**: Displays contextual guidance when recipient name is empty or exceeds `240` UTF-8 bytes; supports `.submitLabel(.done)`; `InviteQRCode` uses `Image(code, scale: 1, label: Text(...))` so VoiceOver reads it cleanly.
