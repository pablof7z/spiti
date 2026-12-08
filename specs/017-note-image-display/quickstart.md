# Review note image display

Run `BlockWorkspaceWorkflowTests/testInlinePhotoFitsAndOpensFullScreen` in the `SpitiUIReview` scheme on a dedicated iPhone simulator. Repeat with dark appearance and accessibility XXXL, and on an iPad. See the [app review guide](../../apps/ios/DESIGN.md#review-a-running-build) for commands, settings and screenshot export.

The fixture opens through the Home note. Inspect the tall attachment’s top and bottom as you scroll, the text below it, and the full-screen viewer at initial and enlarged scales. Confirm Done returns to the same position, the wide image fits, and the unavailable view can be dismissed. Check screenshots and accessibility audit output.

## Verification on 2026-12-09

| Device | OS | Appearance and type size | Result |
| --- | --- | --- | --- |
| iPhone SE (3rd generation) | iOS 26.5 | Light, standard | Inline sizing, full-screen opening, zoom, dismissal, and unavailable photo passed. |
| iPhone SE (3rd generation) | iOS 26.5 | Dark, accessibility XXXL | Same photo flow passed, along with the image and link backspace regression. |
| iPad (A16) | iPadOS 26.5 | Light, standard | The photo flow passed from the regular-width sidebar layout. |

Reviewed the screenshots against the original report. The tall image scrolls through both edges, the following text stays below it, and the viewer fills the window with Done and Share visible. The unavailable message wraps at accessibility XXXL. The viewer’s automated accessibility audit passed. Accessibility names and activation were checked by automation. VoiceOver traversal and physical devices were outside the review.

All 120 unit tests passed, including reflow on an editor width change and on asset arrival. The Mac Catalyst build passed.
