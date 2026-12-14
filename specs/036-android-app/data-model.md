# Data Model: Compatible Android App (Spiti+)

**Feature**: `036-android-app` | **Date**: 2026-12-14

Spiti+ divides data into three clear ownership boundaries: **Synced Core Entities** (owned by Rust `crates/notes-peer` in Loro CRDT rooms + `workspace.sqlite`), **Markdown & Settings Domain Entities** (serialized inside synced note Markdown and `.settings.json`, parsed by `:core:domain`), and **Device-Local Entities** (stored only in Android app-private files and DataStore).

---

## 1. Synced Core Entities (Rust `notes-peer` / UniFFI)

All fields mirror `crates/notes-peer/src/ffi.rs`, `group_mobile.rs`, `presence.rs`, and `pairing.rs`.

| Entity | Key Fields | Ownership / Loro Room | Validation & Invariants |
| --- | --- | --- | --- |
| `PeerNote` | `path: String`, `markdown: String`, `pending: Boolean`, `updatedAtMs: Long`, `noteId: String`, `remoteVersion: String`, `contentHash: String` | `catalog` + `note/<uuid>` | `path` normalized via `normalizeNotePath`; `contentHash` is BLAKE3 hex; `remoteVersion` is sorted `"peer_id:counter"` excluding local author. |
| `PeerNoteChange` | `id: String`, `timestampMs: Long`, `authorId: String?`, `authorName: String?`, `agentSessionId: String?`, `agentSessionTitle: String?`, `isLocalDevice: Boolean`, `isFolderSync: Boolean`, `isRestore: Boolean`, `markdown: String`, `previousMarkdown: String?`, `addedLines: UInt`, `removedLines: UInt` | `note/<uuid>` history | Commit messages `"restore"` or `"agent-session:<id>[:<title>]"`. |
| `PeerAsset` | `path: String`, `bytes: ByteArray`, `pending: Boolean` | `assets` + `asset/<uuid>` | `path` normalized via `normalizeAssetPath`; max 6 MiB (`MAX_ASSET_BYTES`). |
| `PeerRoster` & `PeerPerson` | `currentMemberId: String?`, `members: List<PeerPerson>` (`id: String`, `name: String`, `detail: String?`, `active: Boolean`, `avatar: ByteArray?`, `endpoints: List<String>`) | `.household.json` | Avatar max 128 KiB; `active == false` when person or all endpoints revoked; `detail` is nullable (`None` on new groups). |
| `PeerDevice` | `endpoint: String`, `deviceId: String?`, `deviceName: String?`, `deviceClass: String?`, `isCurrentEndpoint: Boolean` | `.household.json` | `endpoint` is 64-char hex Ed25519 pubkey; `deviceId`/`deviceName`/`deviceClass` are nullable (`None` until `setDeviceMetadata` runs); `deviceClass` is `"android"`, `"android-tablet"`, `"iphone"`, `"ipad"`, or `"mac"`. |
| `PeerSyncSnapshot` | `revision: ULong`, `dataRevision: ULong`, `phase: PeerSyncPhase`, `connectedPeers: UInt`, `download: PeerNoteDownload?`, `isDownloadingMissing: Boolean`, `isInitialSyncComplete: Boolean` | In-memory runtime | `phase` ∈ `{Synced, Syncing, Waiting, ApprovalRequired}`. |
| `PeerPresence` | `endpoint: String`, `name: String`, `editing: Boolean`, `selectionStart: UInt?`, `selectionEnd: UInt?` | Ephemeral store (`push/1`) | 8s lease, 2s heartbeat, max 1024B payload; `editing` is a boolean flag; deduplicated per member across endpoints in UI. |
| `PairingTransferResult` | `displayName: String`, `avatar: ByteArray?`, `groups: List<PairedGroupResult>`, `skippedGroupIds: List<String>` | `PAIRING_ALPN` transfer | Version `1`; each `PairedGroupResult` carries `groupId`, `groupName`, `secretKey`, `peopleSnapshot`, `isActive`. |

---

## 2. Markdown & Settings Domain Entities (`:core:domain`)

These entities are projected from synced Markdown files and `.settings.json` documents and MUST round-trip compatibly with iOS (`apps/ios/Spiti/`).

