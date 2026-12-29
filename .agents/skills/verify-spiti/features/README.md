# Spiti+ verification map

This directory is the maintained source for verifying the user-facing behavior and performance invariants of Spiti+ on iOS 26 and Mac Catalyst, and for checking Android interoperability on M1. Read this index before driving the app, then follow the matching feature file as the recipe.

## Baseline preconditions

- Ensure `build/notes-peer/NotesPeer/Package.swift` exists (built via `apps/ios/scripts/build-notes-peer.sh` or symlinked in a worktree).
- Run `.agents/skills/verify-spiti/scripts/verify-spiti.sh doctor` and confirm exit code `0`.
- Use isolated storage (`SPITI_UI_REVIEW_ID=<UUID>` for Debug UI runs; per-run auto-cleaned DerivedData via `tools/xcode-verify`).
- Never read-write or target `~/Library/Containers/app.pfer.spiti/`. For large-workspace benchmarks, create an isolated read-only copy with `verify-spiti.sh snapshot-db`.
- Never run against a shared or user-owned Spiti+ app instance.

## Driving conventions

- Start every recipe from a passing `doctor` check.
- Drive features with `.agents/skills/verify-spiti/scripts/verify-spiti.sh drive <feature> [--platform ios|mac] [--config Debug|Release]`.
- Use `drive prose-typing` for typing lag in the visible Mac app. Use `drive prose-typing-components` for editor operation timings and correctness.
- Prefer Release configuration (`--config Release`) when reporting latency numbers; use Debug for fast iteration and UI review scenarios.
- Prefer stable accessibility identifiers (`note-edit-toggle`, `note-actions`, `settings-devices-row`, `settings-editor-row`) and accessible names over screen coordinates.
- Run `.agents/skills/verify-spiti/scripts/verify-spiti.sh cleanup` after every run. Never delete `/tmp/verify-spiti-evidence/`.

## Proof and skip reporting

- XCTest drives write `summary.json`, `xcodebuild.log`, `guardrails.log`, and `nsfontmanager-check.log` to `/tmp/verify-spiti-evidence/<timestamp>-<feature>/`. The summary gives the path to the XCTest result bundle.
- Mac `prose-typing` and `pinned-sidebar` drives write `report.json` and app evidence to the same evidence root. Android and iPhone parity uses its own log, result bundle, and markers in that root.
- Report the Mac typing benchmark's configuration, corpus, and measured latency from `report.json`. For component timings, report the exact `PERF_BENCHMARK_*` line, build configuration, and platform.
- Report any skipped platform or unreachable UI entry point with the attempted command and unmet precondition; never report a skipped entry point as verified.

## Feature entry contract

Each feature file starts with an H1 title and one paragraph describing the user-visible behavior. It then uses exactly four H2 sections in this order:

1. `Sub-features` lists short IDs with one line for each behavior.
2. `How to get to it (user POV)` lists every user entry point.
3. `Driving it with verify-spiti.sh` starts with `Preconditions:` and uses labeled bullets pairing each user action with an exact command and observable result.
4. `Gotchas` lists traps that can waste or invalidate a verification run.

## Features

- [Prose typing](./prose-typing.md) covers fast-burst plain-ASCII prose and newline typing on Mac Catalyst and iPhone Simulator, native fast-path styling parity, persist coalescing, `NSFontManager` safety, Mac Catalyst `showWritingTools(_:)` short-circuiting, and the out-of-process `tools/verify-harness/spiti-mac-harness typing` E2E typing macrobenchmark.
- [Code-block typing](./code-block-typing.md) covers Spec 043 fenced code-block live syntax highlighting, typing inside 60-line blocks, `CodeSyntaxHighlighter` cache hits, and read-only code cards.
- [Tree and view switching](./tree-and-view-switching.md) covers sidebar tree note switching (`.top`, `.pinned`, `.notes`), always-live note opening, and file-backed Views (`Todos`, `Calendar`, `Contacts`, `Kanban`) including large-workspace snapshot isolation.
- [Inline Notes and Todo Views](./inlined-views.md) covers `` ```spiti-view `` fenced blocks embedding live, bounded Notes and Todo Views (`.nested`, `.grouped`, `.list`) inside regular notes, live checkbox toggling, **Full View** navigation, and card `•••` → `Edit View…` (`InlineViewBlockEditorSheet`).
- [Pad annotations](./pad-annotations.md) covers highlighting a passage, opening its discussion, and displaying annotation properties.
- [Split panes](./split-panes.md) covers Mac Catalyst recursive split panes, tabs, and detached windows, sibling `UINavigationBar` structural identity, and scoped `todosRevisionTick` / `linkMetadataTick` updates.
- [Workspace layouts](./workspace-layouts.md) covers live per-person multi-root workspace layouts, unified native `SwiftUI.Menu` group/layout switching, local per-layout tab/split persistence with detach/reap lifecycle, per-pane out-of-scope banners, layout-boosted `⌘P`/`⌘K` search, and dynamic bindable layout commands.
- [Command palette](./command-palette.md) covers the `⌘P` Command Palette (`FloatingPaletteOverlay` with `Esc` dismissal on Mac/iPad; `.sheet` on compact iPhone), sidebar drawer/footer entry, contextual commands, fuzzy matching, MRU recency, clipboard path/link formatting, URL actions, inline `|` command piping, and saved commands.
- [Note templates](./templates.md) covers authoring YAML variables, launching from a folder or Quick Action, cancellation, and explicit template queries.
- [Archive items](./archive-items.md) covers Spec 058 active-only discovery, exact archived opens, inherited archive state, and `Unarchive` or archived-ancestor navigation.
- [Hidden paths](./hidden-paths.md) covers per-path `Settings → Advanced → Hide Path` (`"hidden": true` in `.settings.json` / `local-settings.json`), recursive exclusion from sidebar, Quick Open, Search, pickers, and directory cards while preserving pinned views, and `Show Hidden Paths` toggles (`⇧⌘.`, Quick Open, Command Palette, Search, Group Settings).
- [Deep links and spiti open](./deep-links.md) covers `spiti://` deep-link routing and `spiti open` CLI invocation targeting the installed Mac Catalyst `Spiti+.app` without spawning duplicate instances.
- [Universal Attachments](./attachments.md) covers Spec 053 companion-directory file attachments, uncapped BLAKE3-verified QUIC `BLOB_ALPN` streaming, inline image/audio players, QuickLook file chips, native Attach menu + voice notes, and universal drop/paste.
- [Android and iPhone parity](./android-iphone-parity.md) covers the shared fixtures, Android emulator app and provider suites, and real mobile peer exchange and pairing.
