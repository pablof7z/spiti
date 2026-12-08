# Tasks — Note image display

## Read a whole inline image

- [x] T001 [US1] Fit the image, reserve its natural height, and keep it scrollable in `apps/ios/Spiti/MarkdownEditorControls.swift`. Refresh reservation on editor resize in `apps/ios/Spiti/BlockNoteEditor.swift` (FR-001, FR-002).

## Inspect a photo full screen

- [x] T002 [US2] Present the fitted viewer with existing controls and unavailable state in `apps/ios/Spiti/WorkspaceViews.swift` and `apps/ios/Spiti/PhotoViews.swift` (FR-003, FR-004, FR-005).

## Verification

- [x] T003 Add the synthetic photo fixture in `apps/ios/Spiti/SpitiApp.swift` and exercise sizing, photo opening and dismissal in `apps/ios/SpitiUIReviewTests/BlockWorkspaceWorkflowTests.swift`. Cover asset arrival and width changes in `apps/ios/SpitiTests/Spec010FeatureTests.swift` (SC-001–SC-003).
- [x] T004 Run the review in `specs/017-note-image-display/quickstart.md`, inspect screenshots, and record the results there.

T001 and T002 feed the focused review in T003 and T004. Each user story can be verified independently via the same note.
