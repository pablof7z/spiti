# Feature Specification: Collaborative iOS Notes

- **Feature Branch** `master`
- **Created** 2026-12-04
- **Status** Draft
- **Input** [Assessment decision](../../.specify/assessments/collaborative-ios-notes/decision.md)

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Write a note offline (Priority: P1)

A household member opens or starts a plain-text note while disconnected and can pick up where they left off after reopening the app.

**Why this priority** — A connection should never be required to continue writing a note already on the device.

**Independent Test** — Disconnect one approved device, create a note, edit an existing note, and close and reopen the app while it is still offline.

**Acceptance Scenarios**

1. **Given** an approved device is disconnected, **when** its user creates a note and enters text, **then** the note appears in the local notes list and reopens with the saved text.
2. **Given** a previously downloaded note, **when** its user edits it offline and closes and reopens the app, **then** the note contains the local edits and those edits are shown as waiting to sync.
3. **Given** the device cannot save an edit locally, **when** its user makes the edit, **then** the app reports the save failure and keeps the text available for retry while the editor is open.

---

### User Story 2 - Catch up after independent offline edits (Priority: P1)

Two household members change different parts of a shared note while offline. When their apps reconnect, both see the same version with both changes.

**Why this priority** — Collaborators should be able to work at different times and see each other's edits without copying text between devices.

**Independent Test** — Start with two approved devices on the same staged note, take them offline, edit distinct lines, and reconnect the devices in sequence.

**Acceptance Scenarios**

1. **Given** two approved devices hold the same note, **when** they edit separate lines offline, the first device syncs and closes its app, and the second device connects later, **then** the second device sees both edits and the first also sees both when reopened online.
2. **Given** an approved device creates a note offline, **when** it reconnects with the app active and a second approved device catches up, **then** the second device sees exactly one copy of the new note.
3. **Given** a sync attempt is interrupted before the app can confirm completion, **when** the app retries after connectivity returns, **then** each change takes effect once and the app marks it synced only after confirmation.
4. **Given** a note is confirmed synced and the sync service restarts, **when** an approved device that has yet to receive that note connects, **then** it receives the confirmed text.
5. **Given** an open note with unsynced text, **when** an independent edit arrives from another device, **then** the resulting note includes both changes.

---

### User Story 3 - Recover overlapping edits (Priority: P1)

Two people replace the same text while offline. After syncing, each can see that the edits conflicted and recover either contribution from the app.

**Why this priority** — A successful sync must leave each person's work recoverable.

**Independent Test** — Have both devices replace the same sentence with different text while offline, then reconnect and open the note on both devices.

**Acceptance Scenarios**

1. **Given** two devices replace the same sentence with different wording while offline, **when** both catch up, **then** the note identifies the overlap and both wordings are available to review and reuse on either device.
2. **Given** a device removes a passage while another rewrites that passage, **when** both catch up, **then** the note identifies the overlap and lets either device recover the rewrite.
3. **Given** a conflict has been surfaced, **when** either user closes and reopens the app before reconciling the note, **then** the conflicting contributions remain available.
4. **Given** both devices have caught up to a note with an unresolved conflict, **when** the service restarts and an approved device opens that note online for the first time, **then** it can review both contributions.

---

### User Story 4 - Set a name on an approved device (Priority: P2)

A household member chooses the display name for their installation. Only approved pilot installations can read or write shared notes.

**Why this priority** — Participants can choose how they identify themselves, and the household controls access to the shared notes.

**Independent Test** — Set different names on two approved installations, reopen the apps, and attempt to access the pilot from a third, unapproved installation.

**Acceptance Scenarios**

1. **Given** two approved devices, **when** users set different display names and reopen both apps, **then** each device shows its own saved name in its settings and changes do not affect the other device.
2. **Given** an unapproved installation, **when** it attempts to read or change a shared note, **then** no shared note content is returned and no shared note changes.
3. **Given** an unapproved installation selects the same name as an approved one, **when** it attempts to sync, **then** it remains unable to read or write shared notes.

### Edge Cases

