# Implementation Plan for CLI search

[Feature specification](spec.md)

## Design

Use the app's Foundation-based Saved View models, Markdown index, and evaluator in a small standalone Swift executable. The Rust CLI validates the caller's group selector, reads one verified note snapshot, and passes the query and snapshot to its sibling executable over standard input. The evaluator produces JSON. No new query grammar, data store, or index is required.

The macOS prototype executed the actual app sources with the native NotesPeer bindings. Share the same source files at build time. Keep UIKit-only tint code conditional in `NoteSummary.swift`. The app's controls and behavior remain as they are.

## Technical context and constitution check

Rust 1.96 and a host Swift toolchain. Build NotesPeer with the repository's Rust toolchain and generate Swift bindings using the existing bindgen tool. Use SwiftPM with the app's pinned Yams dependency. Use the existing socket boundary to limit the snapshot to one authorized workspace. The CLI runs synchronously on request, uses no external service for evaluation, and sends no state changes. Verify against a disposable group and report platform coverage explicitly.

## Artifacts

[Research](research.md), [data model](data-model.md), [command contract](contracts/search.md), [quickstart](quickstart.md), and [tasks](tasks.md).
