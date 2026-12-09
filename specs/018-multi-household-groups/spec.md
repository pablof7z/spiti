# Feature Specification: Multi-Household Groups & Switching

**Feature Branch**: `master`

**Created**: 2026-12-09

**Status**: Draft

**Input**: User description: "I want to be able to relatively easily switch through different households, meaning that I should be able to create/join a new group. Each group is completely independent/separate from each other: different content, different members, etc. Maybe on Settings put a + to the right of the \"Group\" and when I hit it I can create/join a group. In that section it lists all the joined groups. Only one group can be active at a time. Tapping on an inactive item switches the app to it. Tapping on the active group opens its settings, where I can configure things like its name, members, etc."

**Supersedes**: Updates [Spiti+ iOS Onboarding & Settings Redesign](../011-ios-onboarding-and-settings/spec.md) by replacing its single-group Settings constraints (FR-005 disallowing group creation from Settings, FR-009 single-group row, the single-group incoming-invite block, and the read-only group name assumption) with multi-household membership, group switching, and editable group names.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - List joined groups and switch the active household from Settings (Priority: P1)

A household member belongs to more than one Spiti+ group (for example, their primary family household and a vacation home, parents' home, or shared project group). They open Settings, see every group they have joined listed in the Groups section with the currently active group clearly indicated, and tap an inactive group to switch the entire app to that household immediately.

**Why this priority**: Switching smoothly between independent households is the core motivation for multi-household support. Without a clear list and one-tap switch, users cannot move between separate spaces without unlinking and re-enrolling.

**Independent Test**: On a device joined to two distinct households containing different notes, contacts, photos, and members, open Settings, confirm both groups appear with the active group clearly marked, tap the inactive group, and confirm Settings closes and the app now displays only the newly selected household's content and members with zero data bleed from the previous group.

**Acceptance Scenarios**:

1. **Given** a user is linked to one or more household groups and opens Settings, **When** viewing the **Groups** section, **Then** every joined group is listed by name with its member count, and the single currently active group is clearly distinguished using both text and visual hierarchy (not color alone).
2. **Given** a user has joined at least two groups (Group A active, Group B inactive) and opens Settings, **When** they tap inactive Group B, **Then** the app stops active syncing for Group A, switches the active household to Group B, dismisses Settings, and opens Group B's workspace at its Home screen showing only Group B's notes, contacts, calendar items, todos, photos, and search results.
3. **Given** a user switches from Group A to Group B and later relaunches the app, **When** the app starts, **Then** it opens directly into Group B (the last active group) while keeping Group A intact and available to switch back to in Settings.
4. **Given** a user is offline (no network connection) and has joined Group A and Group B, **When** they open Settings and tap inactive Group B, **Then** switching succeeds immediately offline and displays Group B's locally cached notes and assets without error.

---

### User Story 2 - Create or join an additional household group from Settings (Priority: P1)

A user who is already linked to a household wants to start a second household or join someone else's group without losing or unlinking their existing household. In Settings, they tap the **+** button to the right of the **Groups** section header, choose **Create a Group** or **Join a Group**, complete the flow, and immediately land in the newly added group while their previous group remains listed and switchable in Settings.

**Why this priority**: Users cannot reach a multi-household state unless they can create or join additional groups while already linked. Placing **+** beside the Groups header makes adding a group discoverable right where groups are listed, without cluttering the main workspace or Settings rows.

**Independent Test**: While active in Group A, open Settings, tap the **+** control beside the Groups header, create Group B, verify the app activates Group B with an independent starter workspace and membership roster, reopen Settings, verify both Group A and Group B are listed, and verify Group A's notes remain untouched when switching back. Repeat via **Join a Group** with a valid invite from another household.

**Acceptance Scenarios**:

1. **Given** a linked user opens Settings, **When** they look at the **Groups** section header, **Then** a **+** control appears on the trailing side of the header; activating it offers **Create a Group** and **Join a Group**.
2. **Given** a user selects **Create a Group** from the **+** control, **When** they enter a non-blank group name and display name (pre-filled from their current display name) and confirm, **Then** a brand-new, completely independent household group is created with them as its first member, becomes the active group, and leaves all previously joined groups untouched in the Groups list.
3. **Given** a user selects **Join a Group** from the **+** control, **When** they scan a valid invite QR code, paste a valid invite link, or submit a typed invite link while a peer of that group is reachable, **Then** the device enrolls into the new group in its own isolated workspace, switches to it upon completion, and retains all previously joined groups in the Groups list.
4. **Given** a user attempts to join a second group with an invalid invite or while no peer of that group is reachable, **When** joining fails, **Then** the user sees a clear recovery message, no broken or empty group entry is added to the Groups list, and their existing active group remains unaffected and intact.
5. **Given** a user already linked to Group A opens an external Spiti+ invite link for Group B from outside the app (such as Messages or Mail), **When** the app handles the link, **Then** it asks the user to confirm joining Group B (showing Group B's name) instead of telling them to unlink Group A first; confirming joins and switches to Group B while preserving Group A.

---

### User Story 3 - Configure the active group's settings (name, members, unlink) (Priority: P1)

A user taps the currently active group in Settings to open that group's settings screen. From there they can rename the group (propagating the updated name to all other members on sync), view and invite household members, or unlink this device from that group without disturbing any other joined groups.

**Why this priority**: Tapping the active group is the natural home for group-level configuration. Supporting group renaming directly fulfills the user's stated configuration need ("configure things like its name, members, etc."), and multi-group unlinking must preserve remaining groups cleanly.

**Independent Test**: Tap the active group in Settings, rename it from "Household" to "Athens Home", verify the new name appears immediately in Settings and replicates to a synced peer (who continues syncing without interruption), open Members to verify the roster and invite flow still work, then unlink one group while another joined group exists and confirm the app switches to the remaining group instead of dropping to empty onboarding.

**Acceptance Scenarios**:

1. **Given** a user opens Settings and taps the **active** group row, **When** the group settings screen opens, **Then** it displays an editable **Group Name** field pre-filled with the current group name, a **Members** row showing the member count (navigating to the group's member list and invite flow), and an isolated bottom destructive **Unlink This [Device]** action.
2. **Given** a user edits the active group's name to a valid non-blank value and saves (via Save button or keyboard submit), **When** the change is committed, **Then** the new name updates immediately in Group Settings, the Settings Groups list, and across other group peers after synchronization—without breaking ongoing peer sync or presence connections.
3. **Given** a user attempts to save a blank, whitespace-only, or overly long group name, **When** submitting, **Then** saving is prevented with clear inline guidance and the existing group name remains unchanged.
4. **Given** a user has two or more joined groups and confirms **Unlink This [Device]** inside the active group's settings, **When** unlinking completes, **Then** syncing stops for the unlinked group, a private local backup copy of that group's notes is preserved on device storage, the unlinked group is removed from the Groups list, and the app immediately activates another remaining joined group rather than showing empty onboarding.
5. **Given** a user has only one joined group and confirms **Unlink This [Device]**, **When** unlinking completes, **Then** syncing stops, a private local backup copy is preserved, and the app returns directly to the dedicated Onboarding screen.

---

### User Story 4 - Complete isolation, visual clarity, and cross-platform ergonomics (Priority: P2)

A user works across multiple households on iPhone, iPad, or Mac in Light Mode, Dark Mode, or large accessibility text sizes. They can always tell which household is active, never see notes, contacts, images, collaborators, or search hits leak across households, and can use Settings and group switching comfortably via touch, keyboard, or VoiceOver.

**Why this priority**: Multi-household utility collapses if a user edits the wrong household by mistake or sees cached images or contacts from another group. Strong isolation and clear orientation keep switching trustworthy.

**Independent Test**: Add an image and contact with identical filenames to Group A and Group B, switch repeatedly between them on iPhone and Mac, verify zero visual or data bleed, verify the active group is identifiable in Settings (and Mac/iPad sidebar), and pass automated accessibility audits in Light/Standard and Dark/Accessibility-XXXL.

**Acceptance Scenarios**:

1. **Given** Group A and Group B both contain a note or photo at the same relative path (for example, `README.md` or `assets/photo.jpg`), **When** the user switches between Group A and Group B, **Then** each group renders exclusively its own Markdown text, rendered photos, contacts, tags, calendar items, todos, and change history.
2. **Given** a user belongs to multiple groups on iPad or Mac, **When** viewing the main workspace sidebar, **Then** the sidebar clearly identifies the currently active household name (falling back to "Spiti+" only when no group is active) so the user always knows which household they are viewing.
3. **Given** a user views the **Groups** section in Settings in Light Mode, Dark Mode, or at the largest accessibility text size with VoiceOver enabled, **When** navigating the **+** button, active group row, inactive group rows, and Group Settings screen, **Then** every control meets touch-target and contrast requirements, wraps cleanly without truncation of critical status, and announces whether each group is active (opens settings) or inactive (switches group).

---

### Edge Cases

- **Existing single-group user upgrading**: A user who already has a linked household before this feature ships MUST have their existing group automatically registered as the sole active group in the Groups list on first launch, with zero data loss or re-enrollment required.
- **Unsaved failed draft when switching**: If the active workspace currently has a note whose local save failed (an unsaved recovery draft), attempting to switch groups or add a new group MUST warn the user and keep them in the current group until the draft is saved or resolved, preventing silent data loss.
- **Joining a group the device already belongs to**: Scanning or opening an invite link for a household group that is already in the device's Groups list MUST NOT create a duplicate local group; instead it informs the user they are already in that group and offers to switch to it (if inactive) or keeps them there (if already active).
- **Duplicate group names**: Two distinct joined groups may share the same human-readable name (for example, two separate groups both named "Family"); the system tracks groups by unique group identity so switching, renaming, and unlinking always target the exact intended group.
- **Per-group profile identity**: Because each group has an independent membership roster, editing the user's display name in Profile updates only the currently active group's local identity and roster; creating a new group pre-fills the current display name as a convenient default that the user may customize.
- **Renaming while offline or while revoked**: Renaming the active group succeeds immediately offline and syncs to other peers when next connected; if the device's membership in the active group has been revoked (approval required), group renaming and inviting are disabled while switching to other joined groups and unlinking remain available.
- **Mac local folder coexistence**: On Mac, if the user switches to a local **Notes Folder** while also having joined groups, all joined groups remain listed as inactive in Settings; tapping any joined group switches cleanly from the local folder back to that synced household without deleting the local folder on disk.
- **Unlink failure**: If preserving the private local backup fails during unlink (for example, full device storage), the unlink aborts cleanly with an actionable alert and the group remains active and untouched.
- **Background inactivity**: Inactive groups do not run active peer sync or live presence sessions while another group is active; switching to an inactive group immediately resumes syncing for that group and catches up on changes made by other members while it was inactive.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: The app MUST maintain a persistent registry of all household groups joined on the device, with each group backed by a completely isolated local workspace containing its own notes, assets, membership roster, sync identity, and per-group display name.
- **FR-002**: Exactly one household group (or on Mac, optionally one local folder) MUST be active at a time; inactive groups MUST pause peer synchronization and live presence until activated.
- **FR-003**: On upgrade from a single-group installation, the app MUST automatically register the existing linked household in the Groups registry without migrating or disturbing its stored notes, history, or peer credentials.
- **FR-004**: In Settings, the **Groups** section header MUST display a **+** control on its trailing edge that reveals **Create a Group** and **Join a Group** actions.
- **FR-005**: The **Groups** section in Settings MUST list every joined group with its current name and member count, clearly distinguishing the active group from inactive groups using non-color-only cues (such as active label/state and disclosure indicator).
- **FR-006**: Tapping an **inactive** group in Settings MUST pause the currently active group, switch the app to the selected group, clear any transient UI state or in-memory caches from the previous group, dismiss Settings, and open the selected group's Home screen—working both online and offline.
- **FR-007**: Tapping the **active** group in Settings MUST navigate to that group's settings screen (`Settings > Group`), where the user can edit the group's name, navigate to **Members** (to view the roster and invite new members), or unlink the device from that group.
- **FR-008**: Creating a new group from Settings MUST validate a non-blank group name and display name (within the existing name length limit), initialize an independent workspace and membership roster, register and activate the new group, and preserve all previously joined groups intact.
- **FR-009**: Joining a group from Settings MUST reuse the QR scanning, clipboard paste, and manual invite-link entry flow, enroll into a new isolated workspace, register and activate the new group on success, and leave the previously active group untouched if enrollment fails.
- **FR-010**: Opening an external Spiti+ invite link while already linked to a group MUST inspect the invite's group identity: if the device is already joined to that group, inform the user (offering to switch if inactive); otherwise, ask confirmation showing the invited group's name before enrolling and switching to it.
- **FR-011**: Saving a valid edited group name in the active group's settings MUST update the shared group identity in the group's replicated membership record so the renamed group name displays immediately locally and propagates to all group peers without interrupting sync authorization or presence sessions.
- **FR-012**: Unlinking the active group MUST preserve a private local backup copy of its notes and remove that group from the Groups registry; if at least one other joined group remains, the app MUST activate another remaining group immediately; if no joined groups remain, the app MUST return to dedicated Onboarding.
- **FR-013**: Switching away from a group or starting group creation/joining MUST check for unsaved failed local drafts in the active workspace and block the switch with a clear warning until resolved so no user edits are lost.
- **FR-014**: Switching groups MUST isolate all in-memory view and media state—including navigation stacks, search queries, filters, sidebar tree state, live collaborator overlays, and decoded image caches—so zero content from a previous group can ever appear in another group.
- **FR-015**: All new and updated Settings, Groups list, Add Group menu, and Group Settings screens MUST support Light Mode, Dark Mode, Dynamic Type up to the largest accessibility text size, VoiceOver (announcing active vs. inactive state and action hints), and accurate device wording (`iPhone`, `iPad`, or `Mac`).
- **FR-016**: All constitutional privacy and verification boundaries MUST hold across multiple groups: no group notes, credentials, or invite secrets in diagnostic logs, and all automated verification MUST use disposable synthetic workspaces and identities.

### Key Entities

- **Joined Group Entry**: A local registry entry representing one household group this device belongs to, tracking its unique group identifier, isolated workspace location, last-known display name, last-known member count, and last-active timestamp.
- **Active Workspace Selection**: The single currently active household workspace (or Mac local folder) driving the app's UI, editor, and peer synchronization session, persisted across app launches.
- **Shared Group Identity**: The replicated group record inside a household's membership file consisting of an immutable unique group identifier (used for sync authorization and duplicate detection) and a mutable human-readable group name.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: A user joined to two or more households can switch from the active group to an inactive group in **2 taps** from Home (`Settings` → tap inactive group), with the switch completing in under **500 milliseconds** offline or online.
- **SC-002**: A linked user can start creating or joining an additional household in **2 taps** inside Settings (`+` → `Create a Group` or `Join a Group`) without unlinking their current group.
- **SC-003**: **100%** of cross-group switches exhibit **0** data leaks across notes, contacts, images (even with identical relative asset paths), calendar events, todos, search results, and member rosters.
- **SC-004**: Renaming an active group updates the local UI immediately and propagates to synced peers on the next sync cycle with **0** sync authorization or presence failures.
- **SC-005**: Unlinking one group while other joined groups remain transitions directly to a remaining group **100%** of the time while preserving a private local backup of the unlinked group's notes; unlinking the last joined group returns to Onboarding **100%** of the time.
- **SC-006**: Automated visual and accessibility reviews across Settings (single-group and multi-group states), Add Group menu, Create/Join flows from Settings, and Group Settings (including group rename) pass with **0** unexempted accessibility failures in Light/Standard and Dark/Accessibility-XXXL, achieving **9/10+** on both UX Heuristics and iOS HIG checks with **0** Severity 3+ usability issues.

## Assumptions

- **Single active sync session**: Only the active group runs peer sync and live presence. Background synchronization of inactive groups is intentionally out of scope to keep network/battery behavior simple and aligned with "Only one group can be active at a time."
- **Group list ordering**: Joined groups in Settings are displayed in a predictable alphabetical order by group name (with stable tie-breaking) so rows do not jump unexpectedly when inspecting the list, while the active group is clearly highlighted with an `"Active"` indicator and disclosure chevron.
- **Group rename authority**: Consistent with Spiti+'s flat peer-owned household model (where any enrolled member can invite others and edit shared notes), any active member of a group can rename that group; role-based admin permissions are out of scope.
- **Display name per group**: Profile display names remain scoped per group workspace (matching each group's independent `.household.json` roster), with the active group's display name pre-filled as the default when creating a new group.
- **Unlinked backup retention**: Private backup workspaces created during unlink remain preserved in app storage outside the active Groups registry (matching existing `011` safety behavior) rather than appearing as active switchable groups.
- **Member management scope**: Within Group Settings, "members, etc." continues to build on the existing `Members` roster and `Invite Member` flow; in-app member revocation remains a separate follow-up scope.
