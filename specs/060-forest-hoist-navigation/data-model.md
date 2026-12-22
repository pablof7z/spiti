# Data Model: Forest & Hoisted Sidebar Navigation

## 1. Root `.settings.json` — `start_page`

Stored in the synced root settings file (`.settings.json`, `SettingsPath::from_scope_path("/")`):

| Field | Type | Constraints | Default |
| --- | --- | --- | --- |
| `RootSettings.start_page` | `Option<String>` (canonical `LogicalPath`) | Must parse via `LogicalPath::parse`, MUST NOT be `"/"` (`!lp.is_root()`). Invalid or root values are ignored on read and rejected on write. | `"/home"` |

### State Transitions (Migration)

```
Legacy Workspace (has README.md)
  ├── /home does NOT exist ──► move README.md -> home.md (same Loro UUID)
  │                             + rewrite relative links
  │                             + set start_page = "/home" (if unset)
  └── /home ALREADY exists ──► move README.md -> home-N.md (non-colliding, same Loro UUID)
                                + rewrite relative links
                                + set start_page = "/home" (if unset)

New Household Group (create_group)
  └── create home.md ("# Home\n") + set start_page = "/home" in root .settings.json

Local Directory Checkout (SETTING_APPLY_IGNORE_RULES = 1)
  └── NO automatic README.md rename on disk; README.md resolves as peer note /README
```

## 2. Logical Path Namespace (`crates/notes-peer/src/logical_path.rs`)

| Storage Path | Existing Sibling | Resolved `LogicalPath` | `is_folder_readme` | `companion_dir` |
| --- | --- | --- | --- | --- |
| `home.md` | — | `/home` | `false` | `"home"` |
| `books.md` | — | `/books` | `false` | `"books"` |
| `books/README.md` | no `books.md` | `/books` | `true` | `"books"` |
| `books/README.md` | `books.md` exists | `/books/README` | `false` | `"books/README"` |
| `README.md` (unmigrated) | — | `/README` | `false` | `"README"` |
| `"/"` (namespace only) | — | `/` (not a note) | N/A | `""` |

## 3. Sidebar Hoist State (`apps/ios/Spiti/WorkspaceSidebarTree.swift`)

### `WorkspaceSidebarTree.HoistContext`

| Field | Type | Description |
| --- | --- | --- |
| `HoistContext.rootNode` | `WorkspaceSidebarNode` | The hoisted depth-1 top-level container node (guaranteed `!children.isEmpty`). |
| `HoistContext.groupTitle` | `String` | Display name of the active household group (e.g. `"Personal"`). |
| `HoistContext.children` | `[WorkspaceSidebarNode]` | Direct children of `rootNode`, rendered at depth 0 in the `.notes` section snapshot. |
| `HoistContext.childDirectory` | `String` | Storage directory prefix for drops/creation inside the hoisted container. |

### `WorkspaceSidebarHoistState`

| Field | Type | Description |
| --- | --- | --- |
| `WorkspaceSidebarHoistState.hoistRootPath` | `String?` | Storage `notePath` of the active hoisted top-level container, or `nil` when unhoisted (flat top-level forest). |
| `WorkspaceSidebarHoistState.suppressedAutoHoistRootLower` | `String?` | Lowercased `notePath` of the top-level container the user manually de-hoisted via the `<Group Name>` breadcrumb, preventing immediate passive re-hoist until navigating elsewhere or explicitly re-entering. |

### State Transitions

| Event | From | To |
| --- | --- | --- |
| Navigate to top-level container `Books` or descendant `Books/X` (sidebar / pinned / wikilink / Search) | Unhoisted or hoisted on `Projects` | Hoisted on `Books` (`suppressed = nil`) |
| Navigate to leaf top-level page `Home` | Hoisted on `Books` | Unhoisted (`hoistRootPath = nil`, `suppressed = nil`) |
| Tap `<Group Name>` in breadcrumb | Hoisted on `Books` (viewing `Books` or `Books/X`) | Unhoisted (`hoistRootPath = nil`, `suppressed = "books.md"`) |
| Tap `Books` in breadcrumb | Hoisted on `Books` (viewing `Books/X`) | Opens `Books`, stays hoisted on `Books` |
| Last child of `Books` deleted | Hoisted on `Books` | Unhoisted (`hoistRootPath = nil`) |
| `Books` renamed to `Library` | Hoisted on `Books` | Hoisted on `Library` |
| `Books` moved under `Media/Books` | Hoisted on `Books` | Reconciles to top-level container `Media` |
