# Feature Specification: Household Notes Native UI/UX Conformance

**Feature Branch**: `master`

**Created**: 2026-12-05

**Status**: Draft

**Input**: [Assessment decision](../../.specify/assessments/ios-native-ui-audit/decision.md) — Option B: Native UI/UX Conformance and Expanded Simulator Review based on repository native UI guidelines, UX heuristics, and Apple HIG standards.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Start, find, and edit notes with immediate clarity (Priority: P1)

A household member opens Household Notes on their phone to start a new note, scan existing notes, or recover from a save or sync hiccup. Every state tells them clearly what is happening and what action they can take next.

**Why this priority**: Opening, finding, and writing notes—and trusting that drafts are safe when saves or sync fail—is the core daily task of the app.

**Independent Test**: Launch the app with an empty store, create a note from the empty state, enter multi-line text, dismiss the keyboard, return to the list, search for the note, and trigger a synthetic local save failure to verify recovery messaging and retry.

**Acceptance Scenarios**:

1. **Given** the notes list is empty, **When** a household member opens the app, **Then** the empty screen explains that no notes exist yet and presents a primary action to create a new note directly in view (in addition to the top toolbar compose action).
2. **Given** a household member creates a new blank note, **When** the editor opens, **Then** the writing area is immediately focused with a subtle writing prompt so typing starts without an extra tap, and a clear Done action is visible while editing to dismiss the keyboard.
3. **Given** the notes list contains notes (including a note whose first line is blank or whitespace and a note with multiple lines), **When** the user views the list, **Then** whitespace-only first lines fall back to "Untitled", multi-line notes display a concise single-line preview beneath the title, notes with blocked sync changes are clearly distinguished from notes waiting to sync, and the user can filter notes locally by text.
4. **Given** creating a note, saving an edit locally, or initializing local storage fails, **When** the error occurs, **Then** the app displays plain-language feedback explaining the issue (and confirming that an unsaved editor draft remains intact) alongside a direct Retry action, and normal startup never flashes an error state while storage is still loading.

---

### User Story 2 - Read and collaborate comfortably at every text size and appearance (Priority: P1)

Two or more household members open the same shared note while one participant uses Dark Mode and the largest accessibility text size. Collaborator indicators, names, and selections remain legible, properly proportioned, and accessible to screen readers.

**Why this priority**: The baseline visual audit revealed severe Dynamic Type clipping of toolbar avatars and complete disappearance of inline collaborator name tags at largest accessibility text sizes, directly breaking live collaboration usability.

**Independent Test**: Open a note with active synthetic collaborators in both Light Mode at standard text size and Dark Mode at the largest accessibility text size on a compact phone screen; verify toolbar avatars, inline collaborator name tags, and the people-in-note list visually and via automated accessibility audit.

**Acceptance Scenarios**:

1. **Given** a shared note has active collaborators while the device is set to the largest accessibility text size, **When** the user views the editor, **Then** the collaborator avatars in the top bar remain circular, unclipped, and within the navigation bar height without obscuring the header.
2. **Given** more than two remote collaborators are viewing the same note, **When** the user views the top bar, **Then** the avatar group displays an overflow count indicating additional participants, and opening the people list reveals every participant.
3. **Given** a user opens the people-in-note list, **When** the list is displayed in Light or Dark Mode, **Then** every participant name (identifying the current user) renders at full readable contrast next to a color indicator matching their cursor and highlight color.
4. **Given** a remote collaborator types near the bottom or edge of the editor at the largest accessibility text size, **When** their cursor and inline name tag render, **Then** the inline name tag scales within a readable cap so it remains visible inside the viewport without colliding with the local cursor, while preserving the full collaborator name for screen readers.

---

### User Story 3 - Configure display name and onboard household devices without guesswork (Priority: P2)

A household member updates their display name in Settings, shares an invite with another member, or joins the household on a new device via QR code or pasted link, receiving clear labels, guidance, and error feedback throughout.

**Why this priority**: Settings and invite onboarding are the trust and access entry points for every household participant; silent paste failures, unlabeled fields, and hidden QR accessibility block setup.

**Independent Test**: Open Settings with an empty and a saved display name, test keyboard submission and dirty-state button behavior; open Invite Welcome at largest accessibility text size and paste both invalid text and a valid invite link; open Share Invite to verify guidance, name-limit validation, and screen-reader accessibility of the QR code.

**Acceptance Scenarios**:

