# Feature Specification: Spiti+ iOS Onboarding & Settings Redesign

**Feature Branch**: `master`

**Created**: 2026-12-07

**Status**: Draft

**Input**: [Assessment decision](../../.specify/assessments/ios-onboarding-and-settings/decision.md) — Option A (Onboarding, Native Settings Overhaul, Synced Profile Name & `Settings > Group > Members`) with project-owner resolutions: (1) first milestone covers visual polish, Members list, and inviting; (2) unlinking returns directly to onboarding; (3) `Notes folder` is removed on iOS only and kept on Mac. Supersedes the unlinked Settings entry and post-unlink solo-workspace entry behavior in [Phone-created groups](../008-phone-created-groups/spec.md).

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Dedicated group onboarding on launch and after unlinking (Priority: P1)

A household member installs Spiti+ on an iPhone or iPad (or unlinks an already-configured device). Because no household group is linked, the app opens directly to a dedicated, uncluttered onboarding screen that lets them immediately create a new household group or join an existing one—without marketing slides, explanatory walls of text, or hunting inside Settings.

**Why this priority**: First launch is every household member's entry point. Today an unlinked device drops the user onto an empty Home screen with no visible way to set up or join a household, forcing guesswork.

**Independent Test**: Launch the app with fresh storage (no linked group). Confirm the dedicated onboarding screen appears immediately with both Create a Group and Join a Group paths, create a group to enter the workspace, then unlink the device from Settings and confirm the app returns cleanly to onboarding.

**Acceptance Scenarios**:

1. **Given** the app opens with no linked household group (and no active local folder on Mac), **When** startup finishes, **Then** the user sees a dedicated onboarding screen displaying clear Spiti+ identity and two immediate actions—**Create a Group** and **Join a Group**—with concise framing and no multi-page tutorial or explanatory paragraphs.
2. **Given** an unlinked user chooses **Create a Group** from onboarding, **When** they enter a non-blank group name and their display name and confirm, **Then** the app creates the household with them as its first member and opens the main workspace immediately.
3. **Given** an unlinked user chooses **Join a Group** from onboarding (or opens a Spiti+ invite link from outside the app), **When** they scan a valid invite QR code, paste a valid invite link, or submit a typed invite link while a group peer is reachable, **Then** the app shows joining progress, enrolls the device into the household, and transitions into the shared workspace.
4. **Given** a linked household member confirms unlinking their device in Settings, **When** unlinking completes, **Then** the device stops syncing with the former group, retains a safe private backup copy of its local notes in device storage without losing data during unlink, and returns directly to the onboarding screen so the user can create or join a group.
5. **Given** an unlinked user opens the app on Mac with a previously configured local notes folder, **When** startup finishes, **Then** the app opens that local workspace directly rather than forcing group onboarding; when unlinked without a local folder on Mac, onboarding is shown with a secondary option to open a local folder.

---

### User Story 2 - Native Settings hierarchy and synced Profile identity (Priority: P1)

A linked household member opens Settings and immediately sees a calm, familiar native layout modeled on Apple's iOS Settings and Telegram iOS Settings: their personal identity card at the top, clearly grouped rows with colored icons and trailing metadata, no sync-breaking folder controls on iOS, and no `Create a Group` entry cluttering Settings. Editing their display name updates both their local identity and the shared household roster.

**Why this priority**: Settings is the control center for identity and household membership. Today it looks like an unfinished developer form, exposes an iOS `Notes folder` option that silently disables group sync, and lets edited display names diverge from the shared household roster.

**Independent Test**: Open Settings on a linked iPhone and on Mac. Verify the Profile card sits at the top, `Create a Group` is absent, `Notes folder` is absent on iOS but present on Mac, and editing the display name in Profile updates both the Settings Profile header and the user's entry in the shared Members list.

**Acceptance Scenarios**:

