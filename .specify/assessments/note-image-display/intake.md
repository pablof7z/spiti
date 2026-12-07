# Idea Intake — Note image display

- **Slug** `note-image-display`
- **Created** 2026-12-07
- **Source** Pasted request and two attached Spiti+ iOS screenshots
- **Type** fix

## Idea (as captured)

> [Image #1] inlining an image should show the full image in the document (i.e. adjust the resizing so the preview doesnt crop it) [Image #2]
>
> opening the image should open it full size; not as a sheet, like instragram does

## Restated

Show the whole image inline in the note, resizing it to fit the document while preserving its aspect ratio. Tapping the image should open it in a full-screen viewer, with Instagram as the reference for how it opens.

## Origin & Context

- **Raised by** Pablo Fernandez on 2026-12-07.
- **Trigger** Image #1 shows a tall attachment cropped in the note. Image #2 shows the same attachment opened in a rounded sheet, with part of the underlying screen still visible above it.
- **Related work** [Spec 010’s photo story](../../../specs/010-home-feed-crm-and-photos/spec.md#user-story-4--resized-photo-captureupload-inline-rendering--binary-peer-sync-priority-p1) already covers inline rendering and opening a zoomable viewer. Its [implementation plan](../../../specs/010-home-feed-crm-and-photos/plan.md) calls for full-screen presentation.

## First-Glance Unknowns

- [NEEDS CLARIFICATION: What should “full size” mean at opening for an image with a different aspect ratio from the screen?]
- [NEEDS CLARIFICATION: Beyond full-screen presentation, which parts of the Instagram interaction matter, if any?]
