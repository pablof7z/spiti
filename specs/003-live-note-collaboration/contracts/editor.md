# Native Editor Contract

Open an existing note from **Notes** and write with the system keyboard. When Marina types elsewhere in that note, her words appear beside a colored caret, with a compact **Marina** tag. A selected passage gets a soft tint in the same color. The inline name appears on arrival or renewed activity and fades after two seconds. Quiet heartbeats keep the cursor alive without extending the tag.

## Presentation

- Keep the document as the primary surface. Use a thin caret with a small cap, a translucent selection fill, and a semantic caption label on a contrasting background. Keep body text legible in both appearances. Choose a stable color per peer for that editor session and use the name as well as color.
- A compact initials indicator in the editor toolbar keeps the active collaborator identifiable when the cursor is offscreen or temporarily cannot be positioned. The VoiceOver label includes the display name and “editing”. Keep this read-only and present only while a peer is editing. Avoid announcing every cursor move.
- Keep names within the viewport and away from the system selection handles. Shorten the visible tag at large text sizes while preserving its full accessible name. Fit the default layout with the keyboard open on a compact iPhone. Use immediate updates with Reduce Motion.
- After Back, backgrounding, disconnection, or lease expiry, clear the decoration. Keep existing local-save and sync feedback available when it affects the next action.

## Native input and alignment

- Bridge one `UITextView` via `UIViewRepresentable`. Derive positions through UIKit, verify offset round trips, and use `caretRect(for:)` and `selectionRects(for:)` for the actual layout. Convert rectangles to the overlay's coordinate space and clip to the editor viewport. Recompute on scroll, size, text, and layout changes.
- Keep the overlay out of hit testing and VoiceOver traversal. The real text view owns tap, drag, text selection, keyboard, copy and paste, undo, and accessibility focus.
- Presence changes alone leave the editor buffer, local selection, first responder, and scroll position intact. When a confirmed edit changes visible text, preserve local selection relative to surviving text and keep the viewport anchored. If the selected text was replaced, clamp locally to a valid nearby text boundary. Skip programmatic update callbacks. Preserve marked text until input commits as specified in the [data model](../data-model.md).

Use the [native UI review guide](../../../apps/ios/DESIGN.md#review-a-running-build) and [Apple accessibility and color guidance](https://developer.apple.com/design/human-interface-guidelines/accessibility) when verifying the interface.