1. **Given** a household member opens Settings when a display name is already saved, **When** they view the form, **Then** the display-name field retains a visible label identifying its purpose, the Save action looks clearly interactive and is disabled until the name is non-blank and changed, pressing the keyboard submit key saves the change, and any previous save confirmation clears once the user edits the name again.
2. **Given** an unapproved device shows the Invite Welcome screen on a compact phone at the largest accessibility text size, **When** the user views or scrolls the screen, **Then** all explanatory text and both primary actions (Scan QR code and Paste invite link) remain reachable without clipping.
3. **Given** a household member taps Paste invite link on the Invite Welcome screen, **When** the clipboard contains plain text that is not a valid invite link, **Then** the app shows a clear error message explaining how to proceed instead of failing silently; when the clipboard contains a valid invite link (including surrounded by message text), the app accepts it.
4. **Given** a household member opens Share Invite, **When** the recipient name is empty or exceeds the maximum allowed length, **Then** concise inline guidance explains what is required to generate an invite; when valid, the generated QR code is exposed to screen readers with a descriptive label, and already-configured invite notices refer to "this device" rather than assuming a phone.

---

### User Story 4 - Navigate naturally across phone and tablet with native ergonomics and verified review coverage (Priority: P3)

A household member uses Household Notes on either a phone or a tablet (including with an external keyboard), experiencing native platform layout adaptation, subtle tactile confirmations, and repeatable visual and accessibility verification across all critical flows.

**Why this priority**: Tablet adaptation and expanded review coverage close the remaining platform-conformance and quality-gate gaps left open after the initial workflow setup.

**Independent Test**: Run the automated review flows on both a compact phone simulator and a tablet simulator in Light/Standard and Dark/Accessibility-XXXL configurations, confirming side-by-side tablet navigation, keyboard shortcut bindings, and zero unexempted accessibility audit failures across solo notes, live collaboration, invites, and error recovery.

**Acceptance Scenarios**:

1. **Given** a household member opens the app on a regular-width tablet, **When** viewing their notes, **Then** the notes list and active note appear in a two-column split layout with a clear placeholder when no note is selected, while compact phone layouts preserve single-column push navigation.
2. **Given** a household member uses a hardware keyboard or triggers save/error outcomes on a supported device, **When** they press standard shortcuts for New Note or Settings, or complete a save or hit an error, **Then** the corresponding action triggers reliably and outcomes provide subtle tactile confirmation where appropriate.
3. **Given** a developer or reviewer runs the automated UI review suite using synthetic data, **When** the suite executes on compact phone and tablet configurations, **Then** it exercises solo notes, live collaboration, invite onboarding/sharing, and local save failure recovery, capturing screenshots and passing automated accessibility audits with zero unexempted issues.

---

### Edge Cases

