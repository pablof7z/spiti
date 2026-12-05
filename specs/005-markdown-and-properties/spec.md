# Feature Specification · Markdown Editing and Note Properties

- **Feature** `005-markdown-and-properties`
- **Created** 2026-12-05
- **Status** Draft
- **Input** Add bullets, checklists, bold, and household @mentions to Household Notes. Give every note a top-right Properties button for editing frontmatter, including custom text properties and built-in people fields. [Assessment and decision](../../.specify/assessments/markdown-and-properties/decision.md)

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Format a note while writing (Priority P1)

A member turns a packing note into bullet points, calls out an important phrase in bold, and checks off items as they pack. Those actions are available from the writing surface.

**Why this priority** — Formatting and interactive checklists make everyday notes useful immediately, including offline.

**Independent Test** — On a compact iPhone, create a synthetic note, add a bullet and checklist item, bold a selection, and mark the item done. Close and reopen the note offline.

**Acceptance Scenarios**

1. **Given** a focused note editor, **when** a member uses the controls near the keyboard, **then** they can turn a line into a bullet, add a checklist item, and apply or remove bold from selected text without dismissing the keyboard.
2. **Given** an unchecked or checked item and the note open, **when** the member taps its checkbox, **then** it toggles and the change persists when they reopen the note. They can undo a mistaken toggle.
3. **Given** existing compatible Markdown in a note, **when** the member opens it, **then** they see the supported formatting and can keep editing the text, including while offline.

### User Story 2 - View and edit a note’s properties (Priority P1)

A member opens an existing note and uses its top-right **Properties** button to inspect the note’s information. They add a freeform property, change its key and value, then remove it when it is no longer needed.

**Why this priority** — Document properties need an obvious entry point and a complete editing flow on any note.

**Independent Test** — Use Properties on a note with no frontmatter and on a note with existing properties. Create, view, rename, edit, and delete a custom property. Return to the note and reopen it offline.

**Acceptance Scenarios**

1. **Given** an open note with or without the keyboard visible, **when** the member taps **Properties**, **then** they see that note’s fields or an empty form with a clear way to add a property. Returning keeps the same note, its unsent edits, and its reading position.
2. **Given** a custom property, **when** the member renames its key, edits its text value, or removes it, **then** the change survives reopening and leaves the body and unrelated properties intact. Built-in names stay reserved, and a duplicate or blank key is reported with the member’s input retained for correction.
3. **Given** an older note with frontmatter and a titled body, **when** the member opens the editor or returns to the list, **then** the title and preview come from the body. If the note contains entries the form cannot safely edit, those entries are preserved.

### User Story 3 - Mention and assign the right household member (Priority P1)

A member mentions a person in a shared note and chooses who is responsible. The note records its creator when the app knows who created it, and people fields remain intelligible when a person changes their name or leaves the household.

**Why this priority** — Sharing a name in a note is useful only when the household can tell which person it refers to.

**Independent Test** — Use a synthetic household with two same-name people and one person on two devices. Create a note, pick a mention and assignee, verify the creator, and reopen on another approved device.

**Acceptance Scenarios**

1. **Given** two people with the same display name, **when** the writer types `@` or uses **Mention**, **then** the app lets them distinguish the matches and inserts a reference to the selected person. The same choice resolves to the same person on another device or after a rename.
2. **Given** a device linked to a known member, **when** they create a note, including offline, **then** **Created by** is filled with that member. In Properties, the member can correct the creator using the people picker and can select, replace, or clear a single **Assigned to** value.
3. **Given** a previously saved person reference and that person has since left the household, **when** another member opens the note, **then** they can understand the existing reference. That person is unavailable for new selections after the roster refreshes.
4. **Given** a legacy note with no recorded creator, **when** someone opens it, **then** the creator is unset and may be filled deliberately. If the current device has no linked member, creating a note still works and leaves the creator unset.
5. **Given** an approved replacement device, **when** the household approver links it to an existing member, **then** both installations represent the same person in the roster. A device without household approval receives neither the shared note nor the roster, even if a note refers to that person.

### User Story 4 - Keep changes when devices reconnect (Priority P1)

Two members update a note offline. One edits its body while the other updates its properties. They can also change the same assignment independently and see a single result when both devices catch up.

**Why this priority** — A successful edit must survive a disconnected session and preserve independent household work.

**Independent Test** — On two approved devices, open the same synthetic note, disconnect both, edit the body and properties, then reconnect in both orders. Repeat with competing assignments, including when both devices add the field to a note without an assignment.

**Acceptance Scenarios**

1. **Given** disconnected devices, **when** one changes the body and the other changes a property or both change different properties, **then** all independent changes survive local reopen and appear together once both sync.
2. **Given** conflicting edits to the same property, including two new assignee selections, **when** the devices sync, **then** the later confirmed edit determines that property. Both devices show one value for the field, and the previous submission remains available for recovery.
3. **Given** an offline device with a previously loaded household roster, **when** the member chooses a known person, **then** the choice is saved locally and shown as pending until confirmed. When a roster has never been loaded, the app explains why people choices are unavailable and leaves the note and custom properties editable.
4. **Given** a local save fails or sync is interrupted, **when** the member retries, **then** their pending changes are retained, the app distinguishes a failed or pending save from confirmed sync, and retries produce no duplicate properties or references.

### Edge Cases

