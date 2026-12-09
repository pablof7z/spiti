# Implementation Plan for Stable Menus During Workspace Sync

**Branch** `master` | **Date** 2026-12-09 | **Spec** [Stable menus during workspace sync](spec.md)

## Summary

Publish workspace sync status only when it changes. The iPhone trace ties the periodic native menu updates to the coordinator's successful-poll status setter.

## Technical Context

| Area | Decision |
| --- | --- |
| Language and dependencies | Swift, Combine, SwiftUI, NotesPeer |
| Target | Spiti+ clients with the shared Swift coordinator. The iOS deployment target is 17.5. |
| Storage | Use the existing workspace store and peer checkpoint. |
| Tests | Exercise the live coordinator with a disposable local group, then exercise Note Actions in a compact simulator. |
| Performance | A poll with unchanged sync status emits zero status notifications. |
| Constraints | Preserve polling cadence, remote imports, pending writes, retries, and approval handling. |

## Constitution Check

The change stays inside the app's status publisher and introduces zero new reads, writes, data destinations, or permissions. Current approval and retry checks apply. The test uses disposable storage and a local-only peer group. The trace evidence identifies the publisher and view updates without recording note text. The same checks pass after the design review.

## Project Structure

- `apps/ios/Spiti/WorkspaceSyncCoordinator.swift` owns the comparison at the status publication boundary.
- `apps/ios/SpitiTests/NotesPeerTests.swift` exercises that boundary through repeated successful sync rounds.
- [Research](research.md), [data model](data-model.md), [UI contract](contracts/menu-stability.md), and [quickstart](quickstart.md) document the design and validation.