1. **Given** a linked household member opens Settings on iPhone or iPad, **When** the screen renders, **Then** a prominent **Profile** card appears at the top displaying a colored initials avatar, the user's display name, and concise secondary context, followed by cleanly separated inset grouped sections using colored rounded-square icons and standard disclosure indicators.
2. **Given** a user opens Settings on iPhone or iPad, **When** scanning every section, **Then** neither **Create a Group** nor **Notes folder** appears anywhere in Settings.
3. **Given** a user opens Settings on Mac, **When** scanning the sections, **Then** **Create a Group** is absent while **Notes folder** remains available in its own clearly labeled section to view, choose, or reset the local notes folder.
4. **Given** a linked user taps their **Profile** card in Settings, **When** they edit their display name to a non-blank value and save (via button or keyboard submit), **Then** the updated name is saved locally, persisted to the shared household roster so other members and mentions receive it on sync, and reflected immediately in both the Settings Profile card and the Group Members list.
5. **Given** a user attempts to save a blank or whitespace-only display name in Profile editing, **When** they attempt to submit, **Then** the save action is prevented and clear inline feedback tells them to enter a display name without discarding their screen state.

---

### User Story 3 - Household membership visibility and inviting (`Settings > Group > Members`) (Priority: P1)

A linked household member wants to see who belongs to their household or add another person. Instead of a flat `"Invite someone"` row sitting right next to destructive unlinking, they navigate cleanly through **Settings > Group > Members**, see everyone in the household, and invite a new member right from the Members screen.

**Why this priority**: Household members need confidence about who has access to shared notes and confirmation that an invitee was added. Grouping membership and inviting under `Settings > Group > Members` matches real-world mental models and separates routine member management from destructive device unlinking.

**Independent Test**: On a linked device, open Settings, verify the Group row displays the household name and member count, drill into Group, verify Members shows all household members with the current user identified, create an invite from Members, and verify the invited member appears in the Members list upon returning.

**Acceptance Scenarios**:

1. **Given** a linked household member opens Settings, **When** viewing the Group entry, **Then** it displays the household's name, a colored group icon, and the current member count, and tapping it navigates to the **Group** screen.
2. **Given** a user is on the **Group** screen (`Settings > Group`), **When** viewing the screen, **Then** **Members** appears as a primary row showing a colored icon and member count, while **Unlink This iPhone** (or **Unlink This Mac** on Mac) is isolated in a separate destructive section at the bottom of the screen.
3. **Given** a user navigates to **Members** (`Settings > Group > Members`), **When** the list loads, **Then** every member in the household roster is displayed alphabetically with a colored initials avatar and display name, with the current user clearly distinguished (e.g., a subtle `You` indicator).
4. **Given** a user is on the **Members** screen and is authorized to invite, **When** they select **Invite Member**, **Then** the invite creation flow lets them enter a recipient name, validates length limits with clear inline guidance, generates an accessible QR code and system share action, clearly states that anyone with the invite can join as that recipient, and updates the Members list with the newly added person upon returning.
5. **Given** a linked device's membership has been revoked or requires approval, **When** the user opens **Settings > Group**, **Then** **Invite Member** is unavailable and the user still has a clear path to unlink the device and rejoin via onboarding.

---

### User Story 4 - Native appearance, accessibility, and cross-device ergonomics (Priority: P2)

A household member uses Onboarding, Settings, Profile, Group, Members, and Invite screens in Light Mode, Dark Mode, or at the largest accessibility text size on a compact iPhone, an iPad, or a Mac window, using touch, VoiceOver, or an external keyboard.

**Why this priority**: Native visual polish must hold up under real household conditions—small phones, dark rooms, large text settings, and assistive technologies—without clipping, contrast failures, or broken navigation.

**Independent Test**: Exercise Onboarding, Settings, Edit Profile, Group, Members, and Invite Member on a compact phone in Light Mode at standard text size and Dark Mode at the largest accessibility text size, verifying visual layout, touch targets, keyboard submission/dismissal, and automated accessibility audits with zero unexempted failures.

**Acceptance Scenarios**:

1. **Given** any onboarding or Settings screen is opened in Light Mode or Dark Mode, **When** viewed on a compact phone or regular-width tablet/Mac window, **Then** all colors, icons, avatars, and destructive actions adapt natively with legible contrast and respect device safe areas.
2. **Given** the device is set to the largest accessibility text size, **When** a user navigates through Onboarding, Settings, Edit Profile, Group, Members, and Invite Member, **Then** all rows, avatars, buttons, and QR codes wrap or scroll cleanly without clipping or overlapping controls.
3. **Given** a user navigates with VoiceOver or a hardware keyboard, **When** traversing Onboarding and Settings flows, **Then** every interactive control, avatar row, and generated QR code exposes a meaningful accessible name/value, and standard dismissal/submission shortcuts work predictably.

