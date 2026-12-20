# Android parity implementation plan

## Ordering

Make `domain/views/SortSpec.kt` the domain representation in View documents and folder settings. Decode old on-disk values at the owning wire boundary into the same representation. Core-domain `ItemSorter` owns comparison for Views, Search, standalone Todos, sidebar subtrees, and folder link lists. The existing evaluators and list owners project typed values. The sorter implements the typed values, fixed mixed-type rank, missing-last handling, title tie-breaker, and final canonical path used by Apple’s `apps/ios/Spiti/SortSpec.swift`. It delegates natural and case-insensitive comparison to Android’s existing `DomainCollator`. Compare order in the same locale and preserve each platform’s locale-sensitive display ordering. Delete the per-surface sort models, lossy primary-clause adapters, and UI comparators. Reuse Material 3 sort menus and a common dialog for ordered clauses wherever the user can edit them, including the View editor and folder controls.

## Launcher

Keep presentation in `app/ui/shell/WorkspaceShellScreen.kt`, results in the existing Search and Quick Open model, and action ranking and typing under the command palette boundary. Route all toolbar, keyboard, and command entry points through one launcher state above both window layouts that owns mode, Search's retained query and scope, and plugin prompt. Remove the separate search and command dialog flags and screen-owned queries. Dispatch selection through one route that honors the existing plugin host's prompt outcome in the same launcher session. Import the old explicit opener once into an app-owned device-local keymap persisted through `SpitiLocalStore`. Store mappings and presets together and resolve paths using `WorkspacePath.Catalog` in the same dispatcher. Use existing Material 3 search fields, dropdowns, list items, and keyboard focus behaviors.

## Inline Views

Have `domain/views/ViewDocument.kt` share `ViewQueryWire`, its existing inheritance merge extended to model omitted overrides, and one Markdown fence reader for full and inline Views. Use those same Markdown fence ranges in the segmented editor and the same workspace View evaluator as full Views. Reuse checklist row and Kanban content presentation in a non-scrolling region. The workspace store owns one source-checked, draft-aware checklist mutation used by the normal editor, the full Todo and Todo View screens, and embedded Views; completion UI updates only after a successful mutation. It resolves source identity and permissions, uses expected persisted source for a checked write and current draft text for editing, and applies the existing segmented codec. Open-note mutations stage and acknowledge the changed draft using its original persisted base through the existing editor draft owner. The segmented editor owns insertion, source ranges, and malformed Markdown fallback. Use a labeled Material 3 card and action buttons inside the existing note scroll container.

## Mosaico mount editing

The Android Mosaico plugin owns editor draft fields and native Material 3 pickers. Connect the mount list’s Edit action to the same editor as creation. Use `PluginHostContext.queryPlugin(pluginId, "catalog", ...)` and the existing mount upsert flow and normalize include/exclude selections within the plugin. One Mosaico-owned option patch codec applies only edited fields and case-insensitive conflict changes. It preserves unknown options, selections absent from the current catalog, and the original binding identity and shape. Keep binding identity and copying outside the option patch codec. The host retains the binding and passes the opaque option payload without interpreting it. Add the external TTS29 scheme to `WorkspacePath` and use the same path classifier from the Markdown link codec and the Android URI handoff.

## Native runtime

The existing Tokio-backed UniFFI export for `LocalNotes` in `crates/notes-peer/src/ffi.rs` owns the async mobile boundary. Keep sync and presence in the same export block and leave the host-only notification in the unexported implementation. Rerun the existing Android integration case that starts both sync and presence and exchanges real loopback notes, attachments, and pairing data.

## Verification

Run the Android guardrails, JVM tests, and scenario instrumentation against the exact pushed revision on M1. Compare existing and new on-disk payloads across client representations and keep Rust unchanged when the existing wire is sufficient. Capture settled Compact and Expanded layouts and check Daylight readability in light appearance. Rebuild both Android ABIs into a single APK. Install that APK on an authorized attached Pixel or Daylight and exercise the changed flow. Attach the inspected screenshots to the delivery note and verify the APK upload to Telegram Saved Messages.
