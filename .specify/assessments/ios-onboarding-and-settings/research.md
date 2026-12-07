# Idea Research: Spiti+ iOS Onboarding & Settings Redesign

- **Slug**: ios-onboarding-and-settings
- **Created**: 2026-12-07
- **Evidence confidence (overall)**: high

## Users & Demand

- **Direct product-owner usability complaint on live TestFlight build**: After shipping Spiti+ to TestFlight (`9fddd09`, `e582450`), the project owner inspected the live Settings sheet side-by-side with Apple's iOS Settings and Telegram iOS Settings and flagged four concrete friction points: no dedicated onboarding when unlinked, `Create a Group` awkwardly living inside Settings, flat `Invite someone` with no `Settings > Group > Members` visibility, an unwanted `Notes folder` picker on iOS, and a bare `Display name` field at the bottom of Settings — [source: `intake.md` + attached live device screenshots] (confidence: high).
- **Zero first-run affordance for unlinked users**: On first launch when `sync.isLinked == false`, `SpitiApp` opens `WorkspaceRootView` -> `HomeTabView`, which displays `ContentUnavailableView("Welcome Home", ...)` with a single `"Open Notes"` button and zero mention of creating or joining a household group. A new household member must guess to tap the gear icon in the top-right toolbar to discover `Create a Group` or `Join a Group` — [source: `apps/ios/Spiti/SpitiApp.swift:97-113`, `apps/ios/Spiti/HomeView.swift:24-32`, `apps/ios/Spiti/SettingsView.swift:62-71`] (confidence: high).
- **Members are completely invisible in Settings despite already syncing**: `WorkspaceStore` already decodes and keeps `store.roster: HouseholdRoster?` in memory from `.household.json`, yet `SettingsView` renders only `"Invite someone >"` and `"Unlink This iPhone"`. Household members cannot see who belongs to the group, how many people/devices are enrolled, or confirm that an invitee actually appears in the roster — [source: `apps/ios/Spiti/WorkspaceStore.swift:21,82-88,110`, `apps/ios/Spiti/SettingsView.swift:53-80`] (confidence: high).
- **Exposing `Notes folder` on iOS actively breaks group sync**: Choosing a local folder in `SettingsView` creates `WorkspaceStore(rootDirectory:folder:)` where `self.notes = try folder == nil ? LocalNotes.open(...) : nil`. Picking any folder on iPhone/iPad disables P2P sync, roster loading, and group membership entirely — [source: `apps/ios/Spiti/SettingsView.swift:82-95`, `apps/ios/Spiti/WorkspaceStore.swift:51`] (confidence: high).
- **Household members outside Pablo (e.g., partner/family) need zero-explanation setup**: Stated intent emphasizes a clean, dedicated create-or-join screen without marketing slides or explanatory walls of text — [source: `intake.md` / ASSUMPTION for non-owner household members' first-run behavior] (confidence: medium).

## Prior Art

- **iOS System Settings (attached screenshot + Apple HIG)**: Uses a large-title grouped list led by an identity card (circular avatar + bold name + subtitle + chevron) paired immediately with a `Family` row (overlapping member avatars + chevron), followed by inset grouped sections with colored rounded-square SF Symbol badges, trailing status values/counts, and drill-down sub-screens. Destructive actions ("Sign Out") live isolated at the bottom of the account screen, never adjacent to primary add/invite actions — [source: attached iOS Settings screenshot; `.agents/skills/ios-hig-design/SKILL.md:146-161`] (confidence: high).
- **Telegram iOS Settings (attached screenshot)**: Leads with a prominent centered avatar, bold name, subtle secondary identity line, and dedicated `Edit` / QR controls in the navigation bar; organizes rows into tight semantic cards with colored rounded-square icons and trailing counts (e.g., `Devices  7 >`) — [source: attached Telegram screenshot] (confidence: high).
- **Spec 004 (`specs/004-ios-native-ui-audit/spec.md`)**: Previously audited Settings and Invite Welcome for accessibility, Dynamic Type, and visible labels (`FR-009` to `FR-011`). Subsequent Spec 008 (`specs/008-phone-created-groups/spec.md`) rewrote `SettingsView.swift` to add phone-created groups, regressing visual hierarchy and reverting the display name field back into an unlabeled `TextField("Name")` under a bottom section while tucking `Create a Group` and `Join a Group` inside Settings — [source: `specs/004-ios-native-ui-audit/spec.md:55-61,100-103`, `specs/008-phone-created-groups/spec.md:5-11`, `apps/ios/Spiti/SettingsView.swift:52-109`] (confidence: high).
- **Spec 008 (`specs/008-phone-created-groups/spec.md`)**: Established phone-created groups, QR/link invites, and unlink-to-private-copy semantics (`testCreateInviteUnlinkAndReopenNotes`). Also documents `notes-kind2` folder peers (`person: None` in `.household.json`) — [source: `specs/008-phone-created-groups/spec.md:3-22`, `specs/008-phone-created-groups/quickstart.md:1-17`] (confidence: high).
- **Mac Catalyst branch work (`WorkspaceSplitView.swift`, `SettingsView.swift:37-48`)**: The app now builds for Mac Catalyst (`isRunningOnMac`), where `Notes folder` provides local folder access (e.g., Obsidian compatibility) and `Settings` is reached via `⌘,` or the sidebar toolbar — [source: `apps/ios/Spiti/SettingsView.swift:37-48`, `apps/ios/Spiti/WorkspaceSplitView.swift:108-120`] (confidence: high).

## Market & Context

- **Current UX/HIG baseline of Spiti+ Settings**: Evaluated against `.agents/skills/ux-heuristics/SKILL.md` and `.agents/skills/ios-hig-design/SKILL.md`:
  - *Visual hierarchy & platform standards* (Severity 3 / Major): Zero iconography, bare `TextField` dumped at bottom, destructive `"Unlink This iPhone"` directly touching `"Invite someone"` in the same group card, no identity header, no member visibility.
  - *Discoverability / Onboarding* (Severity 3 / Major): New unlinked user lands on an empty `Home` screen with no visible way to create or join a household group.
  - *Error prevention* (Severity 3 / Major): On iOS, tapping `Notes folder > Choose folder...` silently switches out of P2P group sync mode into local-only folder storage.
  - *Consistency / System status* (Severity 2 / Minor-to-Major): Editing `Display name` in Settings updates only the local `display-name` file (used for live cursor presence), NOT the member's name in `.household.json`; other members' rosters and `@mentions` stay stale — [source: `apps/ios/Spiti/WorkspaceStore.swift:266-271`, `apps/ios/Spiti/WorkspaceSyncCoordinator.swift:152-158`, `crates/notes-peer/src/ffi.rs:122-153`] (confidence: high).
- **Cost of doing nothing**: Every new household member installing from TestFlight hits a dead-end empty Home screen, struggles to discover group setup in Settings, sees a utilitarian developer-prototype Settings sheet with a trap `Notes folder` control, and has no way to see who is in their household — [source: codebase inspection + owner feedback] (confidence: high).

## Data & Constraints

- **Underlying Rust membership model (`crates/notes-peer/src/group.rs`)**:
  - `.household.json` stores `group: { id, name }`, `people: [{ id, name, detail? }]`, and `peers: [{ endpoint, person? }]` — [source: `crates/notes-peer/src/group.rs:95-127`] (confidence: high).
  - `LocalNotes::roster()` over UniFFI currently returns only `PeerRoster { current_member_id, members: Vec<PeerPerson> }` (people only, no per-peer/device list, no headless folder-peer entries like Kind2, and no join status distinguishing an invited-but-never-synced peer from an active peer) — [source: `crates/notes-peer/src/ffi.rs:54-66,122-146`] (confidence: high).
  - **Display name updates in `.household.json`**: `People::put_person` and `LocalNotes::replace_people_file` exist in Rust, but are NOT yet exposed over UniFFI (`ffi.rs`) — [source: `crates/notes-peer/src/group.rs:186-192`, `crates/notes-peer/src/ffi.rs:255-271`] (confidence: high).
  - **Member/device removal**: `People::apply_file_changes` already supports deleting entries from `PEERS` and `PEOPLE` maps in Loro, and `group_mobile.rs` enforces peer membership on every sync (`people.peers.contains_key`), but no removal API is exported over UniFFI yet — [source: `crates/notes-peer/src/group.rs:208-243`, `crates/notes-peer/src/group_mobile.rs:314-318,588-592`] (confidence: high).
  - **Group rename constraint**: `group_mobile.rs` checks `&people.group != group` where `Group` derives `Eq` on BOTH `id` and `name`. Renaming a group would break sync authorization with running peers unless equality checks `group.id` only — [source: `crates/notes-peer/src/group.rs:95-99`, `crates/notes-peer/src/group_mobile.rs:397,588,715`] (confidence: high).
  - **No user avatars in `.household.json`**: The data model stores `name` and optional `detail` only; no profile photo/avatar asset schema exists yet. Deterministic colored monogram avatars already exist via `CollaboratorColor.forName(_:)` — [source: `apps/ios/Spiti/CollaboratorColor.swift:3-10`, `crates/notes-peer/src/group.rs:101-107`] (confidence: high).
- **Platform & target constraints**:
  - Deployment target is iOS 17 (`apps/ios/DESIGN.md`, `AGENTS.md`). Must stay compliant with VoiceOver, Light/Dark Mode, and Dynamic Type up to AXXXL.
  - Shared codebase targets iPhone, iPad, and Mac Catalyst (`#if targetEnvironment(macCatalyst)` / `isRunningOnMac`) — [source: `apps/ios/Spiti/SettingsView.swift:37-43`, `apps/ios/Spiti/WorkspaceViews.swift:42-48`] (confidence: high).
- **Existing UI tests affected**:
  - `BlockWorkspaceWorkflowTests` launches `sample-workspace`, `sidebar-showcase`, and `save-failure` without a linked group, and `testCreateInviteUnlinkAndReopenNotes` specifically enters Settings unlinked, creates a group, unlinks, relaunches offline to read `"Private after unlink"`, then joins from Settings — [source: `apps/ios/SpitiUIReviewTests/BlockWorkspaceWorkflowTests.swift:47-60,560-628`] (confidence: high).

## Evidence Against the Idea

- **Conflict with Spec 008 post-unlink offline notes**: Spec 008 explicitly requires that unlinking keeps a private copy of the device's notes readable and editable offline (`testCreateInviteUnlinkAndReopenNotes` verifies relaunching offline after unlink and reading `"Private after unlink"`). If an unlinked app unconditionally gates the entire UI behind onboarding *and* removes `Create a Group` from Settings, a user who unlinks could either be locked out of their retained private notes or left with no way to link a group later from inside solo mode — [source: `specs/008-phone-created-groups/spec.md:9,22`, `apps/ios/SpitiUIReviewTests/BlockWorkspaceWorkflowTests.swift:608-627`] (confidence: high).
- **Mac Catalyst local-folder workflow**: Removing `Notes folder` across *all* targets rather than strictly on iOS would break the Mac Catalyst local-folder / Obsidian workflow that was intentionally built for `isRunningOnMac` — [source: `apps/ios/Spiti/SettingsView.swift:37-48,82-95`] (confidence: high).
- **Risk of over-engineering Settings into Telegram-scale feature creep**: Spiti+ has far fewer settings than Telegram or iOS Settings (currently just Profile/Display Name, Group/Members/Invite/Unlink, and Mac folder). Trying to mimic Telegram's photo uploads, custom usernames, or deep settings categories that don't exist in the Rust protocol would inflate scope across Rust, Loro CRDT schemas, and UniFFI without matching user value — [source: `crates/notes-peer/src/group.rs:95-127`, `apps/ios/Spiti/SettingsView.swift:52-109`] (confidence: high).
- **Syncing display-name edits and member removal require Rust + UniFFI changes**: Pure SwiftUI work can deliver the onboarding screen, native Settings polish, `Settings > Group > Members` list + invite, and removing `Notes folder` on iOS; whereas syncing display-name edits to `.household.json`, showing linked devices/folder peers, or removing members requires extending `crates/notes-peer` and rebuilding the XCFramework — [source: `crates/notes-peer/src/ffi.rs:90-234`] (confidence: high).

## Gaps & Open Questions

- [NEEDS CLARIFICATION: Post-unlink behavior — When a user unlinks a device with notes, should Spiti+ still let them access their private offline copy (e.g., via a subtle "Keep using offline" link on onboarding + a single "Set up a Group" entry in Settings that reopens onboarding), or should Spiti+ be group-required with unlinking always returning to onboarding?]
- [NEEDS CLARIFICATION: Member management depth — Should `Settings > Group > Members` initially support viewing members + inviting new members (plus showing your own "(You)" badge), or should it also ship member/device revocation and folder-peer visibility (e.g., Kind2) in the same milestone?]
- [NEEDS CLARIFICATION: Profile name sync — Should editing Display Name in Settings also propagate to `.household.json` so other members see the updated name in their Members list and `@mentions`?]
- [NEEDS CLARIFICATION: Profile avatar — Are colored initials monograms (matching existing `CollaboratorColor`) sufficient for Profile & Members rows, or are custom profile photos desired later?]
- [NEEDS CLARIFICATION: Mac Catalyst `Notes folder` — Confirm `Notes folder` is removed on iOS (iPhone/iPad) only while preserved on Mac (`isRunningOnMac`), or removed everywhere?]

## Sources

- `intake.md` (local repo artifact, 2026-12-07)
- `apps/ios/Spiti/SettingsView.swift` (local codebase)
- `apps/ios/Spiti/InviteViews.swift` (local codebase)
- `apps/ios/Spiti/SpitiApp.swift` (local codebase)
- `apps/ios/Spiti/HomeView.swift` (local codebase)
- `apps/ios/Spiti/WorkspaceViews.swift` (local codebase)
- `apps/ios/Spiti/WorkspaceSplitView.swift` (local codebase)
- `apps/ios/Spiti/WorkspaceStore.swift` (local codebase)
- `apps/ios/Spiti/WorkspaceSyncCoordinator.swift` (local codebase)
- `apps/ios/Spiti/HouseholdRoster.swift` (local codebase)
- `apps/ios/Spiti/CollaboratorColor.swift` (local codebase)
- `apps/ios/SpitiUIReviewTests/BlockWorkspaceWorkflowTests.swift` (local codebase)
- `crates/notes-peer/src/group.rs` (local codebase)
- `crates/notes-peer/src/group_mobile.rs` (local codebase)
- `crates/notes-peer/src/ffi.rs` (local codebase)
- `specs/004-ios-native-ui-audit/spec.md` (local repo spec)
- `specs/007-peer-workspace-sync/spec.md` (local repo spec)
- `specs/008-phone-created-groups/spec.md` & `quickstart.md` (local repo spec)
- `.specify/memory/constitution.md` (local repo constitution)
- `apps/ios/DESIGN.md`, `.agents/skills/ios-hig-design/SKILL.md`, `.agents/skills/ux-heuristics/SKILL.md` (local design & heuristic guides)