- What happens when a note contains only spaces or blank lines on its first line, followed by text on line two? The title displays the first non-empty trimmed line (or "Untitled" if the entire note is blank), and the preview shows the next distinct non-empty line if one exists.
- What happens when a user searches the notes list and no notes match the query? The list shows a clear "No matching notes" empty-search state rather than the "No notes" onboarding empty state.
- What happens when a user switches from an open note to another note in tablet split view while editing? Pending local edits save cleanly and the newly selected note opens without losing draft text or leaking live-collaboration state from the previous note.
- What happens when camera access is restricted by device policy (not merely denied) on the Invite Welcome screen? The error message directs the user to use the invite link without offering a dead-end Settings prompt that cannot unlock restricted hardware.
- What happens when a review fixture flag is absent (or in Staging/Release builds)? Synthetic review states (live peer fixture, synthetic invite/error preview modes) are completely inactive so real household data and credentials are never affected.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: The empty notes state MUST display concise guidance and a direct primary action to create a new note in addition to the navigation bar compose action.
- **FR-002**: Each note row in the notes list MUST derive its title from the first non-empty trimmed line (falling back to "Untitled" when blank), display a single-line secondary preview of the next non-empty line when available, and clearly distinguish notes whose sync is blocked from notes waiting to sync.
- **FR-003**: The notes list MUST support local text filtering across loaded notes when notes are present, displaying a dedicated empty-search message when a query matches no notes.
- **FR-004**: Opening a newly created blank note MUST place immediate input focus in the writing area, display a non-intrusive writing prompt while empty without altering the stored note text, and provide a visible Done action in the top bar while editing to dismiss the keyboard.
- **FR-005**: Local save failures inside the editor, note-creation failures on the list, and local storage startup failures MUST present plain-language error feedback explaining that unsaved drafts remain intact (where applicable) along with a direct Retry action; startup MUST distinguish loading from failure so an error screen never flashes during normal launch.
- **FR-006**: Collaborator avatars in the editor top bar MUST remain circular, legible, and bounded within navigation bar dimensions at all Dynamic Type sizes, and MUST display a `+N` overflow indicator when more than two remote collaborators are present.
- **FR-007**: The people-in-note list MUST display every participant at full readable contrast in both Light and Dark appearances alongside a visual color indicator matching their assigned collaborator color, identifying the current device's user.
- **FR-008**: Remote collaborator inline name tags in the editor MUST scale within a bounded maximum text size and adapt placement/truncation so they remain visible inside the viewport at the largest accessibility text sizes while preserving full collaborator names for assistive technologies.
- **FR-009**: The Settings screen MUST always show a visible label for the display name field (even when populated), style the Save action as a clearly interactive high-contrast control that is disabled when blank or unchanged from the saved value, allow saving via the keyboard submit action, and clear stale save-confirmation text when the user edits the field.
- **FR-010**: The Invite Welcome screen MUST scroll vertically so all content and actions stay reachable on compact screens at the largest accessibility text sizes, MUST extract valid invite links from pasted text or report a clear error when pasted clipboard content is invalid, MUST handle restricted camera access accurately, and MUST use device-agnostic wording ("this device") in invite status messages.
- **FR-011**: The Share Invite screen MUST display concise inline guidance before a valid invite is generated (including feedback when a recipient name exceeds the length limit), support keyboard submission/dismissal, and expose the generated QR code to screen readers with a descriptive accessible label.
- **FR-012**: On regular-width tablet layouts, the app MUST adapt to a two-column split layout (notes list alongside the open note, with a clear placeholder when none is selected), while preserving single-column push navigation on compact phone layouts.
- **FR-013**: Primary navigation actions (New Note, Settings) MUST expose standard hardware keyboard shortcuts, and key user confirmations and error outcomes MUST trigger subtle native tactile feedback.
- **FR-014**: The automated UI review suite MUST verify solo note workflows, live collaboration (including automated accessibility auditing), invite onboarding/sharing, and local save failure recovery using isolated synthetic data only, without exposing synthetic fixtures outside debug simulator review runs.

### Key Entities *(include if feature involves data)*

- **Note summary (presentation view)**: Derived display representation of an existing local note consisting of trimmed title, optional body preview line, and sync/attention status (`synced`, `waiting`, `needs attention`). No persisted schema changes are required.
- **Collaborator identity indicator**: Consistent visual mapping from a participant's display name to a color indicator used across top-bar avatars, the people-in-note list, inline cursors, and transient highlights.
- **Synthetic review scenario**: Debug-simulator-only configuration selecting isolated synthetic states (empty/populated notes, live collaborator presence, invite onboarding/sharing, or simulated local save failure) so automated UI reviews exercise every critical surface without touching real household data or credentials.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: Post-remediation heuristic evaluation against the repository UX Heuristics framework achieves a score of at least **9/10** with **0** Severity 3+ (Major or Catastrophic) issues and at most 1 minor diagnostic gap (up from 4/10 baseline).
- **SC-002**: Post-remediation native design evaluation against the repository iOS HIG framework achieves a score of at least **9/10** with all 6 Quick Diagnostic checks passing (up from 5/10 baseline).
- **SC-003**: Automated accessibility audits pass with **0** unexempted failures across Notes list (empty and populated), Editor (solo, save-failure recovery, and live collaboration), Settings, Invite Welcome, and Share Invite in both Light Mode at standard text size and Dark Mode at the largest accessibility text size.
- **SC-004**: Visual inspection of exported screenshots from both a compact phone simulator (375pt width) and a tablet simulator confirms **0** clipped avatars, **0** vanished collaborator tags, **0** unlabeled inputs, **0** clipped onboarding controls, and legible contrast in Light and Dark appearances.
- **SC-005**: **100%** of existing unit tests and expanded UI review tests pass with zero regressions to offline durability, sync state handling, or live collaboration editing.

## Assumptions

- All changes remain strictly inside the iOS app and its test targets; backend services, sync wire contracts, live collaboration wire contracts, and invite payload formats remain completely unchanged.
- Local note search filters only the notes already stored on the device in memory and requires no backend search endpoint or persistent index.
- Custom app icon and visual brand identity artwork remain out of scope for this conformance pass and will be addressed separately when the project owner supplies branding direction.
- Existing pilot non-goals from `specs/002-collaborative-ios-notes/spec.md` (no note deletion, rich text/Markdown formatting, folders/tags, attachments, or public sharing) remain unchanged.
- All simulator verification runs on disposable audit simulators so the staging build installed on the paired `Household Notes UI Review` simulator remains untouched.
