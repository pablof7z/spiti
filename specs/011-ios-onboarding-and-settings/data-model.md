# Data Model: Spiti+ iOS Onboarding & Settings Redesign

## Entities & Constraints

### 1. HouseholdGroup
- `id`: UUID (immutable group identifier stored in `.household.json`)
- `name`: String — required, trimmed non-empty, max 120 UTF-8 bytes, no control characters or Unicode line/paragraph separators (`group::label`). Read-only after creation in this milestone.

### 2. HouseholdMember
- `id`: UUID (stable person identifier in `.household.json`)
- `name`: String — required, trimmed non-empty, max 120 UTF-8 bytes, no control characters or Unicode line/paragraph separators (`group::label`). Editable by the current user via **Settings > Profile**.
- `detail`: Optional String — optional disambiguating label (max 120 UTF-8 bytes when present).
- `isCurrentUser`: Derived boolean (`member.id == roster.currentMemberID`).
- `avatarInitials`: Derived 1–2 character uppercase monogram from `name` (first letters of first and last word, or first letter for single-word names).
- `avatarColor`: Deterministic semantic color derived from `CollaboratorColor.forName(name)`.

### 3. DeviceLinkState (Presentation State Machine)

```text
  [Unlinked, No Folder] ──(Create Group)──▶ [Linked Group Workspace]
          ▲     │                                      │
          │     ├──(Join Group / Incoming URL)─────────┤
          │     │                                      │
          │     └──(Mac only: Open Local Folder)──▶ [Mac Local Folder Workspace]
          │                                            │
          └─────────────(Unlink / Use App Storage)─────┘
```

- **Unlinked, No Folder** (`!sync.isLinked && store.folder == nil`): Presents `OnboardingView` (Create a Group, Join a Group, plus Mac-only Open Local Folder).
- **Linked Group Workspace** (`sync.isLinked`): Presents `WorkspaceRootView` with redesigned `SettingsView` (Profile -> Edit Profile, Group -> Members -> Invite Member, isolated Unlink, plus Mac-only Notes Folder).
- **Mac Local Folder Workspace** (`!sync.isLinked && store.folder != nil`, Mac only): Presents `WorkspaceRootView` with Mac `SettingsView` (Profile, Notes Folder including `Use App Storage`).

### 4. DisplayNameUpdate (Sync Flow)
1. User edits `HouseholdMember.name` in **Edit Profile** (`trimmedName` non-empty and `<= 120` UTF-8 bytes, no control chars).
2. Local `WorkspaceStore.setDisplayName(_:)` persists to local `display-name` file.
3. If `sync.isLinked`, `LocalNotes.setDisplayName(name:)` updates the current peer's `GroupPerson.name` in `PEOPLE_ROOM` (`.household.json`) via Loro CRDT commit.
4. `WorkspaceStore.reload()` refreshes `store.roster` immediately, `WorkspaceSyncCoordinator` refreshes live presence name and triggers background sync wakeup so peers converge on next connection.