### `NoteDocument`
- **Source**: Raw Markdown string of a `PeerNote`.
- **Fields**:
  - `frontmatterLines: List<String>` — exact raw YAML lines preserved for untouched keys.
  - `properties: List<FrontmatterProperty>` — ordered key/value entries. Reserved keys: `Created by`, `Assigned to`, `due`, `date`, `date-range`, `created_at`, `icon` (single emoji), `pinned` (`true`/`false`), `lock` (`true`/`false`), `locked_by` (also reads legacy `locked by`), `type` (`contact`), `role`, `phone`, `email`, `address`.
  - `title: String?` — first leading `# Heading` if present.
  - `body: String` — Markdown below frontmatter.
- **Validation**:
  - Untouched YAML lines MUST remain byte-identical on write.
  - When `lock == true`, all UI edit mutations are blocked; only the member matching `locked_by` can unlock.
  - Leading `Key: value` lines typed immediately below `# Title` auto-promote into frontmatter on Enter.

### `WorkspaceDateRange`
- **Fields**: `startDate: LocalDate`, `startTime: LocalTime?`, `endDate: LocalDate?`, `endTime: LocalTime?`.
- **Formats supported**: `YYYY-MM-DD`, `YYYY-MM-DD HH:mm`, `YYYY-MM-DD..YYYY-MM-DD`, `YYYY-MM-DD to YYYY-MM-DD`, `YYYY-MM-DD / YYYY-MM-DD`, `YYYY-MM-DD – YYYY-MM-DD`, and timed equivalents.

### `SegmentedDocument` & `SegmentedEditorState`
- **Fields**:
  - `segments: List<NoteSegment>` where `NoteSegment` is a sealed hierarchy:
    - `ProseSegment(id, markdown)`
    - `ChecklistSegment(id, items: List<ChecklistItem>)`
    - `StandaloneImageSegment(id, altText, relativePath)`
  - `mode: EditorMode` (`Reading` | `Editing`).
- **Invariants**:
  - `SegmentedDocumentCodec.serialize(parse(md))` MUST round-trip losslessly (preserving fenced code blocks, tables, headings, and indentation).
  - Checked `ChecklistItem`s (including non-leaf parent items together with their contiguous child subtree) sink to the bottom of their sibling run at that indent level, matching `MarkdownBlocks.toggleAndSortChecklist`.
  - In `Reading` mode, `ChecklistSegment` rows remain interactive (toggle, edit, add, delete, reorder, indent/outdent, due date, `@mention`, open/create `PendingSubNote`).

### `TodoItem` & `PendingSubNote`
- **Fields**: `id: String`, `notePath: String`, `lineIndex: Int`, `text: String`, `completed: Boolean`, `indentLevel: Int`, `due: LocalDate?`, `assigneeIds: List<String>`, `tags: List<String>`, `linkedNotePath: String?`, `children: List<TodoItem>`, `linkedPreview: String?`.
- **Companion Directory Rule (Option A)**: A note at `dir/foo.md` places its child sub-notes under `dir/foo/<slug>.md`. `PendingSubNote` creates the file lazily on first edit or navigation.

### `CalendarItem`
- **Fields**: `id: String`, `notePath: String`, `title: String`, `icon: String?`, `sourceKey: CalendarDateKey` (`date` | `due` | `date-range`), `range: WorkspaceDateRange`, `isAllDay: Boolean`, `isContact: Boolean`, `tags: List<String>`, `assignee: String?`.
- **Creation**: Writes a new Markdown note in the chosen destination folder with `# <Title>` and `date`/`due`/`date-range` frontmatter.

### `ContactRecord`
- **Fields**: `notePath: String`, `name: String`, `role: String?`, `phone: String?`, `email: String?`, `address: String?`, `tags: List<String>`, `extraDetailsMarkdown: String`.
- **Rule**: Identified by frontmatter `type: contact`; secondary phones, emails, addresses, and URLs from Android Contacts import are appended as Markdown bullets.

### `SettingsNode` & `SavedView`
- **Synced path**: `.settings.json` (root and per-folder via `LocalNotes.pathSettings()` / `setPathSettings()`). Note: `auto_hide_properties` is **not** sourced from `.settings.json`; it is stored in `.household.json` via `LocalNotes.autoHideProperties()` / `setAutoHideProperties(keys)`.
- **`SettingsNode` fields** (MUST preserve unknown JSON keys on write):
  - `appearance: AppearanceSettings?` (`font`, `heading_font`, `font_size` ∈ `{xs, small, default, large, xl, xxl}`)
  - `saved_views_seeded: Boolean?`
  - `saved_views: Map<String, SavedView>?` (map keyed by `viewId` for Loro CRDT concurrent merge)
