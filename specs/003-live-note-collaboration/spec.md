# Feature Specification · Live Note Collaboration

**Feature** `003-live-note-collaboration` · **Created** 2026-12-04

**Input** Add Google Docs-style editing awareness to the plain-text Household Notes editor on iPhone.

## User scenarios

### US1 · See a collaborator edit the same note (P1)

Pablo and Marina are updating a shared list. Pablo sees Marina's words appear and can tell which passage she is editing from her named cursor. If she selects text, he sees a light highlight in the same color. He can keep typing in his own spot.

1. With both phones online in the same note, entering text or moving the caret on one phone updates the other within the live target.
2. Selecting a passage shows the selection on the other phone. After brief inactivity, the name tag recedes while the editing location remains visible.
3. While both people type, each phone preserves its own caret relative to its text, keyboard, and reading position. Both see the same confirmed merge after the edits sync.

### US2 · Keep writing through a disconnect (P1)

Marina loses connectivity. Pablo stops seeing her cursor and keeps working. Marina's edits save on her phone and sync when she reconnects.

1. Leaving the note or backgrounding the app clears the cursor promptly. An abrupt disconnect clears it within 15 seconds.
2. Offline edits survive closing and reopening the app. Reconnecting with the same note open restores live editing and converges through the existing sync flow.
3. Devices in different notes receive editing activity only for the note they have open. A person alone in a note sees the usual editor.

## Requirements

- **FR-001** Use the device's chosen display name for its live cursor and visually distinguish simultaneous editors even when they share an invite credential.
- **FR-002** Show a collaborator's caret and selection only when the editor can locate them against the text currently rendered on that device. Keep names readable in light and dark appearances and expose collaborator names to VoiceOver.
- **FR-003** Preserve native keyboard, selection, scroll, and accessibility behavior, including during incoming changes. Local typing saves through the existing offline-first workflow.
- **FR-004** Deliver confirmed shared edits and fresh cursor movement with a one-second target under stable Wi-Fi. Failed or missed live delivery recovers through the existing sync flow.
- **FR-005** Limit live traffic to approved credentials and one open note per connection. Keep names, cursor positions, note text, and credentials out of operational logs. Discard live activity when its session ends or expires.
- **FR-006** Use the existing staging destination on kind2 and synthetic or explicitly approved notes for verification.

## Success criteria

- **SC-001** On two iPhones on stable Wi-Fi, at least 9 of 10 short typing bursts and 9 of 10 caret or selection changes appear on the observing phone within one second. Measure typing from the final keystroke of each burst.
- **SC-002** Both phones can type in the same paragraph while each keeps its local editing position. The note converges under the current merge rules, and a remote marker never points at unrelated text during overlap or catch-up.
- **SC-003** The two-phone trial verifies close, background, airplane mode, reconnect, opening different notes, and two names sharing one credential. It also checks denial and revocation without exposing credentials or note content in logs.
- **SC-004** The native UI review covers the keyboard, VoiceOver names, Reduce Motion, light and dark appearances, and a large Dynamic Type size. Capture evidence with synthetic text.

## Scope

Foreground collaboration in the existing plain-text note editor for the two-phone staging pilot. The [base pilot](../002-collaborative-ios-notes/spec.md) defines note storage, invites, and merge behavior.
