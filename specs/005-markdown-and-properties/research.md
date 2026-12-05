# Technical Decisions · Markdown Editing and Note Properties

## One document, two editing surfaces

**Decision** — Keep the full document in the checkpoint, mutation, revision, receipt, and live protocol. Share a small flat frontmatter format between the Swift and TypeScript parsers. Store edited text scalars as JSON double-quoted YAML strings. Leave unsupported single-line rows intact and ambiguous blocks opaque.

**Rationale** — One saved document preserves readable Markdown, old draft decoding, retry idempotency, and existing recovery. Independently storing metadata creates a second source of truth. A whole-document YAML reserialization could rewrite unsupported entries or comments.

**Alternatives considered** — A separate synced property object and converting all existing documents to a rich document model.

## Properties merge by normalized key

**Decision** — Use three-way property merge for recognized blocks and the existing text merge for the body. An unchanged property takes the other edit. Concurrent conflicting changes use the incoming submission. Rename is remove-old-key plus add-new-key. If a separate device then edits the old key, the old key may reappear, with one value per name. Preserve original submissions through existing receipts.

**Rationale** — Line-level merge alone duplicated the assignment key in the assessment’s synthetic observation. A normalized key has a deterministic meaning even when both devices insert it concurrently. Immutable property IDs are unnecessary in this plain-text format.

**Alternatives considered** — Existing unrestricted text merge and persistent IDs for every key.

## Stable roster with installation approval

**Decision** — Add a household member directory and link newly provisioned personal credentials through the operator. Legacy or ordinary in-app invites are unlinked. Expose a roster in successful sync exchanges, including a current-member ID and inactive entries for old references. Issue a new unlinked credential on in-app invite creation.

**Rationale** — Live peers and local display names do not identify people reliably. Existing shared or forwarded credentials cannot safely be retroactively assigned to a person. Older clients may keep syncing with their existing unlinked credentials. Provision personal credentials only against an updated client.

**Alternatives considered** — Treating the local display name, an existing token, or live presence as member identity.

## Native keyboard tools and exact coordinates

**Decision** — Attach the accessory to the existing UIKit text view and decorate its Markdown without replacing underlying source text. Project live ranges between parsed bodies before converting to and from full-document UTF-16 offsets.

**Rationale** — UIKit retains control of typing, selection, text input methods, and keyboard dismissal. Presentation changes stay out of mutation bodies and offset mapping. Prefix-only edits leave visible body offsets unchanged.

**Alternatives considered** — A rich text view that continually regenerates Markdown or a second preview editor. [Apple keyboard toolbar](https://developer.apple.com/documentation/swiftui/toolbaritemplacement/keyboard) · [UIKit input accessory](https://developer.apple.com/documentation/uikit/uitextview/inputaccessoryview)
