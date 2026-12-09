# Implementation Plan: Multi-Household Groups & Switching

**Branch**: `master` (tracked as `018-multi-household-groups`) | **Date**: 2026-12-09 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `/specs/018-multi-household-groups/spec.md`

## Summary

Enable Spiti+ users to belong to multiple completely independent household groups on one device and switch cleanly between them from Settings, while keeping exactly one group active at a time. Build on `SpitiApp`'s existing per-workspace directory isolation (`workspaces/<UUID>/`) by adding an atomic local `GroupRegistry` (`groups.json`) with zero-migration auto-seeding for existing single-group installs, namespaced/cleared `WorkspaceMedia` image caching, and draft-safe workspace switching. In `SettingsView`, replace the single `Group` row with a `Groups` section whose header has a trailing `+` menu (`Create a Group`, `Join a Group`), listing every joined group with non-color-only active distinction: tapping an inactive group switches the app to it immediately (online or offline), and tapping the active group opens `GroupSettingsView` to rename the group, manage/invite members, or unlink that group (falling back to another joined group when one remains, or to Onboarding when unlinking the last group). In `crates/notes-peer`, add `group::rename_group`, switch sync/presence identity checks from full `Group` equality to immutable `group.id: Uuid` so renames propagate cleanly without dropping peers, and export `group_id`, `rename_group`, and `inspect_invite` over UniFFI for duplicate-join protection and external invite link confirmation.

## Technical Context

**Language/Version**: Swift 5.0 (iOS 17.5+ / Mac Catalyst 14.5+) and Rust 2024 edition (`crates/notes-peer`, pinned via `rust-toolchain.toml`)  
**Primary Dependencies**: SwiftUI, UIKit, UniFFI (`NotesPeer` XCFramework), `loro`, `iroh`, `rusqlite`, `serde`, `uuid` — zero new third-party dependencies  
**Storage**: Per-group isolated SQLite `CheckpointStore` (`workspaces/<UUID>/workspace.sqlite`) + per-group `display-name`; existing `active-workspace` pointer; new atomic `<storageDirectory>/groups.json` (`GroupRegistry`); existing Mac `NotesFolder` security-scoped bookmark in `UserDefaults`  
**Testing**: `cargo test -p notes-peer` & `cargo test -p notes-backend` (Rust unit/integration tests including live peer sync across group rename), `SpitiTests` (XCTest unit tests for `GroupRegistry`, cache isolation, group rename, and multi-group unlink), and `SpitiUIReviewTests` (XCUITest simulator visual + `performAccessibilityAudit()` in Light/Standard and Dark/Accessibility-XXXL on compact iPhone + Mac Catalyst build verification)  
**Target Platform**: iOS 17.5+ (iPhone compact `TabView`, iPad regular `NavigationSplitView`), Mac Catalyst 14.5+, and Kind2 Rust peer (`apps/backend`, automatically compatible via `notes-peer`)  
**Project Type**: Native iOS / Mac Catalyst app + embedded Rust peer-to-peer sync library (`crates/notes-peer`)  
**Performance Goals**: Group switch completes in < 500ms (offline or online) without opening inactive SQLite databases when rendering Settings; Settings list renders instantaneously from `groups.json` metadata cache  
**Constraints**: Complete content, member, sync, and media-cache isolation between groups; only one group active (syncing/presence) at a time; zero migration/data loss for existing single-group installs; block switches when failed unsaved drafts exist; ≥ 44×44pt touch targets, WCAG AA contrast, non-color-only active cues, Dynamic Type up to AXXXL, full VoiceOver support; preserve concurrent `master` work  
**Scale/Scope**: Targeted Rust updates across 3 files in `crates/notes-peer/src/` (`group.rs`, `group_mobile.rs`, `ffi.rs`) + XCFramework rebuild; 1 new Swift model file (`GroupRegistry.swift`), 1 new unit test file (`MultiHouseholdTests.swift`), and targeted updates to `SpitiApp.swift`, `WorkspaceStore.swift`, `WorkspaceSyncCoordinator.swift`, `WorkspaceMedia.swift`, `WorkspaceViews.swift`, `WorkspaceSplitView.swift`, `SettingsView.swift`, `OnboardingView.swift`, `apps/ios/DESIGN.md`, and `BlockWorkspaceWorkflowTests.swift`

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

- **I. Household Control**: Passes — Creating, joining, switching, renaming, and unlinking groups are strictly explicit user-initiated actions. External invite links prompt for confirmation showing the target group's name before enrolling/switching, and unlinking requires confirmation. No autonomous background writes or automation triggers are added.
- **II. Privacy by Default**: Passes — Each household remains cryptographically and physically isolated in its own `CheckpointStore` with its own Iroh keypair and `.household.json` roster. `groups.json` stores only local directory references, group UUID, cached group name, member count, and timestamp—zero note contents, credentials, or invite secrets. `inspect_invite` strips private key bytes before returning `PeerInviteInfo` to Swift.
- **III. Clear App Ownership**: Passes — Builds directly on Spiti+'s existing per-workspace directory isolation and `PEOPLE_ROOM` Loro document rather than introducing a shared cross-group database or new daemon. Reuses `CreateGroupView`, `InviteWelcomeView`, and `GroupMembersView` across Onboarding and Settings. Supersedes single-group Settings rules in Spec 011 explicitly as requested by the project owner.
- **IV. Reliable and Reversible Changes**: Passes — Unsaved failed local drafts block workspace switches with a clear warning; failed group joins clean up their temporary directory and leave the active group untouched; `groups.json` and `active-workspace` write atomically with complete file protection; unlinking preserves a private local backup copy before removing the group from the registry; `group::rename_group` validates inputs before writing and preserves immutable `group.id`.
- **V. Verification on Real Workflows**: Passes — Verified end-to-end with disposable synthetic workspaces and peer identities across Rust live-peer rename/sync tests (`cargo test -p notes-peer`), Swift unit tests (`SpitiTests`), real compact iPhone simulator `SpitiUIReviewTests` with `performAccessibilityAudit()` in Light/Standard and Dark/Accessibility-XXXL, and Mac Catalyst build check.

