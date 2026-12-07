# Data Model: Import Contact from iPhone

## Entities & Validation Rules

### 1. `ImportedContact` (Transient In-Memory Value)

Pure value struct produced from a picked `CNContact` and passed directly to `WorkspaceStore.createContact`.

| Field | Type | Validation / Normalization |
| --- | --- | --- |
| `name` | `String` | Non-empty trimmed display name (with deterministic fallback chain ending in `"Imported Contact"`) |
| `role` | `String` | Optional; trimmed single-line scalar (`jobTitle`, `organizationName`, or `"jobTitle, organizationName"`) |
| `phone` | `String` | Optional; primary phone string for YAML `phone:` and 1-tap `tel:` pill |
| `email` | `String` | Optional; primary email string for YAML `email:` and 1-tap `mailto:` pill |
| `address` | `String` | Optional; single-line formatted postal address (newlines collapsed to `", "`) for YAML `address:` |
| `notes` | `String` | Optional multiline Markdown body capturing additional phones, emails, addresses, and websites |

### 2. `CNContact` -> `ImportedContact` Field Mapping Rules

Every `CNContact` property access MUST check `contact.isKeyAvailable(...)`. `CNContactNoteKey` MUST NEVER be read.

1. **Name**:
   - Primary: `CNContactFormatter.string(from: contact, style: .fullName)` trimmed.
   - Fallbacks (in order): `organizationName` (if non-empty, mark `usedOrgAsName = true`) -> `nickname` -> primary `email` -> primary `phone` -> `"Imported Contact"`.
2. **Role / Company**:
   - Read `jobTitle` and `organizationName` (trimmed).
   - If `usedOrgAsName == true`, omit `organizationName` from `role` to avoid duplication (keep `jobTitle` if present).
   - Otherwise join non-empty `[jobTitle, organizationName]` with `", "`.
3. **Phone**:
   - Filter `phoneNumbers` for non-empty trimmed `value.stringValue`.
   - First item -> `phone`.
   - Remaining items -> append `"- <LocalizedLabel> phone: <number>"` (or `"- Other phone: <number>"` if unlabeled) to `notes`.
4. **Email**:
   - Filter `emailAddresses` for non-empty trimmed `value as String`.
   - First item -> `email`.
   - Remaining items -> append `"- <LocalizedLabel> email: <email>"` (or `"- Other email: <email>"`) to `notes`.
5. **Address**:
   - First non-empty formatted postal address via `CNPostalAddressFormatter.string(from: entry.value, style: .mailingAddress)`.
   - Split by newlines, trim each line, drop empties, join with `", "` so YAML scalar serialization never fails on multiline input.
   - Additional postal addresses (if any) -> append `"- <LocalizedLabel> address: <single-line>"` to `notes`.
6. **Websites**:
   - Non-empty trimmed `urlAddresses` -> append `"- Website: <url>"` (or `"- <LocalizedLabel>: <url>"`) to `notes`.

### 3. Persisted Contact Markdown Record (`/crm/<slug>.md`)

Written immediately through `WorkspaceStore.createContact(name:phone:email:role:address:notes:)`:

```markdown
---
Created by: "[[person:<member-uuid>]]"
phone: "+1-555-0142"
email: "kate-bell@mac.com"
role: "Producer, Creative Consulting"
address: "165 Davis Street, Hillsborough CA 94010"
---
# Kate Bell

- Work phone: (415) 555-3695
- Website: www.icloud.com
```

- **Path collision**: `WorkspaceStore.availablePath(inDirectory: "crm", slug: WorkspacePath.slugify(effectiveName))` resolves collisions non-destructively (`crm/kate-bell.md` -> `crm/kate-bell-2.md`).
- **Sync**: No new Loro room or Rust schema changes. Writing via `store.edit(candidate, text: content)` persists to SQLite (or Mac local folder) and syncs through existing P2P workspace sync automatically.

## Presentation State Machine

```text
[ContactsTabView Idle]
   ├── Tap [+] ─────────────────────────────────────────▶ [Sheet: NewContactSheet (manual)]
   │                                                            ├── Cancel ──▶ [Idle] (no write)
   │                                                            └── Save ───▶ write /crm/<slug>.md ─▶ push contact editor
   │
   └── Long-Press [+] -> "Import from Contacts"
       (or Empty State "Import from Contacts"
        or VoiceOver Action "Import from Contacts")
           │
           ▼
   [UIKit Modal: CNContactPickerViewController]
       ├── Cancel / Swipe Dismiss ──────────────────────▶ [Idle] (no write)
       └── Tap Contact ──▶ extract ImportedContact
                           wait for picker dismissal transition
                           store.createContact(...) ─▶ write /crm/<slug>.md
                               │
                               ▼
                       [Push Contact Detail (.file(path: createdPath, autoFocus: false))]
```