---

### Edge Cases

- **Incoming invite link while already linked**: Opening a Spiti+ invite link when the device is already linked to a group MUST NOT overwrite the current group; it displays a clear message directing the user to unlink this device in Settings first.
- **Unlink failure**: If stopping sync or creating the post-unlink backup workspace fails (for example, due to full device storage), the user stays in their current group with an actionable error message and no data loss.
- **Camera unavailable, denied, or restricted during onboarding Join**: The Join flow keeps link pasting and manual link entry fully usable; denied permission offers a path to system Settings, while restricted camera policy does not show a dead-end Settings button.
- **Invalid pasted invite or unreachable peer**: Pasting non-invite text shows a clear error explaining that the clipboard does not contain a Spiti+ invite; failing to reach a peer explains that another group member needs Spiti+ open and lets the user retry cleanly.
- **Display name edit while offline**: Saving a new display name in Edit Profile succeeds immediately offline, updates the local display name and local group roster, and synchronizes to other household peers automatically on the next sync.
- **Duplicate member names**: If two household members share the same display name, the Members list differentiates them clearly (using their distinguishing detail or identifier fallback) rather than showing ambiguous identical rows.
- **Hardware / platform wording**: Device-specific copy accurately reflects the current device class (`iPhone`, `iPad`, or `Mac`) rather than labeling an iPad as an `iPhone`.
- **Synthetic review isolation**: Automated review fixtures remain strictly confined to non-release review runs and never bypass onboarding or inject synthetic groups in real user builds.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: When the app starts without a linked household group (and on Mac without an active local notes folder), the app MUST present a dedicated full-screen onboarding view offering **Create a Group** and **Join a Group** directly, without marketing carousels or multi-paragraph instructions.
- **FR-002**: The onboarding **Create a Group** flow MUST collect a non-blank group name and display name, create the household group with the creator as its first member, and transition directly into the main workspace.
- **FR-003**: The onboarding **Join a Group** flow MUST support scanning an invite QR code, pasting an invite link from the clipboard, entering a link manually, and handling incoming invite links opened from outside the app, with visible joining progress and clear error recovery.
- **FR-004**: Confirming **Unlink** in Settings MUST stop syncing with the former group, preserve a private local backup copy of the device's notes without losing data, and immediately transition the user to the dedicated onboarding screen.
- **FR-005**: Settings MUST NOT contain a **Create a Group** action on any platform.
- **FR-006**: Settings MUST NOT display the **Notes folder** section or local folder picker on iOS (iPhone and iPad). On Mac, Settings MUST retain the **Notes folder** section for selecting or resetting a local notes folder, and unlinked Mac onboarding MUST preserve a secondary option to open a local folder without joining a group.
- **FR-007**: Settings MUST use a native grouped hierarchy led by a **Profile** card at the top showing a colored initials avatar, the user's current display name, and concise secondary context, opening a dedicated **Edit Profile** screen rather than placing a bare display-name text field at the bottom of Settings.
- **FR-008**: Saving a valid, non-blank display name in **Edit Profile** MUST update both the device's display name (used in live collaboration) and the current user's entry in the shared household roster so the updated name appears immediately in Settings and Members and synchronizes to other group peers.
- **FR-009**: Settings MUST present a **Group** row displaying the household name, a colored rounded-square icon, and the current member count, navigating to a **Group** screen (`Settings > Group`).
- **FR-010**: The **Group** screen (`Settings > Group`) MUST provide a **Members** row (with colored icon and member count) navigating to `Settings > Group > Members`, and MUST isolate the destructive **Unlink This [Device]** action in its own separate bottom section with confirmation before executing.
- **FR-011**: The **Members** screen (`Settings > Group > Members`) MUST list all members from the household roster with colored initials avatars, clear identification of the current user, disambiguation when names match, and an **Invite Member** action when the current device is authorized to issue invites.
- **FR-012**: Selecting **Invite Member** inside `Settings > Group > Members` MUST open the invite creation flow, validate recipient name requirements with inline guidance, generate a screen-reader-accessible QR code and system share sheet with a clear security notice, and reflect the newly invited person in the Members list immediately upon return.
- **FR-013**: All onboarding, Settings, Profile, Group, Members, and Invite screens MUST follow native platform visual hierarchy (colored rounded-square icon badges, semantic typography and colors, standard disclosure indicators), use accurate device wording (`iPhone`, `iPad`, or `Mac`), support Light Mode, Dark Mode, Dynamic Type up to the largest accessibility text size, and VoiceOver.
- **FR-014**: Permissions, data boundaries, and privacy rules from the project constitution MUST be preserved: diagnostic logs MUST omit note bodies, invite secrets, and private credentials; verification MUST use disposable synthetic workspaces and identities.

