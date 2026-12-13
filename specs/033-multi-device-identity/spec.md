# Feature Specification: Multi-Device Member Identity and Device Linking

**Feature Branch**: `master`

**Created**: 2026-12-13

**Status**: Draft

**Related Concurrent Work**:
- `specs/032-apple-style-settings/` (`@lumen-389-agy`, approved): owns the Apple-style Settings shell (`SettingsDestination` with reserved `.devices`), direct QR scanner, swipe-to-`Leave` on groups, swipe-to-`Remove` on members (`REVOKED_PEOPLE` tombstone), and minimal no-footer Settings panes. Spec 033 plugs into `SettingsDestination.devices` and mirrors the monotonic tombstone pattern for per-device revocation.
- `specs/031-layered-appearance-settings/` (`@reed-413-agy`, implementing): stores personal appearance overrides locally per device; Spec 033 transfers group enrollments and profile name/avatar only, keeping per-device personal appearance overrides local.

**Input**: User description: "Multi-device member identity and device linking across all joined groups: one person maps to N linked devices, unified member display and per-person presence everywhere outside Settings, one-shot Add a Device pairing across all joined groups from Settings > Devices, and swipe-to-delete device revocation across all groups where that device is mapped to the user." ([Approved assessment decision](../../.specify/assessments/multi-device-member-identity/decision.md))

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Link an additional personal device across all joined groups (Priority: P1)

A household member who already uses Spiti+ on one device (for example, their iPhone) wants to use Spiti+ on a second personal device (for example, their Mac or iPad) without joining every household group one by one or appearing as a second person. They open **Settings > Devices** on their existing device, tap **Add a Device**, and scan the displayed QR code (or paste the pairing link) on the new device. While both devices are open, the new device links into every group the user belongs to under their existing member identity, copies their display name and avatar, and opens ready to use.

**Why this priority**: Eliminating repetitive per-group onboarding and preventing duplicate member creation at the moment a second device is added is the core user goal.

**Independent Test**: On Device A joined to two distinct household groups, open **Settings > Devices**, tap **Add a Device**, and complete pairing from an unlinked Device B by scanning the QR code or pasting the pairing link. Confirm Device B is enrolled in both groups with the user's profile name and avatar, both groups remain isolated from each other, and neither group's member list gains a duplicate person.

**Acceptance Scenarios**:

1. **Given** a linked user belonging to one or more household groups opens **Settings > Devices**, **When** they tap **Add a Device**, **Then** the device starts a temporary pairing session and displays a compact scannable QR code alongside actions to copy or share the pairing link while waiting for the new device to connect.
2. **Given** an unlinked device is on Onboarding (or a linked device is in **Settings > Devices**), **When** the user scans the active pairing QR code or pastes the pairing link from Device A, **Then** the two devices connect directly, exchange the new device's human-readable name, and enroll the new device into every household group Device A belongs to under the user's existing member identity.
3. **Given** pairing completes across multiple groups, **When** the new device finishes setup, **Then** it opens into the household that was active on Device A, lists all remaining linked groups as switchable in Settings, and has the user's display name and avatar pre-populated.
4. **Given** a user belongs to 10 household groups, **When** they tap **Add a Device**, **Then** the pairing QR code remains compact and scannable without hitting invite size limits, and all 10 groups transfer in a single pairing session.
5. **Given** Device A closes the **Add a Device** screen before Device B connects, **When** Device B later tries to use that QR code or link, **Then** pairing does not succeed and Device B shows a clear message asking the user to start **Add a Device** again on their existing device.

---

### User Story 2 - Unified member identity and per-person presence everywhere outside Settings (Priority: P1)

A household member uses Spiti+ from both their phone and their laptop. Everywhere outside Settings—in group member lists, `@mention` pickers, note edit history, unseen-change indicators, live collaboration cursors, and household agent interactions—the app treats all of a person's linked devices as one person. Even when the user has the exact same note open simultaneously on their phone and laptop, neither device shows the other as a separate collaborator.

**Why this priority**: Without unified display and per-person presence, linked devices would still leak device-level noise into everyday reading, editing, and collaboration.

**Independent Test**: With Alice linked on both Phone and Laptop in Group 1 alongside Bob on his Phone, verify Group 1's Members list shows 2 members (Alice and Bob), `@mention` autocomplete lists Alice once, edits made on Alice's Phone appear in history as Alice and do not trigger unseen-change badges on Alice's Laptop, and opening the same note simultaneously on Alice's Phone and Laptop shows zero collaborator cursors for Alice while Bob sees at most one Alice indicator.

**Acceptance Scenarios**:

