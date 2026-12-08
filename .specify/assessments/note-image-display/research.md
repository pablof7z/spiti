# Idea Research — Note image display

- **Slug** `note-image-display`
- **Created** 2026-12-09
- **Evidence confidence** high for the two reported behaviors

## Users & Demand

Pablo’s screenshots show that portions of a tall attachment are missing inline and that tapping the attachment shows a sheet. He asked to see the whole image in the note and to open it full screen. [Intake](intake.md)

## Prior Art

Spec 010 calls for inline rendering and an existing zoomable viewer. Its implementation plan already calls for full-screen presentation. [Spec 010](../../../specs/010-home-feed-crm-and-photos/spec.md) · [Plan](../../../specs/010-home-feed-crm-and-photos/plan.md)

## Data & Constraints

The editor caps image height at 260 points and fills that frame by cropping. Its existing photo-opening path uses a sheet and loads the stored attachment. The viewer already has fit, zoom, Share and Done; missing images have an unavailable state. [Editor](../../../apps/ios/Spiti/MarkdownEditorControls.swift) · [Presentation](../../../apps/ios/Spiti/WorkspaceViews.swift) · [Viewer](../../../apps/ios/Spiti/PhotoViews.swift)

## Evidence Against the Idea

The open viewer already shows the whole attachment at its initial scale, so the defect does not prevent access to the full photo. Natural-height previews will give tall images more space and push following text further down the note. [Intake](intake.md) · [Viewer](../../../apps/ios/Spiti/PhotoViews.swift)

## Gaps & Open Questions

The request specifies full-screen presentation. Any additional Instagram gesture or transition is unspecified. [Intake](intake.md)
