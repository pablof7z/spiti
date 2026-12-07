# Implementation Plan: Spiti+ iOS Onboarding & Settings Redesign

**Branch**: `master` | **Date**: 2026-12-07 | **Spec**: [spec.md](spec.md)
**Input**: Feature specification from `specs/011-ios-onboarding-and-settings/spec.md`

## Summary

Replace Spiti+'s dead-end unlinked launch with a dedicated, uncluttered full-screen onboarding flow (**Create a Group** / **Join a Group**, with Mac-only secondary local-folder access) and overhaul Settings to match native Apple iOS Settings and Telegram iOS hierarchy: a top **Profile** hero card with synced display-name editing, a **Group** drill-down (`Settings > Group > Members`) showing all household members with an inline **Invite Member** flow, isolated destructive **Unlink** returning directly to onboarding, removal of **Create a Group** from Settings, and removal of **Notes folder** on iOS (preserved on Mac). Syncing display-name edits requires one narrow addition to `crates/notes-peer` (`set_display_name` on `LocalNotes` over UniFFI) plus an XCFramework rebuild.

## Technical Context

**Language/Version**: Swift 5.0 (iOS 17.5 / macOS 14.5 Mac Catalyst) + Rust (edition 2024, `crates/notes-peer`)
**Primary Dependencies**: SwiftUI, UIKit, VisionKit, AVFoundation, CoreImage, UniFFI (`NotesPeer` Swift package wrapping `NotesPeerFFI.xcframework`), Loro CRDT, Iroh P2P
**Storage**: SQLite checkpoint store (`workspace.sqlite`, Loro rooms including `.household.json`) + local `display-name` file + security-scoped bookmark (Mac local folder only)
**Testing**: `cargo test --locked --workspace` (Rust), `SpitiTests` (XCTest unit tests), `SpitiUIReviewTests` (XCUITest simulator visual & accessibility audits in Light/Standard and Dark/AXXXL)
**Target Platform**: iOS 17.5+ (iPhone & iPad) and Mac Catalyst 14.5+
**Project Type**: Native iOS/Mac Catalyst app (`apps/ios/`) backed by a Rust FFI library (`crates/notes-peer/`)
**Performance Goals**: Instant local display-name and roster updates (< 100ms), smooth navigation and scrolling at all Dynamic Type sizes
**Constraints**: Preserve concurrent edits on `master` from other sessions; keep `.household.json` backward-compatible with existing peers and `notes-kind2`; maintain iOS 17.5 deployment target; zero secrets or note bodies in logs
**Scale/Scope**: Household groups (~2–15 members); 4 new/redesigned SwiftUI views + 1 Rust/UniFFI method + updated unit & UI review tests

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

- **I. Household Control**: Passes — All group mutations (create, join, invite, unlink, display-name update) are explicit user-initiated actions; destructive unlink requires explicit confirmation.
- **II. Privacy by Default**: Passes — No new external services or telemetry; invite secrets stay out of logs and `.household.json`; only the user's chosen display name is updated in the existing shared people room.
- **III. Clear App Ownership**: Passes — Removes iOS-inappropriate local folder picking that broke P2P sync on iPhone/iPad while preserving Mac Catalyst local-folder workflows; keeps Settings focused strictly on identity and household membership.
- **IV. Reliable and Reversible Changes**: Passes — Display-name edits are validated non-blank before writing, work offline via Loro CRDT convergence, and unlink preserves a private backup copy before switching active workspace (reverting safely if backup fails).
- **V. Verification on Real Workflows**: Passes — Covered by Rust multi-peer sync tests (`set_display_name` replication), Swift unit tests (`SettingsTests`, `NotesPeerTests`), and simulator UI review runs (`SpitiUIReview`) capturing screenshots and automated accessibility audits in Light/Standard and Dark/AXXXL.

*Post-design re-check*: All five principles remain satisfied with zero unjustified exceptions.

## Project Structure

### Documentation (this feature)

```text
specs/011-ios-onboarding-and-settings/
├── plan.md              # This file
├── research.md          # Phase 0 technical decisions
├── data-model.md        # Phase 1 entity & state transition model
├── quickstart.md        # Phase 1 validation & review guide
├── checklists/
│   └── requirements.md  # Spec quality checklist
└── tasks.md             # Phase 2 dependency-ordered task list
```

### Source Code (repository root)

```text
crates/notes-peer/
├── src/
│   ├── group.rs                  # Add group::rename_person updating current member's GroupPerson.name
│   ├── group_mobile.rs           # Add GroupMobile::set_display_name + multi-peer replication unit test
│   └── ffi.rs                    # Export LocalNotes::set_display_name over UniFFI
apps/ios/
├── DESIGN.md                     # Update Settings & Onboarding pattern guidance
├── project.yml                   # Source membership (Spiti folder auto-includes new Swift files; regenerate xcodeproj)
├── Spiti/
│   ├── DevicePlatform.swift      # NEW: Shared iPhone / iPad / Mac platform helper
│   ├── OnboardingView.swift      # NEW: Dedicated unlinked onboarding + CreateGroupView
│   ├── SettingsView.swift        # REDESIGNED: Profile hero card, Group row, Mac-only Notes folder, Profile/Group/Members drill-downs, shared icon badges & monogram avatars
│   ├── InviteViews.swift         # UPDATE: "Invite Member" title, polished QR/Share/Copy layout
│   ├── SpitiApp.swift            # UPDATE: Onboarding gate when unlinked (!isLinked && folder == nil), post-unlink return to onboarding, review scenarios
│   ├── WorkspaceViews.swift      # UPDATE: Pass clean Settings callbacks (remove createGroup/joinGroup plumbing from Settings)
│   └── WorkspaceSyncCoordinator.swift # UPDATE: Add updateDisplayName(_:) syncing local store + LocalNotes.setDisplayName + presence
├── SpitiTests/
│   ├── SettingsTests.swift       # UPDATE: Verify synced display name updates both local store and group roster
│   └── NotesPeerTests.swift      # UPDATE: Verify display name update persists across reload
└── SpitiUIReviewTests/
    └── BlockWorkspaceWorkflowTests.swift # UPDATE: Exercise Onboarding -> Create -> Settings -> Profile -> Group -> Members -> Invite -> Unlink -> Onboarding + Light/Dark/AXXXL audits
```

**Structure Decision**: Keep changes tightly scoped to the existing Rust `notes-peer` crate and `apps/ios/Spiti` app target without touching unrelated editor, search, or navigation files being worked on concurrently. Extract `DevicePlatform.swift` and `OnboardingView.swift` as focused Swift files and regenerate `apps/ios/Spiti.xcodeproj` with `xcodegen`.

## Complexity Tracking

No constitution violations; no extra complexity justifications required.