*Post-design re-check*: All five principles remain fully satisfied after Phase 1 design ([data-model.md](data-model.md), [contracts/multi-household-contract.md](contracts/multi-household-contract.md), [quickstart.md](quickstart.md)).

## Project Structure

### Documentation (this feature)

```text
specs/018-multi-household-groups/
├── spec.md                                 # Feature specification
├── checklists/
│   └── requirements.md                     # Spec quality checklist
├── plan.md                                 # This file ($speckit-plan output)
├── research.md                             # Phase 0 technical, sync, isolation, UX & HIG decisions
├── data-model.md                           # Phase 1 storage layout, GroupRegistry schema, state transitions
├── quickstart.md                           # Phase 1 end-to-end validation guide
├── contracts/
│   └── multi-household-contract.md         # Phase 1 Rust FFI, lifecycle, and Settings UI contract
└── tasks.md                                # Phase 2 output ($speckit-tasks — not created here)
```

### Source Code (repository root)

```text
crates/notes-peer/
├── src/
│   ├── group.rs                            # UPDATE: Add group::rename_group(store, endpoint, name) preserving immutable group.id
│   ├── group_mobile.rs                     # UPDATE: Add GroupMobile::rename_group; compare group identity strictly by group_id: Uuid across sync, permission & presence paths
│   └── ffi.rs                              # UPDATE: Export PeerInviteInfo, inspect_invite(token), LocalNotes::group_id, LocalNotes::rename_group
└── tests/
    └── groups.rs                           # UPDATE: Unit & live-peer sync tests for group rename, authorization, and inspect_invite

apps/ios/
├── DESIGN.md                               # UPDATE: Document multi-household Groups section (+ menu, active vs inactive rows), Group Settings rename, multi-group unlink fallback, and Mac/iPad sidebar active group title
├── project.yml                             # No target change needed (auto-discovers Spiti/ & SpitiTests/ Swift files); regenerate Spiti.xcodeproj via xcodegen
├── scripts/
│   └── build-notes-peer.sh                 # RUN: Rebuild NotesPeer XCFramework & regenerated UniFFI Swift bindings
├── Spiti/
│   ├── GroupRegistry.swift                 # NEW: WorkspaceLocation, JoinedGroupEntry, GroupRegistryStore (atomic groups.json persistence, legacy single-group auto-seeding, alphabetical sorting, post-unlink fallback)
│   ├── SpitiApp.swift                      # UPDATE: Own GroupRegistry state; implement switchGroup, multi-group create/join (with failure cleanup), multi-group unlink fallback, legacy upgrade seeding, external invite inspection/confirmation, and WorkspaceMedia cache clearing
│   ├── WorkspaceStore.swift                # UPDATE: Expose groupID, cacheNamespace, and metadata-change hook so GroupRegistry stays synced with remote group renames and roster changes
│   ├── WorkspaceSyncCoordinator.swift      # UPDATE: Add renameGroup(_:) syncing PEOPLE_ROOM and waking peers
│   ├── WorkspaceMedia.swift                # UPDATE: Namespace NSCache keys by workspace identifier and add clearAllCache()
│   ├── WorkspaceViews.swift                # UPDATE: Thread joinedGroups, activeGroupLocation, switchGroup, createGroup, joinGroup, and renameGroup into SettingsView
│   ├── WorkspaceSplitView.swift            # UPDATE: Display active store.groupName ?? "Spiti+" in Mac/iPad sidebar title for multi-household orientation
│   ├── SettingsView.swift                  # UPDATE: Groups section with trailing `+` Menu (Create/Join), active NavigationLink vs inactive switch Button rows, inline editable Group Name in GroupSettingsView, and dynamic multi-group unlink messaging
│   └── OnboardingView.swift                # UPDATE: Allow CreateGroupView optional onCreated callback so Settings navigation dismisses cleanly on creation
├── SpitiTests/
│   ├── MultiHouseholdTests.swift           # NEW: Unit tests for GroupRegistry persistence/migration/sorting/fallback, WorkspaceMedia cross-group isolation, group rename round-trip, and duplicate-join detection
│   └── SettingsTests.swift                 # UPDATE: Add group rename validation & persistence checks
└── SpitiUIReviewTests/
    └── BlockWorkspaceWorkflowTests.swift   # UPDATE: Add multi-household switching, Settings `+` Create/Join, Group Settings rename, and multi-group unlink UI + performAccessibilityAudit() test
```

**Structure Decision**: Keep Rust changes minimal and strictly confined to group identity & rename correctness inside `crates/notes-peer` (zero changes required in `apps/backend` because Kind2 delegates directly to `notes-peer`), while handling multi-group registry, switching lifecycle, media cache isolation, and Settings UX cleanly inside `apps/ios/Spiti/`. Building on the already-isolated `workspaces/<UUID>/` storage architecture avoids any risky SQLite schema migrations or multi-tenant database complexity.

## Complexity Tracking

No constitution violations; no extra complexity justifications required.