1. **Given** Alice has two linked devices in a group, **When** any group member views **Group Settings > Members** or opens the `@mention` picker, **Then** Alice appears exactly once with no device suffix or duplicate row.
2. **Given** Alice edits a note on her phone and later opens that note on her laptop, **When** viewing change history and unseen-change indicators, **Then** the edit is attributed to Alice and is not marked as an unseen change from another person on her laptop.
3. **Given** Alice has the same note open simultaneously on both her phone and her laptop, **When** viewing the note on either device, **Then** neither device displays a live collaborator badge or cursor for Alice's other device.
4. **Given** Alice has the same note open on both her phone and her laptop while Bob opens that note, **When** Bob views live collaborators on the note, **Then** Bob sees Alice listed at most once rather than once per device.
5. **Given** Alice updates her display name or avatar on her laptop, **When** changes synchronize, **Then** her single member identity updates across all linked devices and for other household members without diverging per device.

---

### User Story 3 - View and remove linked devices from Settings > Devices (Priority: P1)

A household member wants to see which of their personal devices are linked or revoke access for an old or lost device. They open **Settings > Devices**, see every device mapped to their identity across their joined groups with human-readable device names (such as "iPhone" or "MacBook Pro"), and swipe to delete a device they no longer want linked. Confirming removal revokes that device from every joined group where it is mapped to the user, without removing the user's own member identity or affecting their remaining devices.

**Why this priority**: Giving users direct control over their linked devices—and a one-gesture way to revoke a lost device across all groups—is essential for household control and trust.

**Independent Test**: With Alice linked on iPhone and Laptop across Group 1 and Group 2, open **Settings > Devices** on Laptop, confirm both Laptop (marked as current device) and iPhone appear with human-readable labels, swipe to delete iPhone and confirm, then verify iPhone disappears from **Settings > Devices**, loses sync authorization in both Group 1 and Group 2 once changes propagate, and Alice's member entry and notes remain intact on Laptop.

**Acceptance Scenarios**:

1. **Given** a linked user opens **Settings**, **When** they navigate to **Devices**, **Then** they see their current device clearly labeled as this device, every other device linked to their identity across their joined groups with a human-readable device label, and an **Add a Device** action.
2. **Given** Alice has iPhone and Laptop linked across Group 1 and Group 2, **When** she swipes to delete iPhone in **Settings > Devices** on Laptop and confirms, **Then** iPhone is removed from her linked devices across both Group 1 and Group 2, and Group 1 and Group 2 retain Alice as a member with her remaining device intact.
3. **Given** Alice removes her iPhone from **Settings > Devices** on her Laptop, **When** the removed iPhone next attempts to sync with Group 1 or Group 2 after peers receive the removal, **Then** the iPhone's sync access is revoked (requiring approval or leaving the group) while retaining a private local copy of notes already on the iPhone.
4. **Given** a user views their current device row in **Settings > Devices**, **When** they attempt to swipe to delete (or right-click on Mac) the current device itself, **Then** removal is not offered on the current device so the user cannot accidentally strand themselves without leaving a group intentionally through **Settings > Groups**.
5. **Given** a device was linked into a group before human-readable device labels existed, **When** viewing **Settings > Devices**, **Then** the legacy device still appears with a clear fallback label and can still be removed cleanly.

---

### User Story 4 - Safe failure recovery, offline behavior, and platform ergonomics (Priority: P2)

A user links or removes devices under imperfect real-world conditions: a network drop midway through pairing, pairing a device that is already joined to one of the groups, removing a device while offline, or using Settings on iPhone, iPad, or Mac in Dark Mode with large accessibility text or VoiceOver. Failures never corrupt existing groups or create duplicate workspaces, offline actions apply locally and propagate on next sync, and every screen feels native and accessible.

**Why this priority**: Multi-group operations touch multiple isolated workspaces at once; rock-solid recovery and clear native ergonomics keep the feature trustworthy.

**Independent Test**: Simulate a mid-pairing connection drop and confirm zero partial or broken groups remain on the receiving device; pair a device that already belongs to Group 1 with a primary device holding Groups 1 and 2 and confirm Group 1 is not duplicated while Group 2 is added; remove a device while offline and confirm the removal persists and syncs on reconnect; audit **Settings > Devices** and **Add a Device** in Light/Standard and Dark/Accessibility-XXXL with VoiceOver.

**Acceptance Scenarios**:

