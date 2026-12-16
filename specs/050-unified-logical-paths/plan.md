# Implementation Plan: Unified Logical Paths & Scoped `--force` Options

**Branch**: `050-unified-logical-paths` | **Date**: 2026-12-16 | **Spec**: [spec.md](spec.md)
**Input**: Feature specification from `specs/050-unified-logical-paths/spec.md`

## Summary

Consolidate all logical-path / `README.md` disambiguation into a single shared module (`crates/notes-peer/src/logical_path.rs`) exported via UniFFI (`crates/notes-peer/src/ffi.rs`), eliminate `ambiguous` path errors by giving `path1.md` deterministic precedence over `path1/README.md` (which then surfaces as `/path1/README`), enforce extensionless `/`-prefixed logical paths everywhere in CLI/daemon/hooks/search/apps, guard literal `.md` creation with `--force accept-md-extension`, remove bare `--force`, and add `--force-help`.

## Technical Context

**Language/Version**: Rust 1.99.1 (Bazel `rules_rust` 0.75.0) for `notes-peer` + `apps/backend`; Swift (iOS 26.0+ / Mac Catalyst) via UniFFI bindings (`apps/ios/Spiti`).  
**Primary Dependencies**: `notes-peer` (`unicode-normalization`, `unicode-casefold`, `uniffi`), `apps/backend` (`spiti` / `spitid`), `Spiti` (`NotesPeer` XCFramework).  
**Storage**: CRDT catalog + SQLite checkpoints + Markdown mirror on disk (unchanged on-disk `.md` format; on-disk relative Markdown links remain `.md`).  
**Testing**: `tools/bazelw test //...`, `tools/bazelw build --config=fmt-check //...`, `python3 apps/backend/tests/search_cli.py`, `python3 apps/ios/scripts/check-ios-guardrails.py`, `xcodebuild test` (`SpitiTests`).  
**Target Platform**: macOS (`spiti` CLI & daemon, Mac Catalyst app), Linux (`spiti`/`spitid` on Kind2), iOS 26+ (iPhone/iPad).  
**Performance Goals**: O(N) batch catalog-to-logical mapping over UniFFI (no O(N²) per-item FFI calls in sidebar or Quick Open).  
**Constraints**: Zero new SwiftUI/UIKit custom chrome; keep `WorkspaceStore` CRDT rooms keyed by storage path; maintain backward compatibility of on-disk `.md` links for external editors; no bare `--force` anywhere in CLI.

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

- **I. Household Control**: PASS — Removing bare `--force` and requiring named `--force` options (`accept-md-extension`, `skip-read-check`, `ignore-hook-filter`) strengthens explicit operator/agent control.
- **II. Privacy by Default**: PASS — Path resolution is purely local and introduces no new external data flows or log body exposure.
- **III. Clear App Ownership**: PASS — Moves shared path disambiguation into `crates/notes-peer` (the single shared core across CLI, daemon, iOS/Mac, and Android) instead of duplicating it across Rust and Swift. Markdown files remain plain, readable `.md` files with portable relative links.
- **IV. Reliable and Reversible Changes**: PASS — Eliminates `ambiguous` failures when `path1.md` and `path1/README.md` coexist; preserves both notes cleanly as `/path1` and `/path1/README`; blocks accidental `.md.md` creation unless explicitly forced.
- **V. Verification on Real Workflows**: PASS — Verified with unit tests, integration tests, CLI search suite, iOS guardrails, iOS/Mac unit tests, and live daemon smoke checks.

## Native UI Surface Audit Note

This feature introduces **zero new iOS/macOS UI components or views**. Existing native SwiftUI/UIKit components (`WorkspaceSidebarOutlineView`, `QuickOpenView`, `WorkspaceSplitView`, etc.) are unchanged; only internal path-mapping helpers in `WorkspacePath.swift`, `WorkspaceSidebarTree.swift`, `QuickOpenModel.swift`, `LayeredSettings.swift`, and `WorkspaceScope.swift` are updated to delegate disambiguation to `NotesPeer` UniFFI.

## Project Structure

### Documentation (this feature)

```text
specs/050-unified-logical-paths/
├── spec.md
├── plan.md
├── research.md
├── data-model.md
├── quickstart.md
├── checklists/
│   └── requirements.md
└── contracts/
    └── logical-paths-and-force.md
```

### Source Code (affected files)

