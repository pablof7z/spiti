# Implementation Plan for Spiti CLI note batches and properties

**Branch** `038-spiti-cli-batches`  
**Date** 2026-12-14  
[Feature specification](spec.md)

## Summary

Extend the Rust CLI and its local control protocol with group-verified Markdown batches and targeted note property edits. Both mutation commands use one checkpoint write per changed page. Keep the existing live-edit entry points for their callers.

## Technical context

- Rust 1.96 on macOS and Linux, using the existing Unix socket, Serde, Loro, and SQLite workspace.
- Server-side planning and validation operate on the same live checkpoint as apply. The existing note path and projection routines own Markdown paths and disk writes.
- Tests use disposable groups and the built CLI. The layout and behavior of the existing apps are outside this backend plan.
- The write work can ship separately from [the shared search integration](../039-spiti-cli-search/spec.md).

## Constitution check

| Principle | Design and verification |
|---|---|
| Household control | Only explicit CLI commands with a group selector can trigger new writes. The receiving peer checks the resolved UUID before dispatch. Current socket permissions control access. |
| Privacy | The CLI reads manifests and content files locally. The peer receives the proposed Markdown and bounded request metadata. Preview content is emitted only when requested. |
| Ownership | The peer owns the workspace. Notes remain ordinary Markdown. The CLI has no second workspace directory or group registry. |
| Reversible changes | Each note receives one attributed commit. Exact-content replay is a no-op. Replacement and property writes compare a caller-supplied digest against the current checkpoint. |
| Real workflows | Integration tests exercise mismatch, preview, partial batch, resume, folder edits, and property CRUD through the CLI against disposable state. |

The design passes the constitution gates after checking the socket, Markdown, and checkpoint boundaries. Stop the relevant peer or remove the CLI's socket access to disable the workflow. Use note history or apply the saved prior Markdown at a verified revision to undo a change.

## Source and artifacts

- `apps/backend/src/bin/spiti.rs` CLI and request construction.
- `apps/backend/src/control_socket.rs` group verification and dispatch.
- `apps/backend/src/guarded_edit.rs` planning, revision guards, and receipts.
- `apps/backend/src/frontmatter.rs` note property access and targeted changes.
- `apps/backend/src/workspace_peer.rs` and `live_edit.rs` shared storage and projection boundaries.
- `apps/backend/tests/cli_batches.rs` disposable CLI integration tests.
- [Research](research.md), [data model](data-model.md), [CLI contract](contracts/commands.md), and [quickstart](quickstart.md).