1. **Given** a multi-group pairing session loses connectivity partway through transferring 3 groups, **When** the failure occurs, **Then** both devices display a clear recovery message, no half-configured or broken workspace is left in the receiving device's Groups list, and retrying **Add a Device** succeeds cleanly.
2. **Given** Device B is already joined to Group 1 and pairs with Device A (which belongs to Group 1 and Group 2), **When** pairing completes, **Then** Device B does not create a duplicate workspace for Group 1, adds Group 2 cleanly, and informs the user of the outcome.
3. **Given** a user has an unsaved failed draft in their active workspace on Device B, **When** they attempt to start pairing from Settings on Device B, **Then** the app warns them to save or resolve the unsaved draft first rather than silently discarding edits.
4. **Given** a user removes another device in **Settings > Devices** while offline, **When** they confirm removal, **Then** the removal succeeds immediately locally for every joined group and propagates to each group's peers when that group next syncs.
5. **Given** a user views **Settings > Devices** and **Add a Device** in Light Mode, Dark Mode, or the largest accessibility text size with VoiceOver on iPhone, iPad, or Mac, **Then** device wording accurately matches the platform (`iPhone`, `iPad`, or `Mac`), all rows and QR codes wrap or scale without clipping, and VoiceOver announces each device label, current-device status, and destructive delete action clearly.

---

### Edge Cases