- A pasted plain-text note can start with a line that resembles a frontmatter delimiter. Treat ambiguous or malformed blocks as preserved content. Explain that the form cannot safely edit them, and keep the text available.
- Recognized frontmatter can include entries outside the form’s supported types. Keep those entries intact when safely editing other fields. Preserve Unicode, punctuation, and multiline text values in custom fields.
- If the roster changes while a device is offline, preserve existing mentions and assignments with an understandable label. A stale selection never switches to a different person with the same name.
- Opening Properties and returning must preserve note selection and scroll behavior. Opening or dismissing the keyboard, switching input methods, or receiving a live edit must not lose local text.
- Duplicate or reserved keys, changes to a property while another device renames or deletes it, and first-time concurrent frontmatter creation each have one deterministic result per affected property with recoverable submissions.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001** While the member edits a note, the app MUST show keyboard-adjacent formatting controls. **Format** MUST expose bold and bulleted lists. **Checklist** MUST be directly available. The member MUST be able to apply or remove formatting, toggle a checklist item from the open note, and undo the toggle.
- **FR-002** The app MUST display and edit the supported Markdown subset in existing and new notes, keeping note text readable in plain-text form and preserving unsupported syntax or unrelated content.
- **FR-003** Every open note MUST have a top-right **Properties** action reachable with or without the keyboard. It MUST open a dedicated form for the current note. Standard Back navigation MUST preserve the note’s draft and reading position.
- **FR-004** The Properties form MUST let a member view, add, rename, edit, and delete custom frontmatter properties. Custom keys MUST be nonblank, single-line freeform text. Custom values MUST be freeform text, including empty and multiline values. Key comparison MUST ignore surrounding whitespace and case. A rejected edit MUST retain user input and explain the issue.
- **FR-005** The note body MUST supply the title and preview. Editing supported properties MUST preserve the body and unrelated frontmatter. If the app cannot safely interpret an existing block, it MUST preserve the original content and explain why the form cannot edit it.
- **FR-006** The app MUST expose **Created by** and **Assigned to** as built-in people fields. On new notes, it MUST auto-fill **Created by** when the current member is known and allow a deliberate correction with the picker. It MUST allow selecting, replacing, and clearing one **Assigned to** value. Legacy or anonymously created notes MUST remain unset until a member explicitly chooses a creator.
- **FR-007** Typing `@` in the note or using the **Mention** action MUST offer matching household members and insert a reference only after selection. Mentions and built-in people fields MUST use the same household roster. These document references MUST carry no change in permissions or notification delivery.
- **FR-008** The household approver MUST be able to associate an approved installation with a known member during provisioning or leave it unlinked. Multiple approved installations may represent the same member. The member’s references MUST stay matched after a rename, device replacement, or departure, and people with identical display names MUST be distinguishable when choosing.
- **FR-009** The app MUST offer previously loaded eligible members when offline and explain unavailable people selection without blocking ordinary note or property editing. It MUST retain readable references to departed members and remove them from future selections once the local roster has refreshed.
- **FR-010** Formatting changes, mentions, and property edits MUST survive offline reopen and use the note’s normal saving, sync, and retry behavior. Independent edits MUST converge together. For a conflicting property the later confirmed change MUST determine the outcome while preserving the previous submission for recovery, including concurrent additions under the same key.
- **FR-011** Only devices authorized for the shared note’s household MAY receive its shared content and roster. Note properties MUST NOT grant access. The existing note service MUST remain the sharing destination, with household content, roster entries, and credentials kept out of diagnostic logs.
- **FR-012** The formatting and Properties flows MUST preserve ordinary typing, selection, undo, and dismissal. They MUST remain operable with VoiceOver, large Dynamic Type, light and dark appearances, and software and hardware keyboards on supported iPhone and iPad layouts.

### Key Entities

- **Note body** — The member’s readable Markdown text, including formatting, task state, and mentions. Its first nonblank line supplies the note title.
- **Frontmatter property** — An editable key and value belonging to one note. Custom properties contain text. Built-in people fields reference a household member.
- **Household member** — A roster entry identified independently of its display name and distinct from any one approved device.
- **Mention** — A reference to a roster member inside the body of a note.
- **Recoverable submission** — A submitted version retained to recover a body or property edit superseded by a conflict.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001** In a synthetic compact-iPhone walkthrough, a participant can add a bullet, bold text, add and toggle a checklist item, insert a mention, and open Properties without coaching. Record whether each of the six actions succeeds.
- **SC-002** A two-device trial verifies that all five custom property operations — view, create, rename, edit, and delete — persist after offline reopen and sync. The original note text, title, preview, and unrelated properties remain intact.
- **SC-003** A roster trial shows that a creator, mention, and assignment point to the intended person on both devices, including two matching display names, a rename, and the same person on two approved devices. A departed member remains identifiable in an old note and is unavailable for new selection after refresh.
- **SC-004** Run independent body/property edits and competing assignment changes in both reconnect orders. Both devices converge after catch-up, with zero lost independent changes and exactly one assignment when both submissions assign different people.
- **SC-005** The native UI review exercises the toolbar, a checkbox, mention results, and the Properties form on a compact iPhone and iPad. Cover large type, light and dark appearances, VoiceOver, hardware keyboard access, Back, and keyboard dismissal. Use synthetic data for captured evidence and the two-device staging trial. [Native UI review](../../apps/ios/DESIGN.md#review-a-running-build)

## Assumptions

- Start with bullets, checklists, and bold. Mentions are in-note references and **Assigned to** holds one optional person. Task reminders, notifications, and general rich-text editing are future scope.
- New notes attribute a known creator automatically. A creator correction updates the document property. Older authorship is supplied by the household member who knows it.
- The existing device approval and note sharing workflow remains in place. Provisioning a device against a minimal roster is sufficient for the first release. Broader account and membership administration is outside the feature.
- Use the existing offline and live note specifications as the baseline for catch-up, failure recovery, authorization, and staging. [Offline notes](../002-collaborative-ios-notes/spec.md) · [Live collaboration](../003-live-note-collaboration/spec.md)
