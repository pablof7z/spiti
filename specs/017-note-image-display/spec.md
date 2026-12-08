# Feature Specification — Note image display

- **Feature** 017-note-image-display
- **Created** 2026-12-09
- **Status** Approved for implementation. [Assessment](../../.specify/assessments/note-image-display/decision.md)

## User Scenarios & Testing

### User Story 1 — Read a whole inline image (P1)

As a household member reading a note, I can see the whole image in place as I scroll, including the first and last lines of a tall screenshot.

1. Given a note with a locally available tall image followed by text, when I swipe over the image, the note scrolls. Both ends of the image and the text below are visible in order.
2. Given a wide image or a resized note pane, when I read the note, the image fits the available width and its proportions are retained.

### User Story 2 — Inspect a photo full screen (P1)

As a household member reading a note, I can tap a photo to inspect it in a dedicated full-screen view and return to what I was reading.

1. Given a visible photo, when I tap it, the viewer covers the note and displays the whole photo at the largest fit within its viewport.
2. Given the open viewer, when I zoom, the image enlarges. Done returns to the same part of the note. Share remains available for an explicit user action.

### Edge Cases

- A missing or unreadable image retains the inline placeholder. Opening it shows the unavailable message and Done. A stored local photo remains available offline.
- Small, wide, and tall images preserve their proportions. An unusually short display still has a usable tap target.

## Requirements

- **FR-001** Display the full image in the note, preserving its aspect ratio and fitting the available text width.
- **FR-002** Recompute the inline image layout when the note width or local attachment availability changes, keeping following content below the image.
- **FR-003** Present an opened image full screen, initially fitting the whole image, with zoom and Share available.
- **FR-004** Provide a named inline action, a visible dismissal action, and a dismissible unavailable state. Return to the same note and reading position on dismissal.
- **FR-005** Display uses existing local attachment data and paths. Opening and viewing require no additional permissions, writes, or external access. Sharing remains a separate user action through the system share UI.

## Success Criteria

- **SC-001** A tall synthetic image shows both edges inline and retains its proportions within layout rounding on compact and regular-width displays.
- **SC-002** One tap opens a viewer with no note or tab bar visible underneath. One action closes it and restores the reading position.
- **SC-003** The inline control, viewer, and unavailable state remain readable and dismissible in light and dark appearance, including large accessibility text.

## Assumptions

Full size means the largest initially uncropped fit in the viewport. The Instagram reference describes full-screen presentation. Existing attachments retain their saved resolution.
