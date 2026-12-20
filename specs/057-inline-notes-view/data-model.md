# Data Model — Inline Notes Views

## Authored definition

`ViewDocument.BlockPayload` continues to use the existing `spiti-view` JSON fence. A new local Notes View uses the existing `where` filter, `sort` (`SortSpec`), `archived`, `viewAs`, `notesLayout`, `title`, and `limit` fields as applicable. Add optional, ordered `rowProperties: [RowPropertyKey]?`.

| Value | Meaning |
| --- | --- |
| Missing `rowProperties` | Existing Notes row defaults |
| Empty array | No selected optional properties |
| Ordered, distinct keys | Project available fields in this order on the right, with the unread indicator on the left |
| `status` | Page’s workflow status value from frontmatter |
| `updated_at` | Read-only update timestamp using existing path metadata formatting |
| `unread` | Viewer-local unread indicator for this note |
| `property:<key>` | Custom property using the existing canonical key identity, including `property:unread` as a regular property |

The View model owns field identity and wire decoding. The existing `WorkspaceView` presentation stores the effective ordered selection from resolution through Full View and standalone save, including the distinction between absent and empty. The Notes field catalog owns supported options and projection. An unavailable field stays authored and contributes no row value. Deduplicate selection by canonical key in the form, preserving first occurrence and appending a newly selected key. Missing data, read state, resolved scopes, and matches are derived and never serialized. Archive markers and permission states are independent of this optional field selection.

## Runtime relationships

| Value | Owner | Lifecycle |
| --- | --- | --- |
| Host identity and caret anchor | Originating editor session | Captured before presenting Insert, verified at commit, and consumed at most once. Cancel, stale destination, and lost edit permission leave the note intact. |
| Bound logical filter | Path boundary and View evaluator | Canonicalize the host, bind relative operands against its logical containing directory, and use the same validated representation at every query stage. Rebind when the effective host directory changes. No available host or invalid relative operand enters recovery. |
| Query dependencies and ordered matches | Store and shared evaluator | Recompute when effective query inputs change. Derive inline count and first visible slice from ordered matches. Apply the existing expansion state independently per block. |
| Leading badge and trailing accessory values | Shared Notes row presentation | Project selected fields and current viewer state from existing snapshots. Reconfigure realized rows on changes. Ordinary layout, navigation and archive behavior use the existing cell pipeline. |
| Full View projection | Existing sheet owned by the originating block | Tracks the live block definition and host. Rebinds and resets retention after scope changes, and closes when the origin is no longer available. |

## Block state

An existing fence can be valid with results, valid with zero results, or recoverable with an invalid definition or scope. The original fence remains editable on failure. Editing one block writes that block through the editor session. An untouched fence retains its bytes. Existing reference-bearing blocks use their existing resolver, including missing-reference recovery. There is no data migration or new sync payload.
