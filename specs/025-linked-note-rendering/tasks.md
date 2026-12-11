# Implementation tasks

- [X] T001 Add regression coverage for YAML metadata, wiki links and the synthetic note review.
- [X] T002 Index linked descriptions and render them on the existing TextKit list preview path.
- [X] T003 Verify deterministic tag colors on the editor and preserve tag navigation.
- [X] T004 Run targeted unit tests and simulator review in both appearances and at accessibility text size.

## Verification

- 70 focused unit tests passed on M1.
- iPhone 18 Pro, iOS 27.0, light and Large. Descriptions cleared the next row, linked-note navigation returned to Home, and tapping `#status/plan` applied the exact search filter. The linked checklist workflow also passed.
- iPhone 18 Pro, iOS 27.0, dark and Accessibility XXXL. Inspected screenshots of the full-color tags and stacked descriptions. The same link and search workflow passed.
- iPad Pro 11-inch (M5), iPadOS 27.0, light and Large. Inspected the split-view screenshot and verified opening a link, returning through sidebar Home and tapping the full tag.
- Compared before and after screenshots of the same synthetic iPhone note. The candidate builds for iOS devices and Apple Silicon Mac Catalyst passed on M1.
