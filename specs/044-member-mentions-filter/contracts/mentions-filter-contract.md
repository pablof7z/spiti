# Contract: Mentions Filter Schema, CLI Snapshot & UI Surfaces

**Feature**: `044-member-mentions-filter`
**Date**: 2026-12-15

## 1. Saved View & CLI Search Query JSON Contract

The canonical Saved View / `spiti search` query schema adds `"mentions"` as a first-class filter field alongside `"assigned"` and `"tags"`:

```json
{
  "viewAs": "notes",
  "sort": "updated",
  "where": {
    "all": [
      ["mentions", "in", ["current_user"]]
    ]
  }
}
```

### Supported Operators & Values for `"mentions"`

| Operator | JSON Value | Semantics |
|----------|------------|-----------|
| `"in"` / `"=="` | `["current_user"]`, `["me"]`, `["<member-uuid>", ...]` | Matches if any listed member is in `target.mentionedMemberIDs` (OR). |
| `"not_in"` / `"!="` | `["current_user"]`, `["<member-uuid>", ...]` | Matches only if none of the listed members is in `target.mentionedMemberIDs` (NOR). |
| `"exists"` | `null` / `""` | Matches if `!target.mentionedMemberIDs.isEmpty`. |
| `"is_empty"` | `null` / `""` | Matches if `target.mentionedMemberIDs.isEmpty`. |

### Composition Example (`Assigned: Me OR Mentions: Me`)

```json
{
  "viewAs": "todos",
  "where": {
    "all": [
      ["status", "!=", "done"],
      {
        "any": [
          ["assigned", "in", ["current_user"]],
          ["mentions", "in", ["current_user"]]
        ]
      }
    ]
  }
}
```

### Separation Guarantee
- `["assigned", "in", ["<uuid>"]]` evaluates **strictly** against explicit assignment (`Assigned to` frontmatter / linked child todo assignment). Body/item `@mentions` MUST NOT match.
- `["mentions", "in", ["<uuid>"]]` evaluates **strictly** against member mentions (structured `[@Name](household-member:<uuid>)` and plain-text `@handle`). Explicit `Assigned to` MUST NOT match.

---

## 2. `SearchSnapshot` Daemon → `spiti-search-engine` IPC Contract

`ControlRequest::SearchSnapshot` (`apps/backend/src/control_socket.rs`) extends its JSON payload with an optional `members` array (backward-compatible when omitted):

```json
{
  "group_id": "<group-uuid>",
  "memberId": "<current-member-uuid-or-null>",
  "members": [
    {
      "id": "<member-uuid>",
      "name": "Pablo",
      "active": true,
      "hidden": false
    }
  ],
  "notes": [
    {
      "path": "notes/hello.md",
      "text": "hello, @Pablo",
      "updatedAtMs": 1734220000000
    }
  ]
}
```

`spiti-search-engine` (`apps/backend/search-engine/main.swift`) decodes `members: [Member]?`, constructs `HouseholdRoster(currentMemberID: request.memberId, members: ...)`, and passes it into `WorkspaceIndex.build(paths:textForPath:modifiedAtForPath:roster:)`.

---

## 3. Native iOS / Mac Catalyst UI Contract

| Surface | Native Platform Component | Behavior |
|---------|---------------------------|----------|
| Filter category menu / Add Filter picker | Existing `SwiftUI.Menu` / `SwiftUI.List` + `Section` in `SavedViewFilterEditor` (`FilterBuilderCategory.mentions`, title `"Mentions"`, SF Symbol `"at"`) | Selects `"Mentions"` criterion without custom list or chrome mimics. |
| Mentions criterion editor | Existing `SwiftUI.List` / `Form` + `Section` + `SwiftUI.Toggle(..., isOn:).toggleStyle(.switch)` inside `.popover` (iPad/Mac) / `.sheet` (iPhone) | Displays `Current user` switch (`person.fill`), `Any mention` / `No mentions` presence switches, `Exclude` switch, and per-member `Toggle` switches with `ContactAvatarBadge` (mirroring `assignedPickerSection`). |
| Search Tier 1 `@<member>` lookup | Existing `SwiftUI.List` + `.searchable(placement: .automatic)` in `SearchView` | Typing `@Pablo` matches notes mentioning Pablo without exposing boolean/rule chrome. |
| Edit-mode inline mention rendering | Existing `UITextView` (`MarkdownInputTextView` in `SegmentedProseTextView`) with `.foregroundColor` + `.segmentedPillColor` attributed-string pill drawing | Renders both structured `[@Pablo](household-member:...)` and plain-text `@Pablo` member handles with identical blue pill styling; excluded from `styledLinks` so tapping places the caret normally (never opens link editor or navigates). |
| Read-mode inline mention rendering | Existing `SwiftUI.Text` (iOS) / `UITextView` (`MacSelectableLinkTextView` on Mac Catalyst) in `MarkdownReadView` | Renders `MarkdownReadInline.mention` with accent foreground + subtle tinted background pill, no underline, no `.link` URL attribute, non-tappable. |