- **Inactive groups during pairing**: Because only one household group runs active background sync at a time, adding a new device writes the new device authorization into every joined group (active and inactive) and delivers each group's updated membership directly to the new device during pairing. Other group peers receive the updated membership for inactive groups when either device next activates and syncs that group; until then, the new device can already open all transferred groups locally and sync with the primary device.
- **Inactive groups during device removal**: Swiping to delete a device in **Settings > Devices** removes that device from every joined group's local membership record immediately (including inactive groups). The active group propagates the revocation immediately; inactive groups propagate the revocation as soon as the user next switches to them.
- **Unlinked user on a brand-new device**: Onboarding's existing **Join a Group** (or scan/paste invite) entry accepts a **Device Pairing** QR code or link seamlessly without forcing the user to pick between separate "Join Group" and "Link Device" scanners.
- **Device linked to a subset of groups**: If Alice paired her iPad when she belonged to Groups 1 and 2, and later created Group 3 on her iPhone, **Settings > Devices** on her iPhone still lists her iPad (showing which groups or how many groups it belongs to) and swiping to delete iPad removes it from Groups 1 and 2 cleanly without erroring on Group 3.
- **Duplicate device names**: If a user has two devices with the same default name (for example, two devices named "iPhone"), each device is tracked by its own persistent device identifier so deleting one never deletes the other, and the list distinguishes them clearly (for example, by marking "This iPhone" or showing distinguishing detail).
- **Revoked current device**: If the current device's membership in the active group has been revoked (approval required), **Add a Device** is unavailable for that revoked group, while remaining healthy groups (if any) or leaving the revoked group remain accessible.
- **Two devices joining the same group separately before this feature**: Existing separate member records created prior to this feature are not silently merged behind the user's back; users can leave the group on an old duplicate device and re-link it via **Add a Device** to consolidate under one identity.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: The system MUST distinguish a household member's identity (one per person per group) from their linked devices (one or more devices mapped to that member), allowing multiple devices to act as the same member in every group.
- **FR-002**: Each app installation MUST maintain a persistent device identifier and a human-readable device label (defaulting to the platform's device name) and record them on its device membership entry in every group it creates, joins, or syncs.
- **FR-003**: **Settings** MUST include a top-level **Devices** screen (`Settings > Devices`) listing the current device (clearly distinguished as this device) and all other devices mapped to the user's identity across all joined groups, deduplicated by persistent device identifier.
- **FR-004**: `Settings > Devices` MUST provide an **Add a Device** action that starts a short-lived direct pairing session displaying a compact scannable QR code and copyable/shareable pairing link that works regardless of how many groups the user belongs to.
- **FR-005**: The pairing QR code and link MUST remain valid only while the issuing device's pairing session is active and MUST NOT embed long-lived private group credentials directly in the static link text.
- **FR-006**: Receiving a valid device pairing QR code or link (from Onboarding's Join flow, from `Settings > Devices`, or via an external app link) MUST connect directly to the waiting device, attach a new labeled device entry to the user's existing member identity in every joined group, transfer all group enrollments plus the user's display name and avatar, and register all groups on the receiving device.
- **FR-007**: Multi-group pairing MUST fail safely: if pairing is canceled or interrupted before completion, no broken or half-enrolled group workspaces may remain in the receiving device's Groups registry, and existing groups on both devices MUST remain untouched.
- **FR-008**: If the receiving device already belongs to one or more of the groups offered during pairing, the system MUST avoid creating duplicate local workspaces for those groups while still enrolling any remaining groups cleanly.
- **FR-009**: `Settings > Devices` MUST allow the user to swipe to delete (and right-click `Remove` on Mac) any other linked device with confirmation, removing every device entry matching that device identifier and mapped to the user's identity across all joined groups (both active and inactive) without removing the user's member identity or other devices, and in a way that converges safely across concurrent offline edits.
- **FR-010**: Swipe-to-delete and context-menu removal MUST NOT be offered on the current device in `Settings > Devices`.
- **FR-011**: Everywhere outside Settings—including Group Members lists, `@mention` pickers, note change history, unseen-change indicators, and household agent identity resolution—the system MUST represent all devices belonging to the same member as a single person with zero duplicate entries.
- **FR-012**: Live collaboration presence and remote cursors MUST be scoped per person rather than per device: the system MUST hide any presence originating from the user's own other linked devices and MUST deduplicate multiple simultaneous devices of any other member into at most one collaborator indicator.
- **FR-013**: Device removal MUST work offline by updating local group membership records immediately and propagating revocations to peers as each group syncs; once propagated, the removed device MUST lose sync authorization for those groups while keeping a private local copy of already-synced notes.
- **FR-014**: All new and updated screens (`Settings > Devices`, `Add a Device`, pairing progress and error states) MUST plug into the native Apple-style Settings hierarchy on iPhone, iPad, and Mac (minimal chrome without explanatory footer paragraphs unless showing actionable errors), support Light Mode, Dark Mode, Dynamic Type up to the largest accessibility text size, and VoiceOver.
- **FR-015**: All constitutional privacy and verification boundaries MUST hold: diagnostic logs MUST omit pairing secrets, device credentials, and note contents; all automated verification MUST use disposable synthetic workspaces and identities.

### Key Entities

- **Household Member**: A person belonging to a household group, represented by a unique member identity within that group, a display name, and an optional avatar. One member may be backed by one or more linked devices.
- **Linked Device**: A specific physical installation authorized to act as a Household Member in one or more groups, identified across groups by a persistent device identifier, a human-readable device label, and a device class (phone, tablet, or computer), with independent per-group sync credentials.
- **Device Pairing Session**: A short-lived, direct connection initiated from `Settings > Devices` on an already-linked device, carrying a one-time pairing code/link that authorizes and transfers all of the user's current group enrollments and profile details to a second device.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: A user belonging to 3 or more household groups can link a second personal device across all groups in **1 pairing flow** taking under **30 seconds** end-to-end when both devices are online together (down from 1 separate invite-and-join flow per group).
- **SC-002**: After linking 2 or more devices for one user across M groups, **100%** of groups display **1** member entry for that user in Group Members and `@mentions`, with **0** duplicate person rows and **0** false unseen-change badges triggered by the user's own edits on another device.
- **SC-003**: When a user opens the same note simultaneously on 2 linked devices, **0** self-collaborator cursors or badges appear on either device, and other group members see at most **1** collaborator indicator for that person.
- **SC-004**: Swiping to delete a linked device in `Settings > Devices` removes that device from **100%** of joined groups where it is mapped to the user in a single confirmed action, and once synchronized, **100%** of revoked groups reject further sync from the removed device.
- **SC-005**: **100%** of interrupted or canceled pairing attempts leave **0** corrupted or half-enrolled workspaces on either device.
- **SC-006**: Automated visual and accessibility reviews across `Settings > Devices` and `Add a Device` pass with **0** unexempted accessibility failures in Light/Standard and Dark/Accessibility-XXXL on iPhone and Mac, with **0** Severity 3+ usability issues.

## Assumptions

- **One-time multi-group snapshot (KISS)**: **Add a Device** links all groups the issuing device currently belongs to at pairing time. Groups created or joined *after* pairing do not automatically sync across devices in v1; the user can join them normally or run **Add a Device** again.
- **Live both-devices-open pairing**: Linking personal devices assumes both devices are awake together for ~10–30 seconds. Asynchronous offline multi-group link handoff is intentionally out of scope to keep pairing credentials short-lived and QR codes compact.
- **Self-service device scope**: `Settings > Devices` manages only the current user's own linked devices. Removing *another* household member (or another member's devices) remains separate from personal device management.
- **Existing duplicates**: Devices that joined separately before this feature shipped remain separate member entries until the user unlinks the duplicate device and re-links it via **Add a Device**; an in-app member-merge tool is deferred unless real usage demands it.
- **Group rename and profile sync**: Existing unified local profile behavior (display name and avatar reconciled across joined groups on a device) carries forward; pairing seeds the new device's local profile from the primary device.
- **Headless / folder peers**: Non-human folder peers (such as always-on server peers) are not mapped to a person and therefore never appear in a user's `Settings > Devices` list.