- **`SavedView` fields** (MUST match iOS `SavedViewModels.swift` Codable JSON keys):
  - `id: String`, `title: String`, `icon: String?` (SF Symbol name such as `"checklist"`, `"calendar"`, `"person.crop.circle"`, or emoji), `scope: String` (`"household"` | `"personal"`), `viewAs: String` (`"notes"` | `"todos"` | `"calendar"` | `"contacts"`), `notesLayout: String` (`"list"` | `"cards"`), `todoLayout: String` (`"nested"` | `"grouped"` | `"flat"`), `calendarLayout: String` (`"month"` | `"week"` | `"agenda"`), `isPinned: Boolean`, `showMatchingCount: Boolean`, `showUnreadIndicator: Boolean`, `order: Int`, `filter: FilterGroup`, `sort: SavedViewSort` (`field`, `direction`).
  - `FilterGroup` / `FilterNode` / `FilterValue` / `FilterDateValue` MUST match iOS's Swift-synthesized associated-value JSON encoding (`{"rule":{"_0":{...}}}`, `{"group":{"_0":{...}}}`, `{"string":{"_0":"..."}}`, `{"stringList":{"_0":[...]}}`, `{"date":{"_0":{"relativeDays":{"_0":-7}}}}`, `{"date":{"_0":{"preset":{"_0":"next7Days"}}}}`, and custom property field `{"kind":"property","key":"..."}`). See [workspace-file-formats.md](contracts/workspace-file-formats.md).
- **Pre-seeded default IDs**: `default-todos`, `default-calendar`, `default-contacts`.
- **Dynamic tokens**: Assignee filter supports `"current_user"` (resolved to local member UUID) and `"unassigned"`.

---

## 3. Device-Local Entities (Android App-Private Storage)

Stored under `context.filesDir/spiti/` (with `android:allowBackup="false"`):

| File / Store | Scope | Schema |
| --- | --- | --- |
| `device-identity.json` | App-wide | `{ "device_id": "<uuid>", "device_name": "<model>", "device_class": "android" \| "android-tablet" }` |
| `groups.json` | App-wide | List of `{ "id": "<uuid>", "name": "<string>", "dir": "<relative_dir>" }` + `active_group_id` |
| `profile.json` + `profile-avatar.jpg` | App-wide | `{ "display_name": "<string>" }` + optional cached avatar JPEG (propagated to all joined groups) |
| `local-settings.json` | App-wide | Local `SettingsNode` overrides (device appearance preferences) |
| `<group_dir>/workspace.sqlite` | Per-group (Rust) | Managed exclusively by `crates/notes-peer` |
| `<group_dir>/seen-versions.json` | Per-group | Map `note_id -> { "remoteVersion": String, "contentHash": String }` (bootstrapped only after `isInitialSyncComplete == true`; preserves seen state across moves via non-empty BLAKE3 `contentHash`, ignoring empty hash `af1349b9...`) |
| `<group_dir>/personal-views.json` | Per-group | List of personal `SavedView` objects |
| `<group_dir>/recent-searches.json` | Per-group | Bounded list of recent search queries & quick-open paths |
| Jetpack DataStore (`agent_prefs`) | Per-group | `spiti-agent-disabled-<group_uuid_lower>: Boolean`, `spiti-agent-endpoint-<group_uuid_lower>: String` (default `https://notes.f7z.io/agent`) |

---

## 4. Key State Transitions

### Sync Lifecycle (`WorkspaceSyncCoordinator`)
`Stopped` → (App Foreground) → `Running` (`startSync` + `startPresence` + 2 wait loops) → (App Background) → `Interrupting` (`interruptSyncWait` + `interruptPresenceWait`) → `Pausing` (`await notes.pause()`) → `Stopped`.

### Note Interaction Mode
- Existing unlocked note opens in `Reading` → (Tap `Edit` or double-tap prose) → `Editing` → (Tap `Done` or navigate away) → `Reading`.
- New draft opens directly in `Editing`.
- Any note with `lock: true` forces `LockedReadOnly` (disables editing, hides presence updates, disables checklist mutation and history restore; only `locked_by` member can transition back to `Reading` via `Unlock`).

### Household Agent Turn Lifecycle
`Idle` → `Sending` (`POST /messages` with idempotency `client_message_id`) → `Streaming` (SSE `turn_started`, `text_delta`, `activity`, `note_link`) → `Completed` (`turn_completed`) | `Stopped` (`POST /stop` / `turn_stopped`) | `Failed` (`turn_failed` / `423 paused`).
