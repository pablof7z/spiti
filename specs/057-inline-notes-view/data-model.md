# Data Model: Inline Notes View Widget

## Persisted block

`InlineViewBlockSpec` is the existing alias for `ViewDocument.BlockPayload`. See the [Markdown contract](contracts/inline-view-contract.md) for wire examples. The fence in the host note is the source of truth.

| Fields | Interpretation |
| --- | --- |
| `extends`, `where` | One optional base reference resolved by `InlineViewBlockSpec`. Inline rules conjoin with the base rules. |
| `title`, `icon` | Optional display overrides. Standalone blocks default to the resolved presentation’s label. |
| `viewAs`, `notesLayout`, `todoLayout` | Use existing presentation and layout types. An omitted presentation inherits from the base. Without a base, an existing `todoLayout` implies Todos and the default is otherwise Notes. |
| `archived`, `sort` | Apply the existing archive mode and `SortSpec` through the shared evaluator. |
| `limit` | Initial visible item count. Use existing default and clamping rules. Expansion is transient. |

When editing an existing block, retain its authored overrides and base reference unless the user changes them. A deliberate source change resets inherited display, sort, and archive controls to that source’s values. Keep the active presentation’s layout control and serialize an override only where needed. An unresolved or unsupported base remains recoverable in the sheet, with its opaque reference retained in the draft.

## Runtime state

| State | Owner and invariants |
| --- | --- |
| Prepared inline result | `SegmentedInlineViewSection` distinguishes the existing Todo outline, an ordered Notes result, and an unsupported presentation. The block registry identifies the fence independently of payload validity and the editor keeps its raw code, delimiters, and identity. Invalid JSON and missing or chained bases use the shared parse and resolution failures without exposing resolved storage identifiers. The result uses `WorkspaceStore.evaluateView`. |
| Visible Notes slice | Render an order-preserving prefix using the clamped limit, or all matches when expanded. Header count comes from the full evaluation. Remaining count is total minus visible. The parent block owns expansion and identity. |
| Query dependencies | Standalone evaluation, the inline Notes result, and the form preview consume the same store-owned evaluation dependency identity. Changes can come from saved or reconciled note content, View definitions, metadata, presence, or unread state. The existing Todo cache and its conditional body dependency stay in place. |
| Form source | A typed choice represents a custom Notes query, a custom Todo query, or a base View. Use the canonical resolver for effective presentation and base availability. A broken existing source has a readable recovery label, with its reference kept internally. |
| Pending insertion | The originating workspace pane and editor own the transient Markdown insertion request, document identity, opaque session-owned selection anchor, and explicit undo intent. Confirm at most once while that destination remains editable. Cancel or invalidate the request if its destination no longer matches. The existing segmented editor owns the mutation and undo. |