```text
crates/notes-peer/
├── BUILD.bazel                # register logical_path rust_test
├── src/
│   ├── lib.rs                 # export logical_path module
│   ├── logical_path.rs        # NEW: single-source-of-truth LogicalPath + PathResolver (bijective map, companion_dir, hints, markdown link resolver)
│   ├── workspace_path.rs      # keep storage WorkspacePath; add propose_child_path_in_dir(companion_dir, ...)
│   └── ffi.rs                 # export logical_path_for_storage, logical_path_map (O(N) batch), resolve_logical_note_path, resolve_markdown_link
└── tests/
    └── logical_path.rs        # comprehensive unit tests for all disambiguation rules & bijection invariants

apps/backend/
├── src/
│   ├── force.rs               # NEW: ForceOption, ForceFlags, CLI parsing (no bare --force), --force-help
│   ├── cli_path.rs            # SLIMMED: thin wrapper over notes_peer::logical_path::PathResolver
│   ├── bin/spiti.rs           # global --force-help, remove bare --force, indexed edit --json loop, missing-note hints
│   ├── bin/spiti_commands/
│   │   ├── mod.rs             # edit --manifest --force <opt>, properties hints & canonical paths
│   │   └── search.rs          # use PathResolver for search outputs & --view resolution
│   ├── control_socket.rs      # TreeEdit & Edit force: Vec<ForceOption>, read response hint field
│   ├── tree_edit.rs           # per-patch ForceFlags, accept-md-extension guard, fix ancestor precedence (path1.md > path1/README.md), no strip_md_suffix
│   ├── live_edit.rs           # EditRequest.force + PathResolver + accept-md-extension guard
│   ├── guarded_edit.rs        # GuardedRequest::Batch.force + PathResolver receipts & hints
│   ├── hooks.rs               # keep file_path from storage_path, PathResolver for display/search-engine matching & view paths, ignore-hook-filter
│   ├── outline.rs             # add "force" to NodePatch::RESERVED_KEYS, parse NodePatch.force, /-prefixed canonical_tree_path
│   └── workspace_peer.rs      # precompute PathResolver once per list_live_notes
├── search-engine/main.swift   # use PathResolver / NotesPeer for view paths & logical path matching
└── tests/                     # update & expand cli_batches.rs, live_edit.rs, spiti_groups.rs, tree_edit.rs, search_cli.py

apps/household-agent/
└── src/
    ├── telegram-spiti-tool.mjs # accept /-prefixed logical paths
    └── telegram.ts             # update groceries.md prompt to /groceries

apps/ios/
├── Spiti/
│   ├── WorkspacePath.swift        # delegate logical path / companionDir / link resolution / navigationTrail to NotesPeer FFI
│   ├── WorkspaceIndex.swift       # cache O(N) LogicalPathCatalog from NotesPeer; fix archive inheritance & directoryCards
│   ├── WorkspaceStore.swift       # fix moveNode, proposedSubNotePath, noteIconImage, executeQuickAction, rewriteRelativeLinks
│   ├── WorkspaceSidebarTree.swift # fix extraReadme childDirectory ("path1/README") + nested children + fallback hierarchy
│   ├── QuickOpenModel.swift       # use cached LogicalPathCatalog; fix normalizedCreatePath (never append README.md)
│   ├── QuickOpenView.swift        # fix resolvedBreadcrumbs & folder row open/create
│   ├── LayeredSettings.swift      # fix target(forNotePath:) so coexisting path1/README.md uses children["README"] (no phantom folder)
│   ├── WorkspaceScope.swift       # store resolved companionDirectory; fix relativeBreadcrumb
│   ├── SavedViewEvaluator.swift   # fix matchesPathPrefix (literal .md, no stripping) & link resolution via NotesPeer
│   ├── SavedViewModels.swift      # fix normalizedViewPath
│   └── TodosModel.swift / WorkspaceViews.swift / SegmentedEditorSession.swift / WorkspaceSplitView.swift / MarkdownBlocks.swift / PathQuickActions.swift / PathAppearanceSheet.swift # pass catalog context to resolveLink / companionDirectory / scopePath
└── SpitiTests/
    └── WorkspaceStoreTests.swift  # add tests for coexisting path1.md + path1/README.md in sidebar, Quick Open, moveNode, archive, settings, links
```

*Note on Android (`apps/android`)*: The UniFFI functions in `crates/notes-peer/src/ffi.rs` are shared with Android; Android Kotlin caller adoption is tracked separately to avoid colliding with concurrent Android parity work on `master`.

## Complexity Tracking

No constitution violations. Net code complexity decreases by replacing the 573-line CLI-only `cli_path.rs` and duplicated Swift `isReadme` heuristics with one ~200-line `logical_path.rs` module in `notes-peer`.
