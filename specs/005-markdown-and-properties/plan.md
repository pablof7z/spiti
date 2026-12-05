# Implementation Plan · Markdown Editing and Note Properties

- **Branch** `feat/markdown-and-properties`
- **Date** 2026-12-05
- **Feature** [spec.md](spec.md)

## Summary

Keep one Markdown document as the note’s saved and synced representation. The UIKit editor displays its body, and a dedicated SwiftUI Properties form edits its leading frontmatter. Reuse device approval and revision receipts. Deliver an authorized, cached roster and merge recognized property keys independently of the body.

## Technical Context

| Area | Choice |
| --- | --- |
| App | Swift compilation mode 5, SwiftUI navigation/form, and the existing UIKit text view. iOS 17 and later. |
| Backend | Node 24, TypeScript, SQLite, existing HTTP sync and WebSocket live state. |
| Storage | Existing local checkpoint and full-text revisions. Add stable member records and optional links from approved installations. |
| Verification | Existing XCTest, native synthetic-data UI review, Node tests, and synthetic staging trials. |
| Scope | The current single-household service and existing notes. No broad Markdown parser, account system, notification service, or new sharing destination. |
| Performance | Preserve the current live-collaboration and catch-up targets. Keep presentation changes out of text offsets, and reuse the existing text merger for the body. |

## Constitution Check

- Household approvers provision member-linked installations. An in-app invite issues an unlinked credential and never forwards the caller’s credential.
- Only a currently approved installation receives the roster. A property or mention changes no permissions. The existing note service remains the only sharing destination and logs only status and timing.
- The complete note remains readable Markdown. A document parser owns the editable frontmatter subset. The editor works directly on the body’s underlying characters.
- Property changes use the same local transaction and sync queue as text. Three-way merge picks one value per key, and existing receipts retain losing submissions. Operator provisioning supports the existing credential rotation and revocation path.
- Verify with synthetic notes, both sync orders, authorization cases, and a real iPhone simulator interaction. Staging activation and linked credential issuance follow explicit deployment authority and the current staging runbook.

No constitution exceptions were identified after design. [Technical decisions](research.md) · [Data model](data-model.md) · [Contracts](contracts/document.md) · [Validation](quickstart.md)

## Project Structure

- `apps/backend/src` owns the frontmatter merge, roster records, provisioning, and delivery in sync and invite responses.
- `apps/ios/HouseholdNotes` owns the frontmatter editing surface, cached roster, Markdown editing and presentation, and body/whole-note coordinate translation.
- `apps/backend/test`, `apps/ios/HouseholdNotesTests`, and `apps/ios/HouseholdNotesUIReviewTests` verify their respective public entry points.
- `apps/ios/project.yml` defines source membership via watched directories. Regenerate the checked-in Xcode project after adding sources.