### Key Entities

- **Household Group**: The shared workspace identity consisting of a unique group identifier, human-readable group name, and membership roster.
- **Household Member**: A person belonging to the household group, represented by a stable identifier, editable display name, optional distinguishing detail, deterministic avatar color/initials, and whether the entry corresponds to the current user.
- **Group Invite**: A single-recipient enrollment credential created for a named person, presented as a scannable QR code and shareable link so another device can join the household group.
- **Device Link State**: Whether the current device is linked to a household group (showing the main workspace and full Settings), operating against a Mac local folder, or unlinked (presenting dedicated onboarding).

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: An unlinked user launching Spiti+ on iPhone or iPad can start creating or joining a household group in **1 tap** directly from the first screen, with zero Settings hunting required (down from requiring discovery of Settings first).
- **SC-002**: Post-change review against the repository UX Heuristics and iOS HIG frameworks achieves a score of at least **9/10** on both frameworks, with **0** Severity 3+ (Major or Catastrophic) usability issues across Onboarding and Settings flows.
- **SC-003**: **100%** of iOS (iPhone and iPad) Settings sessions hide the **Notes folder** control and **Create a Group** row, eliminating accidental switching out of group sync on iOS while **100%** of Mac Settings sessions preserve **Notes folder** access.
- **SC-004**: Linked users can reach the full household roster and initiate a new invite in **2 taps** from Settings (`Group` → `Members`), and **100%** of display-name edits made in Edit Profile match immediately across the Profile card, the Members list, and synced peers after synchronization.
- **SC-005**: Unlinking a linked device transitions the user back to the dedicated onboarding screen **100%** of the time on success without losing the private backup copy of local notes, and fails safely without unlinking if storage backup fails.
- **SC-006**: Automated visual and accessibility reviews pass with **0** unexempted failures across Onboarding, Create Group, Join Group, Settings, Edit Profile, Group, Members, and Invite Member in both Light Mode at standard text size and Dark Mode at the largest accessibility text size, with **0** regressions to offline note durability, peer sync, or live collaboration.

## Assumptions

- **First-milestone member scope**: `Settings > Group > Members` covers viewing household members and inviting new members; in-app member/device removal (revocation) and displaying headless folder peers (such as always-on server peers) are explicitly deferred to a follow-up milestone.
- **Monogram avatars**: Deterministic colored initials avatars (consistent with existing collaborator colors) are used for the Profile card and Members list; custom profile photo upload/sync is out of scope.
- **Group name immutability**: Changing an existing group's name after creation is out of scope for this specification; the Group screen displays the group name as read-only identity.
- **Settings entry point**: Settings continues to open from the existing Settings control (and `⌘,` shortcut) as a modal navigation flow rather than adding a fourth bottom tab.
- **Unlinked Mac folder users**: Because Mac retains local folder support, an unlinked Mac without an active folder shows onboarding with a quiet secondary option to open a local folder; once a local folder is active on Mac, relaunching opens that workspace directly.
- **Existing UI review suites**: Existing automated review scenarios that currently launch unlinked synthetic workspaces will be updated to either pre-link a synthetic group or explicitly exercise the new onboarding flows so real-build gating stays strict.