- A connection can fail after a change reaches the service but before the device sees confirmation. The device retains pending work and the retry produces one logical result.
- A device can reopen after being offline while other devices have continued editing. Its pending changes survive the reopen and follow the same sync and conflict rules.
- A first launch while disconnected provides access only to local notes. The app indicates that shared notes are unavailable until it can connect.
- If the service is unreachable, the app continues to show locally saved notes and indicates which changes are waiting to sync. Catch-up resumes once service access returns while the app is active.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001** The pilot MUST let users list, open, create, and edit plain-text notes. Those actions MUST work offline for local notes, including shared notes already received.
- **FR-002** The app MUST retain locally saved text and pending changes after an app close and reopen. A local save failure MUST be visible and allow the user to retry with their text intact while the editor is open.
- **FR-003** Sync MUST start automatically while a connected app is active, including when it regains service access or is reopened online. An approved device MUST be able to sync while other devices are inactive.
- **FR-004** Approved devices MUST receive shared notes created or modified by other approved devices. After catch-up, independent edits to separate parts of the same note MUST appear together on both devices.
- **FR-005** The app MUST surface conflicting offline edits that replace overlapping text differently or remove text another device changed. Participants MUST be able to view and reuse both contributions after catch-up and after reopening the app.
- **FR-006** A failed or unconfirmed sync MUST retain pending changes for retry. Retrying MUST apply each note creation or edit once. The app MUST distinguish pending changes from confirmed sync.
- **FR-007** Confirmed shared text and unresolved contributions MUST remain available to authorized devices after a normal sync service restart.
- **FR-008** Users MUST be able to set or change a nonblank display name on their installation. The chosen name MUST survive an app reopen. It serves as a label on that device.
- **FR-009** The sync service MUST deny shared note reads and writes from installations without current approval, including installations that use an approved participant's display name.
- **FR-010** The app MUST connect to its assigned sync destination without asking participants to enter an address. The kind2 service MUST be available for sync independently of whether household devices are active.
- **FR-011** The notes app and its sync service own pilot note text, unresolved contributions, and the approval records needed to enforce access. The assigned kind2 service MUST be the sole network destination for shared note data. Pilot data MUST stay separate from production data. Diagnostic logs MUST omit note bodies and credentials.

### Key Entities *(include if feature involves data)*

- **Note** — A shared plain-text document that approved devices can read and edit. Devices can keep a local copy for offline use.
- **Pending edit** — Locally saved work whose sync has yet to be confirmed.
- **Overlapping edit** — Competing changes to the same part of a note, with both contributions available to recover.
- **Pilot installation** — An app installation with a locally chosen display name and a separately granted approval to access shared notes.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001** In a staged trial on two approved devices, each participant edits and reopens a note while offline with all locally saved text intact. Each can set a different display name and see it retained after reopening the app.
- **SC-002** After the first device confirms its edit synced, the second device shows both edits within 30 seconds of becoming active with stable service access. After the second device confirms sync, the first device shows both edits within 30 seconds of reopening online. Repeat with the device roles reversed.
- **SC-003** In the two overlap scenarios, both contributions remain available on both devices after sync and after an app reopen. Each participant can find and reuse either contribution through the app.
- **SC-004** The interrupted-sync trial produces zero duplicate notes or changes after retry, and the service restart trial makes the last confirmed note available to the second device.
- **SC-005** In staging, zero shared note reads or writes succeed from an unapproved installation. The staging trial reads and writes only staging records, and a sample of diagnostic logs contains no note bodies or credentials.

## Assumptions

- The pilot uses two approved iOS installations and an approved test note. Both approved installations can read and edit all notes in this pilot. Approval is arranged by the pilot operator. The display name is a local preference.
- Plain-text creation, listing, opening, and editing are the initial note actions. Note deletion, rich text, attachments, additional platforms, public sharing, and live presence are outside the pilot.
- The pilot checks sync while the app is active and connected. The proposed 30-second target applies to the staged short-note trial with a stable connection.
- Delivery targets from the intake are `apps/ios` and `apps/backend`. Devices use the fixed kind2 sync destination assigned to their environment. The exact address, device reachability, and supported iOS versions are deployment and planning dependencies.
- Staging uses synthetic or explicitly approved data and a separate destination. The pilot operator can disable access to staging sync while retained local work stays on approved installations.
