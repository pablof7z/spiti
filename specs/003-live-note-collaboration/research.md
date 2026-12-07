# Research · Live Note Collaboration

## Transport

**Decision** — Add one authenticated WebSocket to the existing HTTP server. Use Foundation's `URLSessionWebSocketTask` on iOS, the `ws` server library on Node, and the existing Caddy reverse proxy.

**Rationale** — One connection identifies one participant and carries both directions of presence plus revision hints. The native API supports the iOS 17 target and request headers. Caddy handles the WebSocket upgrade. Separate socket and sync session lifetimes so the HTTP request deadline does not limit an open editor. [Apple WebSocket API](https://developer.apple.com/documentation/foundation/urlsessionwebsockettask) · [Node server integration](https://github.com/websockets/ws#client-authentication) · [Caddy streaming](https://caddyserver.com/docs/caddyfile/directives/reverse_proxy#streaming)

**Alternatives considered** — SSE plus an HTTP cursor endpoint adds a session handle and separate upload sequencing. Subsecond polling of `/v1/sync` repeatedly sends all note bodies. A separate presence service adds another process and deployable.

## Durable edits and recovery

**Decision** — Send only committed revision hints over the socket. Keep note mutations, receipts, merge, checkpoint, and fallback polling in the existing exchange.

**Rationale** — The backend already commits the merged text and receipt together. The client already freezes an immutable request and preserves typing newer than its acknowledgement. The current coordinator can drop a wake while a request is running, so retain the highest hinted revision and compare it to applied state before scheduling the next exchange. Preserve backoff for retries. Polling still works with a blocked or missing live route. [Backend transaction](../../apps/backend/src/sync.ts) · [iOS checkpoint](../../apps/ios/HouseholdNotes/NoteStore.swift) · [Coordinator](../../apps/ios/HouseholdNotes/SyncCoordinator.swift)

**Alternatives considered** — Streaming note bodies creates a second state-application path. CRDT text and relative positions could improve long-lived anchoring across arbitrary edits, with a different write protocol, persistence format, and migration. The pilot needs a short-lived indication over the shipped snapshot merge.

## Range identity and projection

**Decision** — Anchor by note, shared revision, and half-open UTF-16 range. Check exact text units and grapheme boundaries, then project only through a conservatively identified difference between shared and visible text.

**Rationale** — UIKit exposes UTF-16 text offsets and computes geometry for its own line wrapping and writing direction. The same note revision can underlie different local drafts. Swift canonical-equivalent strings can have different code-unit offsets. The safe fallback is to keep the peer name available while withholding a range until that range can be located. [UIKit text input](https://developer.apple.com/documentation/uikit/uitextinput) · [Swift string equality](https://docs.swift.org/swift-book/documentation/the-swift-programming-language/stringsandcharacters/#Comparing-Strings)

**Alternatives considered** — Raw offsets into a draft drift after concurrent changes. Exact-buffer-only drawing loses the cursor during ordinary typing in a different part of a note. A general cursor diff or a history of anchors adds complexity for positions that expire within seconds.

## Native editing

**Decision** — Use one `UITextView` wrapped in SwiftUI with decoration positioned from its caret and selection rectangles.

**Rationale** — The current screen uses a plain `TextEditor`. The UIKit control exposes the geometry needed to draw a remote range with the same layout as the local note and retains system typing and selection interactions. Marked text can be provisional, so defer application of an exchange while the editor is composing. Persist the committed input against the displayed base before releasing the deferred exchange. [Current editor](../../apps/ios/HouseholdNotes/NotesView.swift) · [SwiftUI bridge](https://developer.apple.com/documentation/swiftui/uiviewrepresentable) · [Apple marked text](https://developer.apple.com/documentation/uikit/uitextinput/markedtextrange)

**Alternatives considered** — An invisible measurement view duplicates text layout and can disagree on scroll, line wrapping, and bidirectional text. A custom editing engine assumes responsibility for keyboard, selection, and accessibility behavior.

## Identity and operation

**Decision** — Authenticate the existing invite credential, and assign a fresh public peer ID per socket. Use a short lease and revalidate the credential during the session.

**Rationale** — Several devices can share one credential, so that credential identifies permission to sync and the socket identifies a live participant. Revocation and rotation update the same SQLite approval table from a separate operator process. An upgrade-time check alone would miss those changes. Close tracked sockets before server shutdown releases SQLite. [Approval storage](../../apps/backend/src/installations.ts) · [Invite behavior](../002-collaborative-ios-notes/quickstart.md#initial-workflow-verification) · [Node HTTP shutdown](https://nodejs.org/docs/latest-v24.x/api/http.html#servercloseallconnections)

**Alternatives considered** — Using the credential or approval record as the peer ID collapses two phones into one. Persisting device IDs or cursor history adds retention without improving a foreground editing session.
