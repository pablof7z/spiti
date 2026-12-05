# Data Model: Household Notes Native UI/UX Conformance

**Feature**: `004-ios-native-ui-audit` · **Date**: 2026-12-05

No persisted checkpoint schema, backend storage, or wire protocol fields change. This feature introduces presentation-layer value types and debug-simulator-only review scenario enums strictly inside `apps/ios/HouseholdNotes/`.

## Entities

### 1. `NoteSummary` (derived presentation model)

Derived purely from an existing `LocalNote` and its current text (`store.text(for: note.id)`).

| Field | Type | Constraints / Derivation |
|-------|------|--------------------------|
| `title` | `String` | First line (split on newlines) with leading/trailing whitespace trimmed that is non-empty; defaults to `"Untitled"` if none exists. Never empty or whitespace-only. |
| `preview` | `String?` | Second distinct non-empty trimmed line after `title`, or `nil` when fewer than two non-empty lines exist. |
| `syncIndicator` | `NoteSyncIndicator` | `.none` when `!showsApproval` or `!note.pending`; `.needsAttention` when `showsApproval && note.pending && note.blocked`; `.waiting` when `showsApproval && note.pending && !note.blocked`. |

### 2. `NoteSyncIndicator` (enum)

| Case | Label | Symbol | Accessibility / Visual Role |
|------|-------|--------|-----------------------------|
| `.none` | `nil` | `nil` | No badge rendered |
| `.waiting` | `"Waiting to sync"` | `"arrow.up.circle"` | Secondary status |
| `.needsAttention` | `"Needs attention"` | `"exclamationmark.triangle.fill"` | High-contrast warning status |

### 3. `NotesInvite` extraction helper (stateless parser extension)

Extends `NotesInvite` without altering `NotesInvite.name` (`1...240` UTF-8 bytes), `NotesInvite.credential` (`43` URL-safe bytes), or `NotesInvite.link` encoding.

| Operation | Input | Output / Validation Rule |
|-----------|-------|--------------------------|
| `NotesInvite.extract(from:)` | `String` (raw clipboard text) | Returns the first `URL` for which `NotesInvite(url:) != nil` (either the full trimmed string or a whitespace-delimited token with trailing sentence punctuation stripped), or `nil` if none matches. |
| `NotesInvite.maxNameUTF8Bytes` | Constant `Int` | `240` — shared between `NotesInvite.init?(name:credential:)` and `ShareInviteView` inline validation so UI feedback matches parser rules exactly. |

### 4. `AppLoadState` (startup presentation state)

Replaces optional `SyncCoordinator?` in `HouseholdNotesApp`.

| State | Meaning | Transitions |
|-------|---------|-------------|
| `.loading` | Initial state before `openNotes()` completes on launch | -> `.ready(SyncCoordinator)` on success; -> `.failed` if `NoteStore` initialization throws |
| `.ready(SyncCoordinator)` | Normal interactive app state | Terminal for the session |
| `.failed` | Local checkpoint could not be opened | -> `.loading` -> `.ready` or `.failed` when user taps `"Try again"` |

### 5. `UIReviewScenario` (compiled only under `#if DEBUG && targetEnvironment(simulator)`)

Parsed from `ProcessInfo.processInfo.environment["HOUSEHOLD_NOTES_UI_REVIEW_SCENARIO"]`.

| Value | Effect |
|-------|--------|
| `nil` | Normal local review app flow |
| `"invite-welcome"` | Displays `InviteWelcomeView` with synthetic `accept` handler for UI/accessibility review |
| `"share-invite"` | Displays `ShareInviteView` inside `NavigationStack` with a synthetic 43-character token (`AAA...`) |
| `"save-failure"` | Uses a `NoteStore` wrapper whose writes succeed for note creation and fail on subsequent edits until the user taps `"Retry"` (which clears the simulated fault and succeeds) |
