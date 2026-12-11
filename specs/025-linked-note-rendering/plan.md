# Implementation Plan for linked-note descriptions and hashtag colors

**Branch** `025-linked-note-rendering` · **Spec** [spec.md](spec.md)

## Summary

Index descriptions from target frontmatter and extend the native editor's linked checklist preview layout to render them on linked list items. Preserve Spiti+'s Opensidian-compatible tag palette through the text view's link styling and index the full whitespace-delimited tag.

## Technical context

Swift, SwiftUI, UIKit TextKit, local Markdown workspace index, Yams for reading YAML scalar values. One shared editor for iOS 17.5+, iPadOS and Mac Catalyst. Use existing workspace change notifications and index each note once per content change. Verify with XCTest and the simulator UI review.

## Constitution check

Pass before research and after design. Presentation reads only the current workspace and writes neither Markdown nor derived metadata. No changes to permissions, automation, telemetry or network access. The project keeps Markdown authoritative. Verification uses a disposable simulator with synthetic notes.

## Project structure

`WorkspaceIndex` indexes metadata from `NoteDocument`. `BlockNoteEditor` resolves list targets through the existing workspace resolver. `MarkdownEditorControls` measures labels against the visible link and applies the existing tag colors. Model and workflow coverage lives in the existing Spiti and SpitiUIReview test targets.
