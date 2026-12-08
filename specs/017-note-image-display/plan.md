# Implementation Plan — Note image display

**Date** 2026-12-09 · [Spec](spec.md)

## Summary

Use one width calculation for TextKit’s inline reservation and the image button. Derive the loaded preview’s height from the attachment’s proportions, with room for a minimum touch target. Refresh that reservation on pane resize and from the existing asset revision. Use the existing photo viewer with an item-driven full-screen cover and the full safe content viewport.

## Technical Context

SwiftUI owns navigation and the viewer. `MarkdownPresentation` owns the image-line reservation and `BlockNoteEditor` updates it when editor bounds change. The gutter places the attachment button in the text view so swipes over the image scroll the note. The app targets iOS 17 and also builds for Mac Catalyst. Existing Markdown paths and asset revisions supply and refresh the local image.

## Constitution Check

Display reuses the already authorized local file read and existing explicit Share action. Note text, attachments, sync and permissions require no writes or migration. Verify through the note’s normal entry point with disposable synthetic data.

## Project Structure

- `apps/ios/Spiti/MarkdownEditorControls.swift` and `BlockNoteEditor.swift` own inline sizing and placement.
- `apps/ios/Spiti/WorkspaceViews.swift` presents `PhotoViews.swift`.
- `apps/ios/SpitiUIReviewTests/BlockWorkspaceWorkflowTests.swift` exercises the interaction with a fixture from `SpitiApp.swift`.

## Design and Verification

[Platform and layout decisions](research.md) · [Presentation state](data-model.md) · [UI contract](contracts/note-image.md) · [Review steps](quickstart.md)
